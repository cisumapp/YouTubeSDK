//
//  YouTubeClient+TVHome.swift
//  YouTubeSDK
//
//  The signed-in Home feed. The OAuth token comes from the TV device flow, and only the TV client
//  accepts it (YouTube Music's web client answers it with HTTP 400), so a signed-in Home is read
//  from the TV client's tiles and then reduced to music.
//

import Foundation

extension YouTubeClient {
    /// The signed-in TV home, music only. Nil when there is no token, the request fails or nothing
    /// in the feed looks like music, so the caller falls back to the signed-out feed.
    func personalizedTVHome() async -> YouTubeContinuation<YouTubeItem>? {
        guard let accessToken, !accessToken.isEmpty else { return nil }
        let network = NetworkClient(
            context: InnerTubeContext(client: ClientConfig.tv, cookies: nil, accessToken: accessToken),
            baseURL: YouTubeSDKConstants.URLS.API.youtubeInnerTubeURL
        )
        guard let data = try? await network.get("browse", body: ["browseId": "FEwhat_to_watch"]),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        var seen = Set<String>()
        var items: [YouTubeItem] = []
        for tile in Self.tvTiles(in: root) {
            guard tile["contentType"] as? String == "TILE_CONTENT_TYPE_VIDEO",
                  let id = tile["contentId"] as? String, seen.insert(id).inserted,
                  let video = Self.tvVideo(id: id, tile: tile)
            else { continue }
            items.append(.video(video))
        }
        // No continuation: the paging in the app re-requests page one, so offering one would repeat these tiles.
        let music = filteredMusicContinuation(YouTubeContinuation(items: items, continuationToken: nil))
        YouTubeLog.info("TV home: \(items.count) videos, \(music.items.count) kept as music")
        return music.items.isEmpty ? nil : music
    }

    private static func tvTiles(in root: [String: Any]) -> [[String: Any]] {
        guard let sections = ((((((root["contents"] as? [String: Any])?["tvBrowseRenderer"] as? [String: Any])?["content"] as? [String: Any])?["tvSurfaceContentRenderer"] as? [String: Any])?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]
        else { return [] }
        return sections.flatMap { section -> [[String: Any]] in
            let list = ((section["shelfRenderer"] as? [String: Any])?["content"] as? [String: Any])?["horizontalListRenderer"] as? [String: Any]
            return (list?["items"] as? [[String: Any]] ?? []).compactMap { $0["tileRenderer"] as? [String: Any] }
        }
    }

    private static func tvVideo(id: String, tile: [String: Any]) -> YouTubeVideo? {
        let metadata = (tile["metadata"] as? [String: Any])?["tileMetadataRenderer"] as? [String: Any]
        guard let title = (metadata?["title"] as? [String: Any])?["simpleText"] as? String, !title.isEmpty else { return nil }
        let author = ((metadata?["lines"] as? [[String: Any]])?.first?["lineRenderer"] as? [String: Any])
            .flatMap { ($0["items"] as? [[String: Any]])?.first?["lineItemRenderer"] as? [String: Any] }
            .flatMap { ($0["text"] as? [String: Any])?["simpleText"] as? String } ?? ""
        let header = (tile["header"] as? [String: Any])?["tileHeaderRenderer"] as? [String: Any]
        let thumbnail = ((header?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
        let duration = (header?["thumbnailOverlays"] as? [[String: Any]])?
            .compactMap { ($0["thumbnailOverlayTimeStatusRenderer"] as? [String: Any])?["text"] as? [String: Any] }
            .compactMap { $0["simpleText"] as? String }.first
        return YouTubeVideo(
            id: id,
            title: title,
            author: author,
            lengthInSeconds: duration.flatMap(seconds(from:)).map(String.init) ?? "",
            thumbnailURL: thumbnail
        )
    }

    /// "10:16" or "1:02:03".
    private static func seconds(from clock: String) -> Int? {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count == clock.split(separator: ":").count else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}
