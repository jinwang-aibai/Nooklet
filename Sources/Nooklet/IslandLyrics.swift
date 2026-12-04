import Foundation

struct IslandLyrics: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        let time: TimeInterval
        let text: String
    }

    let lines: [Line]

    init(_ lrc: String) {
        var timed: [Line] = []
        var offset = 0.0
        for line in lrc.split(whereSeparator: \.isNewline) {
            var rest = line[...]
            var times: [TimeInterval] = []
            while rest.first == "[", let end = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<end]
                rest = rest[rest.index(after: end)...]
                if tag.hasPrefix("offset:"), let value = Double(tag.dropFirst(7)), value.isFinite {
                    offset = value / 1_000
                }
                let parts = tag.split(separator: ":")
                if parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
                   let seconds = Double(parts[1]), seconds.isFinite, (0..<60).contains(seconds) {
                    times.append(Double(minutes) * 60 + seconds)
                }
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            // Keep timestamped blank lines so an instrumental break can clear the current lyric.
            for time in times { timed.append(Line(time: time, text: text)) }
        }
        lines = timed.map { Line(time: max(0, $0.time - offset), text: $0.text) }.sorted { $0.time < $1.time }
    }

    func line(at position: TimeInterval) -> String? {
        var lower = 0
        var upper = lines.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if lines[middle].time <= position { lower = middle + 1 } else { upper = middle }
        }
        return lower == 0 ? nil : lines[lower - 1].text
    }
}

enum IslandLyricsService {
    private struct NeteaseSearch: Decodable {
        struct Results: Decodable { let songs: [Song]? }
        struct Song: Decodable {
            struct Artist: Decodable { let name: String }
            let id: Int64
            let name: String
            let duration: Double
            let artists: [Artist]
        }
        let result: Results?
    }

    private struct NeteaseLyrics: Decodable {
        struct Timed: Decodable { let lyric: String? }
        let lrc: Timed?
    }

    private struct LibraryTrack: Decodable {
        let trackName: String
        let artistName: String
        let albumName: String?
        let duration: Double?
        let syncedLyrics: String?
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    static func fetch(_ playback: IslandPlayback) async throws -> IslandLyrics? {
        guard let artist = playback.artist, !artist.isEmpty, let duration = playback.duration else { return nil }
        if playback.source.bundleIdentifier == "com.netease.163music",
           let lyrics = try await neteaseLyrics(title: playback.title, artist: artist, duration: duration) {
            return lyrics
        }
        let tracks: [LibraryTrack] = try await request(host: "lrclib.net", path: "/api/search",
                                                        query: [("track_name", playback.title), ("artist_name", artist)])
        let matching = tracks.filter {
            name($0.trackName) == name(playback.title) && name($0.artistName) == name(artist)
                && abs(($0.duration ?? 0) - duration) <= 2.5 && $0.syncedLyrics != nil
        }
        let track = matching.first { item in
            guard let album = playback.album, !album.isEmpty else { return false }
            return name(item.albumName ?? "") == name(album)
        } ?? matching.min { abs(($0.duration ?? 0) - duration) < abs(($1.duration ?? 0) - duration) }
        return parse(track?.syncedLyrics)
    }

    private static func neteaseLyrics(title: String, artist: String, duration: Double) async throws -> IslandLyrics? {
        let search: NeteaseSearch = try await request(host: "music.163.com", path: "/api/search/get/web",
                                                      query: [("s", "\(title) \(artist)"), ("type", "1"), ("limit", "20")])
        let choices = search.result?.songs?.filter {
            name($0.name) == name(title) && name($0.artists.map(\.name).joined()) == name(artist)
                && abs($0.duration / 1_000 - duration) <= 2.5
        } ?? []
        guard let song = choices.min(by: { abs($0.duration / 1_000 - duration) < abs($1.duration / 1_000 - duration) }) else {
            return nil
        }
        let result: NeteaseLyrics = try await request(host: "music.163.com", path: "/api/song/lyric",
                                                       query: [("id", String(song.id)), ("lv", "1"), ("tv", "-1")])
        return parse(result.lrc?.lyric)
    }

    private static func name(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func parse(_ text: String?) -> IslandLyrics? {
        guard let text else { return nil }
        let lyrics = IslandLyrics(text)
        return lyrics.lines.contains { !$0.text.isEmpty } ? lyrics : nil
    }

    private static func request<T: Decodable>(host: String, path: String, query: [(String, String)]) async throws -> T {
        try Task.checkCancellation()
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = path
        components.queryItems = query.map { URLQueryItem(name: $0.0, value: String($0.1.prefix(300))) }
        guard let url = components.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.setValue("Nooklet (macOS)", forHTTPHeaderField: "User-Agent")
        if host == "music.163.com" { request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer") }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 1_048_576 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}
