//
//  YouTubeChartsClient.swift
//  YouTubeSDK
//
//  Created by Aarav Gupta on 26/12/25.
//

import Foundation

public actor YouTubeChartsClient {
    private let analyticsNetwork: NetworkClient
    private let musicNetwork: NetworkClient

    public init() {
        let analyticsContext = InnerTubeContext(client: ClientConfig.webMusicAnalytics)
        self.analyticsNetwork = NetworkClient(
            context: analyticsContext,
            baseURL: YouTubeSDKConstants.URLS.API.youtubeChartsInnerTubeURL
        )

        let musicContext = InnerTubeContext(client: ClientConfig.webRemix)
        self.musicNetwork = NetworkClient(context: musicContext, baseURL: YouTubeSDKConstants.URLS.API.youtubeMusicInnerTubeURL)
    }

    // MARK: - Global & Local Charts

    /// Top Songs Chart
    /// - Parameter country: ISO 3166-1 alpha-2 code (e.g., "US", "IN", "JP", "ZZ" for Global)
    public func getTopSongs(country: String = "ZZ") async throws -> [YouTubeChartItem] {
        try await fetchChart(country: country, type: .song, sectionKeywords: ["song"])
    }

    /// Top Music Videos Chart
    public func getTopVideos(country: String = "ZZ") async throws -> [YouTubeChartItem] {
        try await fetchChart(country: country, type: .video, sectionKeywords: ["video"])
    }

    /// Top Artists Chart
    public func getTopArtists(country: String = "ZZ") async throws -> [YouTubeChartItem] {
        try await fetchChart(country: country, type: .artist, sectionKeywords: ["artist"])
    }

    /// Trending (Global/Local)
    public func getTrending(country: String = "ZZ") async throws -> [YouTubeChartItem] {
        try await fetchChart(country: country, type: .video, sectionKeywords: ["trending", "video"])
    }

    // MARK: - Private Helpers

    private func fetchChart(
        country: String,
        type: YouTubeChartItem.ChartItemType,
        sectionKeywords: [String]
    ) async throws -> [YouTubeChartItem] {
        let countryCode = normalizedCountryCode(country)

        if let analyticsData = await chartHomePage(countryCode) {
            let parsedHome = parseCharts(from: analyticsData, type: type, sectionKeywords: sectionKeywords)
            if !parsedHome.isEmpty {
                return parsedHome
            }
        }

        if let legacyBrowseID = legacyBrowseID(for: type),
           let legacyAnalyticsData = try? await analyticsNetwork.sendComplexRequest(
               "browse",
               body: ["browseId": legacyBrowseID],
               queryItems: [URLQueryItem(name: "alt", value: "json")],
               additionalHeaders: ["X-Goog-Api-Format-Version": "2"]
           )
        {
            let parsedLegacy = parseCharts(from: legacyAnalyticsData, type: type, sectionKeywords: sectionKeywords)
            if !parsedLegacy.isEmpty {
                return parsedLegacy
            }
        }

        // Last-resort fallback for clients that still reject analytics profiles.
        let fallbackData = try await musicChartsPage(chartRegionCode(country))
        if type == .artist {
            return parseCharts(from: fallbackData, type: type, sectionKeywords: sectionKeywords)
        }

        // The music page only lists artists inline. Songs, videos and trending live in the chart
        // playlists on its "Video charts" shelf, so open the matching one and read its rows.
        let wantsTrending = sectionKeywords.contains("trending")
        guard let playlistID = chartPlaylistID(in: fallbackData, titleContains: wantsTrending ? "trending" : "top 100") else {
            return []
        }
        let playlistData = try await musicNetwork.sendComplexRequest("browse", body: ["browseId": playlistID])
        return parseCharts(from: playlistData, type: type, sectionKeywords: [])
    }

    /// Codes music.youtube.com's charts country menu offers ("ZZ" is Global). Names come from `Locale`.
    public static let supportedCountryCodes = [
        "ZZ", "AR", "AU", "AT", "BE", "BO", "BR", "CA", "CL", "CO", "CR", "CZ", "DK", "DO", "EC", "EG", "SV", "EE",
        "FI", "FR", "DE", "GT", "HN", "HK", "HU", "IS", "IN", "ID", "IE", "IL", "IT", "JP", "KE", "LU", "MY", "MX",
        "NL", "NZ", "NI", "NG", "NO", "PA", "PY", "PE", "PH", "PL", "PT", "RO", "RU", "SA", "RS", "SG", "ZA", "KR",
        "ES", "SE", "CH", "TW", "TZ", "TH", "TR", "UG", "UA", "AE", "GB", "US", "UY", "VN", "ZW",
    ]

    private nonisolated func chartRegionCode(_ country: String) -> String {
        let code = country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return Self.supportedCountryCodes.contains(code) ? code : "ZZ"
    }

    /// The music page picks its country from `formData.selectedValues`, the same body its own country
    /// menu sends (`gl` is ignored). Shared for five minutes per region, like the analytics page.
    private var musicChartPages: [String: (fetched: Date, request: Task<Data, Error>)] = [:]

    private func musicChartsPage(_ code: String) async throws -> Data {
        if let cached = musicChartPages[code], Date().timeIntervalSince(cached.fetched) < 300 {
            return try await cached.request.value
        }
        let request = Task<Data, Error> {
            try await musicNetwork.sendComplexRequest("browse", body: [
                "browseId": YouTubeSDKConstants.InternalKeys.BrowseIDs.Music.charts,
                "formData": ["selectedValues": [code]],
            ])
        }
        musicChartPages[code] = (Date(), request)
        do { return try await request.value } catch {
            musicChartPages[code] = nil // don't keep a failure
            throw error
        }
    }

    private func chartPlaylistID(in data: Data, titleContains keyword: String) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let cards = findAll(key: "musicTwoRowItemRenderer", in: json).compactMap { $0 as? [String: Any] }
        let chosen = cards.first { extractText(from: $0["title"])?.lowercased().contains(keyword) == true } ?? cards.first
        let endpoint = chosen?["navigationEndpoint"] as? [String: Any]
        return (endpoint?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
    }

    /// The charts home page holds every chart (songs, videos, artists, trending), so the four getters
    /// share one download per country: concurrent callers await the same request, and the page is
    /// reused for five minutes. Before this, opening Discover fetched the same page four times.
    private var chartHomePages: [String: (fetched: Date, request: Task<Data?, Never>)] = [:]

    private func chartHomePage(_ countryCode: String) async -> Data? {
        if let cached = chartHomePages[countryCode], Date().timeIntervalSince(cached.fetched) < 300 {
            return await cached.request.value
        }
        let request = Task<Data?, Never> {
            try? await analyticsNetwork.sendComplexRequest(
                "browse",
                body: [
                    "browseId": "FEmusic_analytics_charts_home",
                    "query": "perspective=CHART_HOME&chart_params_country_code=\(countryCode)",
                ],
                queryItems: [URLQueryItem(name: "alt", value: "json")],
                additionalHeaders: ["X-Goog-Api-Format-Version": "2"]
            )
        }
        chartHomePages[countryCode] = (Date(), request)
        let page = await request.value
        if page == nil { chartHomePages[countryCode] = nil } // don't keep a failure
        return page
    }

    private nonisolated func normalizedCountryCode(_ country: String) -> String {
        let normalized = country.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.isEmpty || normalized.uppercased() == "ZZ" || normalized.lowercased() == "global" {
            return "global"
        }
        return normalized.lowercased()
    }

    private nonisolated func legacyBrowseID(for type: YouTubeChartItem.ChartItemType) -> String? {
        switch type {
        case .song:
            "FEmusic_analytics_charts_songs"
        case .video:
            "FEmusic_analytics_charts_videos"
        case .artist:
            // This endpoint currently returns INVALID_ARGUMENT on charts.youtube.com.
            // Keep artists on the charts home payload path instead of triggering noisy failures.
            nil
        }
    }

    // MARK: - Parsing Logic

    private func parseCharts(
        from data: Data,
        type: YouTubeChartItem.ChartItemType,
        sectionKeywords: [String]
    ) -> [YouTubeChartItem] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }

        let analyticsSections = findAll(key: "musicAnalyticsSectionRenderer", in: json).compactMap { $0 as? [String: Any] }
        let analyticsItems = parseAnalyticsSections(
            analyticsSections,
            type: type,
            sectionKeywords: sectionKeywords
        )
        if !analyticsItems.isEmpty {
            return analyticsItems
        }

        var items: [YouTubeChartItem] = []
        var seenIDs = Set<String>()

        // Charts uses "musicResponsiveListItemRenderer" (Songs/Videos) and "musicTableRowRenderer" (Artists)
        let rowRenderers = findAll(key: "musicResponsiveListItemRenderer", in: json) + findAll(key: "musicTableRowRenderer", in: json)

        for renderer in rowRenderers {
            if let dict = renderer as? [String: Any],
               let item = YouTubeChartItem(from: dict, type: type, defaultRank: items.count + 1),
               seenIDs.insert(item.id).inserted
            {
                items.append(item)
            }
        }

        return items
    }

    private func parseAnalyticsSections(
        _ sections: [[String: Any]],
        type: YouTubeChartItem.ChartItemType,
        sectionKeywords: [String]
    ) -> [YouTubeChartItem] {
        guard !sections.isEmpty else { return [] }

        let normalizedKeywords = sectionKeywords.map { $0.lowercased() }
        let matchingSections = sections.filter { section in
            guard !normalizedKeywords.isEmpty else { return true }
            guard let title = extractText(from: section["title"])?.lowercased() else { return false }
            return normalizedKeywords.contains(where: { title.contains($0) })
        }

        let sectionsToParse = matchingSections.isEmpty ? sections : matchingSections
        var items: [YouTubeChartItem] = []
        var seenIDs = Set<String>()

        for section in sectionsToParse {
            let content = (section["content"] as? [String: Any]) ?? section
            let entries = analyticsEntries(in: content, type: type)
            for entry in entries {
                if let dict = entry as? [String: Any],
                   let item = YouTubeChartItem(from: dict, type: type),
                   seenIDs.insert(item.id).inserted
                {
                    items.append(item)
                }
            }
        }

        return items
    }

    private func analyticsEntries(in section: [String: Any], type: YouTubeChartItem.ChartItemType) -> [Any] {
        var entries: [Any] = []

        let preferredKeys: [String] = switch type {
        case .song:
            ["trackViews", "tracks", "songs"]
        case .video:
            ["videoViews", "trendingVideos"]
        case .artist:
            ["artistViews"]
        }

        for key in preferredKeys {
            if let found = entriesArray(for: key, in: section), !found.isEmpty {
                entries.append(contentsOf: found)
            }
        }

        switch type {
        case .song:
            if let trackTypes = section["trackTypes"] as? [Any] {
                for trackType in trackTypes {
                    if let trackTypeDict = trackType as? [String: Any],
                       let found = entriesArray(for: "trackViews", in: trackTypeDict),
                       !found.isEmpty
                    {
                        entries.append(contentsOf: found)
                    }
                }
            }
        case .video:
            if let videos = section["videos"] as? [Any] {
                for videosList in videos {
                    if let videosListDict = videosList as? [String: Any],
                       let found = entriesArray(for: "videoViews", in: videosListDict),
                       !found.isEmpty
                    {
                        entries.append(contentsOf: found)
                    }
                }
            }
        case .artist:
            if let artistsContainer = section["artists"] as? [String: Any],
               let found = entriesArray(for: "artistViews", in: artistsContainer),
               !found.isEmpty
            {
                entries.append(contentsOf: found)
            }
        }

        if !entries.isEmpty {
            return entries
        }

        let fallbackKeys = ["trackViews", "videoViews", "artists", "artistViews"]
        for key in fallbackKeys {
            if let found = entriesArray(for: key, in: section), !found.isEmpty {
                entries.append(contentsOf: found)
            }
        }

        return entries
    }

    private func entriesArray(for key: String, in section: [String: Any]) -> [Any]? {
        if let direct = section[key] as? [Any] {
            return direct
        }
        if let wrapped = section[key] as? [String: Any],
           let items = wrapped["items"] as? [Any]
        {
            return items
        }
        return nil
    }

    private func extractText(from value: Any?) -> String? {
        if let text = value as? String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let dict = value as? [String: Any] {
            if let simpleText = dict["simpleText"] as? String {
                return simpleText
            }
            if let runs = dict["runs"] as? [[String: Any]] {
                let joined = runs.compactMap { $0["text"] as? String }.joined()
                let trimmed = joined.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
        }
        return nil
    }

    private func findAll(key: String, in container: Any) -> [Any] {
        var results: [Any] = []
        if let dict = container as? [String: Any] {
            if let found = dict[key] { results.append(found) }
            for value in dict.values {
                results.append(contentsOf: findAll(key: key, in: value))
            }
        } else if let array = container as? [Any] {
            for element in array {
                results.append(contentsOf: findAll(key: key, in: element))
            }
        }
        return results
    }
}
