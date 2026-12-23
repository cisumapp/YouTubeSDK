//
//  YouTubeMusicClient+Details.swift
//  YouTubeSDK
//
//  Created by Aarav Gupta on 13/03/26.
//

import Foundation

public extension YouTubeMusicClient {
    /// Fetches full Artist details (Songs, Albums, Singles)
    func getArtist(browseId: String) async throws -> YouTubeMusicArtistDetail {
        let body = ["browseId": browseId]
        let data = try await network.get("browse", body: body)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        let header = (json["header"] as? [String: Any])?["musicImmersiveHeaderRenderer"] as? [String: Any]
            ?? (json["header"] as? [String: Any])?["musicVisualHeaderRenderer"] as? [String: Any]
        func text(_ key: String) -> String? {
            let runs = (header?[key] as? [String: Any])?["runs"] as? [[String: Any]]
            return runs.map { $0.compactMap { $0["text"] as? String }.joined() }
        }
        let thumbnails = (((header?["thumbnail"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
        return YouTubeMusicArtistDetail(
            id: browseId,
            name: text("title"),
            about: text("description"),
            photoURL: (thumbnails?.last?["url"] as? String).flatMap(URL.init(string:)),
            audience: text("monthlyListenerCount"),
            sections: parseSections(from: json)
        )
    }

    /// Fetches Album details (Tracks)
    func getAlbum(browseId: String) async throws -> [YouTubeMusicSong] {
        let body = ["browseId": browseId]
        let data = try await network.get("browse", body: body)
        return parseMusicItems(from: data)
    }

    /// Every track of a playlist.
    func getPlaylist(browseId: String) async throws -> [YouTubeMusicSong] {
        try await getPlaylistDetail(browseId: browseId).songs
    }

    /// A playlist's name, owner and every track. YouTube sends 100 at a time, with a token for the next.
    func getPlaylistDetail(browseId: String) async throws -> (title: String?, author: String?, songs: [YouTubeMusicSong]) {
        let browseId = browseId.hasPrefix("PL") || browseId.hasPrefix("OLAK") ? "VL\(browseId)" : browseId
        var data = try await network.get("browse", body: ["browseId": browseId])
        var songs = parseMusicItems(from: data)
        guard let first = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, nil, songs) }

        let header = findAll(key: "musicResponsiveHeaderRenderer", in: first).first as? [String: Any]
        func text(_ value: Any?) -> String? {
            let runs = (value as? [String: Any])?["runs"] as? [[String: Any]]
            return (runs?.compactMap { $0["text"] as? String }.joined() ?? (value as? [String: Any])?["content"] as? String)
                .flatMap { $0.isEmpty ? nil : $0 }
        }
        let owner = findAll(key: "avatarStackViewModel", in: header?["facepile"] ?? [:]).first as? [String: Any]

        // Only the track shelf's own token: the page has another, for songs it suggests adding.
        var token = playlistToken(in: findAll(key: "musicPlaylistShelfRenderer", in: first))
        var seen = Set(songs.map(\.videoId))
        // ponytail: 50 more pages, 5,000 songs, is YouTube's own playlist limit.
        for _ in 0 ..< 50 {
            guard let next = token else { break }
            data = try await network.get("browse", body: ["continuation": next])
            songs += parseMusicItems(from: data).filter { seen.insert($0.videoId).inserted }
            token = (try? JSONSerialization.jsonObject(with: data)).flatMap { playlistToken(in: $0) }
        }
        return (text(header?["title"]), text(owner?["text"]), songs)
    }

    private func playlistToken(in container: Any) -> String? {
        findContinuationToken(in: findAll(key: "continuationItemRenderer", in: container))
    }
}
