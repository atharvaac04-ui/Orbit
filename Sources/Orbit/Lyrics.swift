import Foundation
import Combine

struct LyricLine: Equatable {
    var time: Double
    var text: String
}

/// Fetches time-synced lyrics from LRCLIB (free, no key) and tracks the current line.
final class Lyrics: ObservableObject {
    static let shared = Lyrics()

    enum Status: Equatable { case idle, loading, synced, unsynced, instrumental, notFound }

    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var status: Status = .idle
    private var currentKey = ""
    private var cache: [String: ([LyricLine], Status)] = [:]

    private init() {}

    func load(for t: TrackInfo) {
        let key = t.id
        currentKey = key
        if let hit = cache[key] {
            lines = hit.0; status = hit.1
            return
        }
        lines = []
        status = .loading
        Task {
            let result = await Lyrics.fetch(t)
            await MainActor.run {
                self.cache[key] = result
                guard self.currentKey == key else { return }
                self.lines = result.0
                self.status = result.1
            }
        }
    }

    /// Index of the line that should be on screen at `position`, or nil before the first line.
    func index(at position: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var lo = 0, hi = lines.count - 1, ans: Int? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lines[mid].time <= position { ans = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return ans
    }

    // MARK: - Networking

    private static func cleaned(_ name: String) -> String {
        var s = name
        for pattern in [#"\s*[\(\[](feat|ft|with|prod)\.?[^\)\]]*[\)\]]"#, #"\s+-\s+.*$"#] {
            s = s.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    private static func request(_ path: String, _ items: [URLQueryItem]) async -> Any? {
        var c = URLComponents(string: "https://lrclib.net\(path)")!
        c.queryItems = items
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Orbit for macOS 1.0 (personal music visualizer)", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: req),
              let http = result.1 as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: result.0)
    }

    private static func fetch(_ t: TrackInfo) async -> ([LyricLine], Status) {
        let artist = t.artist.components(separatedBy: ",").first ?? t.artist
        // 1) Exact match on name/artist/album/duration.
        if let obj = await request("/api/get", [
            .init(name: "track_name", value: t.name),
            .init(name: "artist_name", value: artist),
            .init(name: "album_name", value: t.album),
            .init(name: "duration", value: String(Int(t.duration.rounded()))),
        ]) as? [String: Any], let r = interpret(obj) {
            return r
        }
        // 2) Fuzzy search with a cleaned-up title.
        let title = cleaned(t.name)
        if let arr = await request("/api/search", [
            .init(name: "track_name", value: title),
            .init(name: "artist_name", value: artist),
        ]) as? [[String: Any]], !arr.isEmpty {
            let close = arr.filter { item in
                let d = (item["duration"] as? Double) ?? 0
                return abs(d - t.duration) < 6
            }
            let pick = close.first(where: { ($0["syncedLyrics"] as? String)?.isEmpty == false })
                ?? arr.first(where: { ($0["syncedLyrics"] as? String)?.isEmpty == false })
                ?? close.first ?? arr.first
            if let pick = pick, let r = interpret(pick) { return r }
        }
        return ([], .notFound)
    }

    private static func interpret(_ obj: [String: Any]) -> ([LyricLine], Status)? {
        if (obj["instrumental"] as? Bool) == true { return ([], .instrumental) }
        if let synced = obj["syncedLyrics"] as? String, !synced.isEmpty {
            let parsed = parseLRC(synced)
            if !parsed.isEmpty { return (parsed, .synced) }
        }
        if let plain = obj["plainLyrics"] as? String, !plain.isEmpty {
            return ([], .unsynced)
        }
        return nil
    }

    static func parseLRC(_ text: String) -> [LyricLine] {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#) else { return [] }
        var out: [LyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = re.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            let lyric = ns.substring(from: last.range.location + last.range.length)
                .trimmingCharacters(in: .whitespaces)
            for m in matches {
                let mins = Double(ns.substring(with: m.range(at: 1))) ?? 0
                let secs = Double(ns.substring(with: m.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                out.append(LyricLine(time: mins * 60 + secs, text: lyric))
            }
        }
        return out.sorted { $0.time < $1.time }
    }
}
