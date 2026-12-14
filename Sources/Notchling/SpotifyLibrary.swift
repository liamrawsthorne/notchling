import Foundation
#if canImport(AppKit)
import AppKit
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// "Save to my discovery playlist": signs in to the Spotify Web API with your
/// own app's Client ID (PKCE, no secret needed) and adds the current track to
/// the playlist you pick.
@MainActor
final class SpotifyLibrary: ObservableObject {
    enum Status: Equatable {
        case notConnected
        case connecting
        case connected(String)      // display name
        case failed(String)
    }

    struct Playlist: Identifiable, Equatable, Codable, Sendable {
        var id: String
        var name: String
    }

    static let port: UInt16 = 43821
    static var redirectURI: String { "http://127.0.0.1:\(port)/callback" }
    static let scopes = "playlist-read-private playlist-read-collaborative playlist-modify-public playlist-modify-private"
    private static let refreshKey = "spotify-refresh-token"

    @Published private(set) var status: Status = .notConnected
    @Published var clientID: String {
        didSet { defaults.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "spotifyClientID") }
    }
    @Published private(set) var playlists: [Playlist] = []
    @Published private(set) var target: Playlist?
    @Published private(set) var savedURIs: Set<String> = []
    @Published private(set) var savingURI: String?
    @Published private(set) var lastError: String?

    weak var alerts: AlertCenter?

    private let defaults = UserDefaults(suiteName: "dev.notchling.pet") ?? .standard
    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var userID: String?

    init() {
        clientID = (UserDefaults(suiteName: "dev.notchling.pet") ?? .standard).string(forKey: "spotifyClientID") ?? ""
        if let data = defaults.data(forKey: "spotifyTarget"),
           let saved = try? JSONDecoder().decode(Playlist.self, from: data) {
            target = saved
        }
    }

    var isReady: Bool {
        if case .connected = status, target != nil { return true }
        return false
    }

    /// Picks up an existing sign-in at launch.
    func start() {
        guard SecretStore.read(account: SpotifyLibrary.refreshKey) != nil, !clientID.isEmpty else { return }
        Task { await loadAccount() }
    }

    // MARK: Connecting

    func connect() {
        let client = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !client.isEmpty else {
            status = .failed("Paste your app's Client ID first.")
            return
        }
        status = .connecting

        let verifier = PKCE.randomString(length: 64)
        let state = PKCE.randomString(length: 16)
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: client),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: SpotifyLibrary.redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: PKCE.challenge(for: verifier)),
            URLQueryItem(name: "scope", value: SpotifyLibrary.scopes),
            URLQueryItem(name: "state", value: state),
        ]
        guard let url = components?.url else {
            status = .failed("Couldn't build the sign-in link.")
            return
        }

        Task {
            // Start listening before opening the browser so the redirect can't beat us.
            async let callback = LoopbackServer.waitForCallback(port: SpotifyLibrary.port, timeout: 180,
                                                                 page: LoopbackServer.successPage)
            #if canImport(AppKit)
            NSWorkspace.shared.open(url)
            #endif
            guard let path = await callback,
                  let query = URLComponents(string: "http://127.0.0.1\(path)")?.queryItems else {
                status = .failed("Sign-in timed out. Try again.")
                return
            }
            let values = Dictionary(query.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            if let error = values["error"] {
                status = .failed(error == "access_denied" ? "You declined access." : "Spotify said: \(error)")
                return
            }
            guard values["state"] == state, let code = values["code"] else {
                status = .failed("Sign-in didn't match. Try again.")
                return
            }
            await exchange(code: code, verifier: verifier, client: client)
        }
    }

    func disconnect() {
        SecretStore.delete(account: SpotifyLibrary.refreshKey)
        accessToken = nil
        accessExpiry = .distantPast
        userID = nil
        playlists = []
        savedURIs = []
        status = .notConnected
    }

    func choose(_ playlist: Playlist?) {
        target = playlist
        savedURIs = []
        if let playlist, let data = try? JSONEncoder().encode(playlist) {
            defaults.set(data, forKey: "spotifyTarget")
            Task { await loadTargetItems() }
        } else {
            defaults.removeObject(forKey: "spotifyTarget")
        }
    }

    // MARK: Saving

    func isSaved(_ trackID: String) -> Bool { savedURIs.contains(trackID) }

    func save(_ track: NowPlaying) {
        guard let target, track.trackID.hasPrefix("spotify:track:"), savingURI == nil else { return }
        let uri = track.trackID
        if savedURIs.contains(uri) { return }
        savingURI = uri

        Task {
            defer { savingURI = nil }
            guard let token = await validToken() else { return }
            let body = try? JSONSerialization.data(withJSONObject: ["uris": [uri]])
            var result = await SpotifyHTTP.send("POST", "https://api.spotify.com/v1/playlists/\(target.id)/items",
                                                token: token, jsonBody: body)
            if result.status == 401, let fresh = await validToken(forceRefresh: true) {
                result = await SpotifyHTTP.send("POST", "https://api.spotify.com/v1/playlists/\(target.id)/items",
                                                token: fresh, jsonBody: body)
            }
            switch result.status {
            case 200..<300:
                savedURIs.insert(uri)
                lastError = nil
                alerts?.post(NotchAlert(id: "saved:\(uri)", kind: .saved, title: "Saved to \(target.name)",
                                        subtitle: "\(track.title) — \(track.artist)", symbol: "heart.fill"))
            case 403:
                lastError = "Spotify refused. Is \(target.name) yours, and are you on the app's user list?"
            case 404:
                lastError = "Couldn't find \(target.name). Pick the playlist again."
            default:
                lastError = "Couldn't save (error \(result.status))."
            }
        }
    }

    // MARK: Tokens

    private func exchange(code: String, verifier: String, client: String) async {
        let result = await SpotifyHTTP.form("https://accounts.spotify.com/api/token", fields: [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": SpotifyLibrary.redirectURI,
            "client_id": client,
            "code_verifier": verifier,
        ])
        guard applyTokens(result) else {
            status = .failed("Spotify didn't accept the sign-in (error \(result.status)). Check the Client ID and redirect URI.")
            return
        }
        await loadAccount()
    }

    /// Returns a usable access token, refreshing it if needed.
    private func validToken(forceRefresh: Bool = false) async -> String? {
        if !forceRefresh, let accessToken, accessExpiry.timeIntervalSinceNow > 60 { return accessToken }
        guard let refresh = SecretStore.read(account: SpotifyLibrary.refreshKey) else {
            status = .notConnected
            return nil
        }
        let result = await SpotifyHTTP.form("https://accounts.spotify.com/api/token", fields: [
            "grant_type": "refresh_token",
            "refresh_token": refresh,
            "client_id": clientID.trimmingCharacters(in: .whitespacesAndNewlines),
        ])
        guard applyTokens(result) else {
            if result.status == 400 || result.status == 401 {
                SecretStore.delete(account: SpotifyLibrary.refreshKey)
                status = .failed("Spotify sign-in expired. Connect again.")
            } else {
                lastError = "Couldn't reach Spotify."
            }
            return nil
        }
        return accessToken
    }

    private func applyTokens(_ result: SpotifyHTTP.Result) -> Bool {
        guard (200..<300).contains(result.status),
              let json = result.json as? [String: Any],
              let token = json["access_token"] as? String else { return false }
        accessToken = token
        let seconds = (json["expires_in"] as? NSNumber)?.doubleValue ?? 3600
        accessExpiry = Date().addingTimeInterval(seconds)
        if let refresh = json["refresh_token"] as? String {
            _ = SecretStore.save(refresh, account: SpotifyLibrary.refreshKey)
        }
        return true
    }

    // MARK: Account and playlists

    private func loadAccount() async {
        guard let token = await validToken() else { return }

        let me = await SpotifyHTTP.send("GET", "https://api.spotify.com/v1/me", token: token)
        guard let profile = me.json as? [String: Any], let id = profile["id"] as? String else {
            status = .failed("Couldn't read your Spotify profile (error \(me.status)).")
            return
        }
        userID = id
        status = .connected((profile["display_name"] as? String) ?? id)

        // Your own and collaborative playlists: the ones you can add to.
        var found: [Playlist] = []
        var next: String? = "https://api.spotify.com/v1/me/playlists?limit=50"
        var pages = 0
        while let url = next, pages < 6 {
            let page = await SpotifyHTTP.send("GET", url, token: token)
            guard let json = page.json as? [String: Any] else { break }
            for item in (json["items"] as? [[String: Any]]) ?? [] {
                guard let playlistID = item["id"] as? String, let name = item["name"] as? String else { continue }
                let owner = (item["owner"] as? [String: Any])?["id"] as? String
                let collaborative = (item["collaborative"] as? Bool) ?? false
                if owner == id || collaborative {
                    found.append(Playlist(id: playlistID, name: name))
                }
            }
            next = json["next"] as? String
            pages += 1
        }
        playlists = found
        await loadTargetItems()
    }

    /// Remembers what's already in the playlist so the heart shows filled.
    private func loadTargetItems() async {
        guard let target, let token = await validToken() else { return }
        var uris = Set<String>()
        var next: String? = "https://api.spotify.com/v1/playlists/\(target.id)/items?limit=50"
        var pages = 0
        while let url = next, pages < 20 {
            let page = await SpotifyHTTP.send("GET", url, token: token)
            guard let json = page.json as? [String: Any] else { break }
            for entry in (json["items"] as? [[String: Any]]) ?? [] {
                // The playlist entry's object is called "item" now ("track" before 2026).
                let object = (entry["item"] as? [String: Any]) ?? (entry["track"] as? [String: Any])
                if let uri = object?["uri"] as? String { uris.insert(uri) }
            }
            next = json["next"] as? String
            pages += 1
        }
        if self.target == target { savedURIs = uris }
    }
}

// MARK: - HTTP

enum SpotifyHTTP {
    struct Result: Sendable {
        var status: Int
        var data: Data

        var json: Any? { try? JSONSerialization.jsonObject(with: data) }
    }

    static func send(_ method: String, _ urlString: String, token: String, jsonBody: Data? = nil) async -> Result {
        guard let url = URL(string: urlString) else { return Result(status: -1, data: Data()) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let jsonBody {
            request.httpBody = jsonBody
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return await perform(request)
    }

    static func form(_ urlString: String, fields: [String: String]) async -> Result {
        guard let url = URL(string: urlString) else { return Result(status: -1, data: Data()) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = fields
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
            }
            .joined(separator: "&")
            .data(using: .utf8)
        return await perform(request)
    }

    private static func perform(_ request: URLRequest) async -> Result {
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            return Result(status: (response as? HTTPURLResponse)?.statusCode ?? 0, data: data)
        } catch {
            return Result(status: 0, data: Data())
        }
    }
}

// MARK: - PKCE

enum PKCE {
    static func randomString(length: Int) -> String {
        let characters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<length).map { _ in characters.randomElement() ?? "a" })
    }

    /// base64url(SHA-256(verifier)), without padding.
    static func challenge(for verifier: String) -> String {
        let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
        return digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - One-shot local web server for the sign-in redirect

enum LoopbackServer {
    static let successPage = """
    <!doctype html><html><head><meta charset="utf-8"><title>Notchling</title></head>
    <body style="font-family:-apple-system,sans-serif;background:#0b0b0c;color:#e8e8e8;display:grid;place-items:center;height:100vh;margin:0">
    <div style="text-align:center"><h2>Notchling is connected to Spotify</h2><p>You can close this tab.</p></div>
    </body></html>
    """

    /// Waits on its own thread for the browser to hit /callback, then returns the path with its query.
    static func waitForCallback(port: UInt16, timeout: TimeInterval, page: String) async -> String? {
        await withCheckedContinuation { continuation in
            Thread {
                continuation.resume(returning: listen(port: port, timeout: timeout, page: page))
            }.start()
        }
    }

    private static func listen(port: UInt16, timeout: TimeInterval, page: String) -> String? {
        #if canImport(Glibc)
        let streamType = Int32(SOCK_STREAM.rawValue)
        #else
        let streamType = SOCK_STREAM
        #endif
        let server = socket(AF_INET, streamType, 0)
        guard server >= 0 else { return nil }
        defer { close(server) }

        var reuse: Int32 = 1
        setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(server, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Glue.listenOn(server) else { return nil }

        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            var waiting = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
            guard poll(&waiting, 1, 500) > 0 else { continue }

            let client = accept(server, nil, nil)
            guard client >= 0 else { continue }
            defer { close(client) }

            var buffer = [UInt8](repeating: 0, count: 8192)
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { continue }

            // "GET /callback?code=…&state=… HTTP/1.1"
            let request = String(decoding: buffer[0..<count], as: UTF8.self)
            let firstLine = request.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2, parts[1].hasPrefix("/callback") else {
                respond(client, status: "404 Not Found", body: "")
                continue
            }
            respond(client, status: "200 OK", body: page)
            return String(parts[1])
        }
        return nil
    }

    private static func respond(_ client: Int32, status: String, body: String) {
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        let bytes = Array(response.utf8)
        _ = bytes.withUnsafeBufferPointer { write(client, $0.baseAddress, $0.count) }
    }
}

/// `listen` the C function, kept apart from LoopbackServer.listen(port:…) above.
private enum Glue {
    static func listenOn(_ socket: Int32) -> Bool {
        listen(socket, 4) == 0
    }
}
