import Foundation
import AppKit
import Network
import CryptoKit
import Security

struct QueueItem: Identifiable, Equatable {
    let id: String
    let name: String
    let artist: String
    let imageURL: URL?
}

/// Optional Spotify Web API connection (PKCE, no secret) — used only for the "Up Next" queue.
/// Now-playing, lyrics and controls work without it via the Spotify desktop app.
final class SpotifyWeb: ObservableObject {
    static let shared = SpotifyWeb()
    static let redirectURI = "http://127.0.0.1:8974/callback"
    private static let port: UInt16 = 8974
    private static let scopes = "user-read-playback-state user-read-currently-playing"

    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var queue: [QueueItem] = []
    @Published private(set) var message: String?

    private var accessToken: String?
    private var expiry = Date.distantPast
    private var refreshToken: String? {
        // Only touch the Keychain when the token actually changes (each access can prompt for a password).
        didSet { if refreshToken != oldValue { Keychain.set(refreshToken, for: "spotify.refresh") } }
    }
    private var verifier = ""
    private var state = ""
    private var listener: NWListener?
    private var pollTimer: Timer?
    private var pending: DispatchWorkItem?

    private init() {
        // Up Next is optional: don't open the Keychain at all unless it's been set up.
        refreshToken = Settings.shared.spotifyClientID.isEmpty ? nil : Keychain.get("spotify.refresh")
        connected = refreshToken != nil && !Settings.shared.spotifyClientID.isEmpty
    }

    func start() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            self?.refreshQueue()
        }
        refreshQueue()
    }

    // MARK: - Auth

    func connect() {
        let clientID = Settings.shared.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            message = "Paste your Client ID first."
            return
        }
        verifier = SpotifyWeb.randomString(64)
        state = SpotifyWeb.randomString(16)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        guard startListener() else {
            message = "Port \(SpotifyWeb.port) is busy. Quit other apps using it and retry."
            return
        }
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: clientID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: SpotifyWeb.redirectURI),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "scope", value: SpotifyWeb.scopes),
            .init(name: "state", value: state),
        ]
        connecting = true
        message = "Finish signing in in your browser…"
        if let url = c.url { NSWorkspace.shared.open(url) }
    }

    func disconnect() {
        refreshToken = nil
        accessToken = nil
        connected = false
        queue = []
        message = nil
    }

    private func startListener() -> Bool {
        listener?.cancel()
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1",
                                                               port: NWEndpoint.Port(rawValue: SpotifyWeb.port)!)
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    self?.connecting = false
                    self?.message = "Couldn't open 127.0.0.1:\(SpotifyWeb.port). Quit other apps using that port and retry."
                }
            }
            l.start(queue: .main)
            listener = l
            return true
        } catch {
            return false
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .main)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self = self else { return }
            let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            let firstLine = request.components(separatedBy: "\r\n").first ?? ""
            let path = firstLine.components(separatedBy: " ").dropFirst().first ?? ""
            let comps = URLComponents(string: "http://127.0.0.1\(path)")
            let items = comps?.queryItems ?? []
            let code = items.first { $0.name == "code" }?.value
            let st = items.first { $0.name == "state" }?.value
            let err = items.first { $0.name == "error" }?.value

            let ok = comps?.path == "/callback" && code != nil && st == self.state
            let title = ok ? "Orbit is connected to Spotify" : "Spotify sign-in didn't finish"
            let detail = ok ? "You can close this tab." : (err ?? "Please try again from Orbit's settings.")
            let body = """
            <!doctype html><html><head><meta charset="utf-8"><title>Orbit</title>
            <style>body{background:#0b0b0d;color:#f2e6c9;font:16px -apple-system,system-ui;display:grid;place-items:center;height:100vh;margin:0}
            h1{font-weight:800;letter-spacing:-.02em}</style></head>
            <body><div><h1>\(title)</h1><p>\(detail)</p></div></body></html>
            """
            let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            conn.send(content: resp.data(using: .utf8), completion: .contentProcessed { _ in conn.cancel() })

            if comps?.path == "/callback" {
                self.listener?.cancel()
                self.listener = nil
                if ok, let code = code {
                    Task { await self.exchange(code: code) }
                } else {
                    self.connecting = false
                    self.message = "Sign-in cancelled (\(err ?? "unknown"))."
                }
            }
        }
    }

    private func exchange(code: String) async {
        let body = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": SpotifyWeb.redirectURI,
            "client_id": Settings.shared.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines),
            "code_verifier": verifier,
        ]
        let ok = await tokenRequest(body)
        await MainActor.run {
            self.connecting = false
            self.connected = ok
            self.message = ok ? "Connected." : "Couldn't get a token — check the Client ID and Redirect URI."
        }
        if ok { refreshQueue() }
    }

    private func tokenRequest(_ form: [String: String]) async -> Bool {
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form.map { "\($0.key)=\(SpotifyWeb.formEncode($0.value))" }
            .joined(separator: "&").data(using: .utf8)
        guard let result = try? await URLSession.shared.data(for: req),
              let http = result.1 as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let token = json["access_token"] as? String else { return false }
        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        let newRefresh = json["refresh_token"] as? String
        await MainActor.run {
            self.accessToken = token
            self.expiry = Date().addingTimeInterval(expiresIn - 60)
            if let r = newRefresh { self.refreshToken = r }
        }
        return true
    }

    private func validToken() async -> String? {
        if let t = accessToken, Date() < expiry { return t }
        guard let r = refreshToken else { return nil }
        let ok = await tokenRequest([
            "grant_type": "refresh_token",
            "refresh_token": r,
            "client_id": Settings.shared.spotifyClientID.trimmingCharacters(in: .whitespacesAndNewlines),
        ])
        if !ok {
            await MainActor.run {
                self.connected = false
                self.message = "Spotify session expired — reconnect in Settings."
            }
            return nil
        }
        return accessToken
    }

    // MARK: - Queue

    /// Debounced refresh after a track change.
    func refreshQueueSoon() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.refreshQueue() }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
    }

    func refreshQueue() {
        guard connected else { return }
        Task {
            guard let token = await self.validToken() else { return }
            var req = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player/queue")!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            guard let result = try? await URLSession.shared.data(for: req),
                  let http = result.1 as? HTTPURLResponse else { return }
            if http.statusCode == 401 {
                await MainActor.run { self.expiry = .distantPast }
                return
            }
            guard http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
                  let q = json["queue"] as? [[String: Any]] else { return }
            var seen = Set<String>()
            var items: [QueueItem] = []
            for t in q {
                let id = (t["id"] as? String) ?? UUID().uuidString
                if seen.contains(id) { continue }
                seen.insert(id)
                let name = (t["name"] as? String) ?? "Unknown"
                var artist = ""
                if let artists = t["artists"] as? [[String: Any]] {
                    artist = artists.compactMap { $0["name"] as? String }.joined(separator: ", ")
                } else if let show = t["show"] as? [String: Any] {
                    artist = (show["name"] as? String) ?? ""
                }
                var images: [[String: Any]] = []
                if let album = t["album"] as? [String: Any], let im = album["images"] as? [[String: Any]] {
                    images = im
                } else if let im = t["images"] as? [[String: Any]] {
                    images = im
                }
                let url = (images.last?["url"] as? String).flatMap(URL.init(string:))
                items.append(QueueItem(id: id, name: name, artist: artist, imageURL: url))
                if items.count >= 4 { break }
            }
            let found = items
            await MainActor.run { self.queue = found }
        }
    }

    // MARK: - Helpers

    private static func randomString(_ n: Int) -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var out = ""
        for _ in 0..<n { out.append(chars[Int.random(in: 0..<chars.count)]) }
        return out
    }

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
}

/// Minimal Keychain wrapper for the Spotify refresh token.
enum Keychain {
    private static let service = "Orbit"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: key]
        _ = SecItemDelete(base as CFDictionary)
        guard let value = value else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        _ = SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: key,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
