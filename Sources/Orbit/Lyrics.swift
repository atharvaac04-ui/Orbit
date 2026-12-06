import Foundation
import AppKit
import Combine

struct LyricLine: Equatable {
    var time: Double
    var text: String
}

/// Finds lyrics for the playing song and keeps them timed.
/// Order: your own .lrc file → LRCLIB (several smart searches) → plain lyrics timed automatically.
final class Lyrics: ObservableObject {
    static let shared = Lyrics()

    enum Status: Equatable { case idle, loading, synced, estimated, unsynced, instrumental, notFound }
    enum Source: Equatable { case none, localFile, lrclib }

    @Published private(set) var lines: [LyricLine] = []
    @Published private(set) var status: Status = .idle
    @Published private(set) var source: Source = .none
    /// Per-song timing nudge (⌃⌥[ / ⌃⌥]), remembered across launches.
    @Published private(set) var songOffset: Double = 0

    private var currentKey = ""
    private var currentTrack: TrackInfo?
    private var cache: [String: ([LyricLine], Status, Source)] = [:]
    private var songOffsets: [String: Double]

    /// True when every line has a time (real or estimated) and can drive the visualizers.
    var isTimed: Bool { status == .synced || status == .estimated }

    static var folderURL: URL {
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Music")
        return music.appendingPathComponent("Orbit Lyrics", isDirectory: true)
    }

    private init() {
        songOffsets = (UserDefaults.standard.dictionary(forKey: "songOffsets") as? [String: Double]) ?? [:]
    }

    func load(for t: TrackInfo) {
        let key = t.id
        currentKey = key
        currentTrack = t
        songOffset = songOffsets[key] ?? 0
        if let hit = cache[key] {
            lines = hit.0; status = hit.1; source = hit.2
            return
        }
        lines = []
        status = .loading
        source = .none
        Task {
            let result = await Lyrics.fetch(t)
            await MainActor.run {
                self.cache[key] = result
                guard self.currentKey == key else { return }
                self.lines = result.0
                self.status = result.1
                self.source = result.2
            }
        }
    }

    /// Re-reads lyrics for the current song (e.g. after dropping in a .lrc file).
    func reload() {
        guard let t = currentTrack else { return }
        cache.removeValue(forKey: t.id)
        load(for: t)
    }

    func nudge(_ delta: Double) {
        guard !currentKey.isEmpty else { return }
        songOffset = max(-5, min(5, ((songOffset + delta) * 100).rounded() / 100))
        songOffsets[currentKey] = songOffset == 0 ? nil : songOffset
        UserDefaults.standard.set(songOffsets, forKey: "songOffsets")
    }

    func resetNudge() { nudge(-songOffset) }

    static func openFolder() {
        try? FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folderURL)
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

    // MARK: - Matching helpers

    /// Lower-case, accent-free, punctuation-free text used to compare names.
    static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        let kept = folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// Title variants from most to least specific: "Song (feat. X) - 2011 Remaster" → "Song".
    static func titleVariants(_ name: String) -> [String] {
        var out = [name]
        func add(_ s: String) {
            let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if !v.isEmpty && !out.contains(v) { out.append(v) }
        }
        var s = name.replacingOccurrences(of: #"\s*[\(\[](feat|ft|with|prod)\.?[^\)\]]*[\)\]]"#, with: "",
                                          options: [.regularExpression, .caseInsensitive])
        add(s)
        s = s.replacingOccurrences(of: #"\s+-\s+.*$"#, with: "", options: .regularExpression)
        add(s)
        s = s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        add(s)
        return out
    }

    static func artistVariants(_ artist: String) -> [String] {
        let parts = artist.components(separatedBy: CharacterSet(charactersIn: ",&"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        var out: [String] = []
        if let first = parts.first { out.append(first) }
        if !out.contains(artist) { out.append(artist) }
        for p in parts.dropFirst() where !out.contains(p) { out.append(p) }
        return out
    }

    // MARK: - Fetching

    private static func request(_ path: String, _ items: [URLQueryItem]) async -> Any? {
        guard var c = URLComponents(string: "https://lrclib.net\(path)") else { return nil }
        c.queryItems = items
        guard let url = c.url else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Orbit for macOS 1.1 (personal music visualizer)", forHTTPHeaderField: "User-Agent")
        guard let result = try? await URLSession.shared.data(for: req),
              let http = result.1 as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: result.0)
    }

    private static func fetch(_ t: TrackInfo) async -> ([LyricLine], Status, Source) {
        // 0) Your own file wins.
        if let local = localFile(for: t) { return (local, .synced, .localFile) }

        let titles = titleVariants(t.name)
        let artists = artistVariants(t.artist)
        var plainFallback: String?

        // 1) Exact lookup (fast, precise).
        if let obj = await request("/api/get", [
            .init(name: "track_name", value: t.name),
            .init(name: "artist_name", value: artists.first ?? t.artist),
            .init(name: "album_name", value: t.album),
            .init(name: "duration", value: String(Int(t.duration.rounded()))),
        ]) as? [String: Any] {
            if (obj["instrumental"] as? Bool) == true { return ([], .instrumental, .lrclib) }
            if let r = synced(obj) { return (r, .synced, .lrclib) }
            plainFallback = obj["plainLyrics"] as? String
        }

        // 2) Searches with cleaned-up titles and each artist, scored by how well they match.
        var candidates: [[String: Any]] = []
        var queries: [[URLQueryItem]] = []
        for title in titles.prefix(3) {
            for artist in artists.prefix(2) {
                queries.append([.init(name: "track_name", value: title), .init(name: "artist_name", value: artist)])
            }
        }
        queries.append([.init(name: "q", value: "\(titles.last ?? t.name) \(artists.first ?? "")")])
        for q in queries {
            if let arr = await request("/api/search", q) as? [[String: Any]] {
                candidates.append(contentsOf: arr)
                if candidates.contains(where: { score($0, t) >= 3 && synced($0) != nil }) { break }
            }
        }
        let ranked = candidates
            .filter { score($0, t) >= 1 }
            .sorted { score($0, t) > score($1, t) }
        if let best = ranked.first(where: { synced($0) != nil }), let r = synced(best) {
            return (r, .synced, .lrclib)
        }
        if ranked.first.map({ ($0["instrumental"] as? Bool) == true }) == true {
            return ([], .instrumental, .lrclib)
        }
        if plainFallback == nil {
            plainFallback = ranked.compactMap { $0["plainLyrics"] as? String }.first(where: { !$0.isEmpty })
        }

        // 3) Only plain lyrics exist: time them across the song so the visualizers still work.
        if let plain = plainFallback, !plain.isEmpty, t.duration > 20 {
            let est = estimate(plain: plain, duration: t.duration)
            if !est.isEmpty { return (est, .estimated, .lrclib) }
        }
        return ([], .notFound, .none)
    }

    /// 0–5: how confidently a search result is the playing song.
    private static func score(_ obj: [String: Any], _ t: TrackInfo) -> Int {
        var s = 0
        let d = (obj["duration"] as? Double) ?? 0
        if abs(d - t.duration) < 3 { s += 2 } else if abs(d - t.duration) < 10 { s += 1 } else if d > 0 { s -= 2 }
        let name = normalize((obj["trackName"] as? String) ?? "")
        let want = normalize(titleVariants(t.name).last ?? t.name)
        if !name.isEmpty && (name == want || name.hasPrefix(want) || want.hasPrefix(name)) { s += 2 }
        let artist = normalize((obj["artistName"] as? String) ?? "")
        if artistVariants(t.artist).contains(where: { let a = normalize($0); return !a.isEmpty && artist.contains(a) }) { s += 1 }
        return s
    }

    private static func synced(_ obj: [String: Any]) -> [LyricLine]? {
        guard let text = obj["syncedLyrics"] as? String, !text.isEmpty else { return nil }
        let parsed = parseLRC(text)
        return parsed.isEmpty ? nil : parsed
    }

    /// Looks for "~/Music/Orbit Lyrics/Artist - Title.lrc" (or just "Title.lrc").
    private static func localFile(for t: TrackInfo) -> [LyricLine]? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: folderURL, includingPropertiesForKeys: nil)
        else { return nil }
        let title = normalize(titleVariants(t.name).last ?? t.name)
        let artist = normalize(artistVariants(t.artist).first ?? t.artist)
        let wanted = [normalize("\(artist) \(title)"), title]
        for f in files where f.pathExtension.lowercased() == "lrc" {
            let base = normalize(f.deletingPathExtension().lastPathComponent)
            if wanted.contains(base), let text = try? String(contentsOf: f, encoding: .utf8) {
                let parsed = parseLRC(text)
                if !parsed.isEmpty { return parsed }
            }
        }
        return nil
    }

    /// Spreads plain lyrics over the song, weighted by syllables, leaving room for an intro and outro.
    static func estimate(plain: String, duration: Double) -> [LyricLine] {
        let rawLines = plain.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var lines: [String] = []
        for l in rawLines {
            if l.isEmpty {
                if let last = lines.last, !last.isEmpty { lines.append("") }   // keep one gap per break
            } else {
                lines.append(l)
            }
        }
        let weights = lines.map { $0.isEmpty ? 4.0 : Double(max(3, LyricTiming.syllables(in: $0))) + 2 }
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }
        let start = min(18, duration * 0.08), end = duration * 0.95
        var t = start
        var out: [LyricLine] = []
        for (i, l) in lines.enumerated() {
            out.append(LyricLine(time: t, text: l))
            t += (end - start) * weights[i] / total
        }
        return out
    }

    static func parseLRC(_ text: String) -> [LyricLine] {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{1,2}(?:[.:]\d{1,3})?)\]"#) else { return [] }
        var out: [LyricLine] = []
        for raw in text.components(separatedBy: .newlines) {
            let ns = raw as NSString
            let matches = re.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = matches.last else { continue }
            var lyric = ns.substring(from: last.range.location + last.range.length)
                .trimmingCharacters(in: .whitespaces)
            // Strip word-level tags from "enhanced" LRC (<00:12.34>) — line timing is used.
            lyric = lyric.replacingOccurrences(of: #"<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>"#, with: "",
                                               options: .regularExpression)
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
