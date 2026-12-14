import AppKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let spotifyBundleID = "com.spotify.client"

struct NowPlaying: Equatable {
    var trackID: String
    var title: String
    var artist: String
    var album: String
    var duration: Double        // seconds
    var position: Double        // seconds, as of `positionAt`
    var positionAt: Date
    var isPlaying: Bool

    func currentPosition(at date: Date = Date()) -> Double {
        guard isPlaying else { return position }
        let moved = position + date.timeIntervalSince(positionAt)
        return duration > 0 ? min(duration, moved) : moved
    }
}

/// One `com.spotify.client.PlaybackStateChanged` broadcast, copied out of its userInfo.
struct SpotifyEvent: Sendable {
    var state: String?
    var trackID: String?
    var title: String?
    var artist: String?
    var album: String?
    var durationMs: Double?
    var position: Double?

    init(userInfo: [AnyHashable: Any]) {
        state = userInfo["Player State"] as? String
        trackID = userInfo["Track ID"] as? String
        title = userInfo["Name"] as? String
        artist = userInfo["Artist"] as? String
        album = userInfo["Album"] as? String
        durationMs = (userInfo["Duration"] as? NSNumber)?.doubleValue
        position = (userInfo["Playback Position"] as? NSNumber)?.doubleValue
    }
}

/// Listens for Spotify's distributed notification. It has to be delivered
/// immediately: Notchling is never the active app, so the default (queue
/// until active) would mean it never hears a thing.
final class SpotifyNotificationBridge: NSObject {
    var onEvent: ((SpotifyEvent) -> Void)?

    func start() {
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handle(_:)),
            name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
    }

    @objc private func handle(_ note: Notification) {
        onEvent?(SpotifyEvent(userInfo: note.userInfo ?? [:]))
    }
}

/// What Spotify is doing, plus play/pause/skip.
/// Reading track changes needs no permission. Controls (and the initial read
/// at launch) go through AppleScript, which asks once for Automation access.
@MainActor
final class SpotifyMonitor: ObservableObject {
    @Published private(set) var nowPlaying: NowPlaying?
    @Published private(set) var artwork: NSImage?
    @Published private(set) var isRunning = false
    @Published private(set) var needsAutomationPermission = false
    @Published private(set) var volume = 50          // 0–100
    @Published private(set) var shuffling = false
    @Published private(set) var repeating = false

    var isPlaying: Bool { nowPlaying?.isPlaying ?? false }

    private let bridge = SpotifyNotificationBridge()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var artworkTrackID: String?
    private var knownArtworkURL: [String: String] = [:]
    /// After you seek, trust our own position for a moment: Spotify can report the old one briefly.
    private var seekGraceUntil = Date.distantPast
    private var lastVolumeSent = Date.distantPast

    private static var spotifyIsRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: spotifyBundleID).isEmpty
    }

    func start() {
        bridge.onEvent = { [weak self] event in
            Task { @MainActor in self?.apply(event) }
        }
        bridge.start()

        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == spotifyBundleID else { return }
            Task { @MainActor in self?.spotifyQuit() }
        })
        workspaceObservers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == spotifyBundleID else { return }
            Task { @MainActor in
                self?.isRunning = true
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await self?.refresh()
            }
        })

        isRunning = SpotifyMonitor.spotifyIsRunning
        Task { await refresh() }
    }

    // MARK: Controls

    func playPause() {
        if var track = nowPlaying {
            // Flip immediately so the UI feels instant; Spotify confirms a moment later.
            track.position = track.currentPosition()
            track.positionAt = Date()
            track.isPlaying.toggle()
            nowPlaying = track
        }
        send("playpause")
    }

    func next() { send("next track") }
    func previous() { send("previous track") }

    /// Jump to a point in the track (seconds).
    func seek(to seconds: Double) {
        guard var track = nowPlaying, track.duration > 0 else { return }
        let target = min(max(0, seconds), track.duration - 0.5)
        track.position = target
        track.positionAt = Date()
        nowPlaying = track
        seekGraceUntil = Date().addingTimeInterval(2)
        send("set player position to \(String(format: "%.2f", target))")
    }

    /// Volume 0–100. While dragging, sends at most a few times a second; the final value always goes.
    func setVolume(_ level: Int, final: Bool) {
        let clamped = min(100, max(0, level))
        volume = clamped
        guard final || Date().timeIntervalSince(lastVolumeSent) > 0.15 else { return }
        lastVolumeSent = Date()
        send("set sound volume to \(clamped)", refreshAfter: final)
    }

    func toggleShuffle() {
        shuffling.toggle()
        send("set shuffling to \(shuffling)")
    }

    func toggleRepeat() {
        repeating.toggle()
        send("set repeating to \(repeating)")
    }

    func launch() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: spotifyBundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func send(_ command: String, refreshAfter: Bool = true) {
        guard SpotifyMonitor.spotifyIsRunning else { return }
        let line = "tell application id \"\(spotifyBundleID)\" to \(command)"
        Task {
            let result = await Task.detached { Shell.osascript([line]) }.value
            if case .denied = result { needsAutomationPermission = true }
            guard refreshAfter else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            await refresh()
        }
    }

    // MARK: Reading state

    /// Ask Spotify directly (AppleScript). Used at launch, when the panel is
    /// open, and after a control button, mainly for the exact position and artwork.
    func refresh() async {
        guard SpotifyMonitor.spotifyIsRunning else {
            spotifyQuit()
            return
        }
        isRunning = true

        let result = await Task.detached { Shell.osascript(SpotifyScript.status) }.value
        switch result {
        case .denied:
            needsAutomationPermission = true
        case .failed:
            break
        case .output(let text):
            needsAutomationPermission = false
            applyScriptOutput(text)
        }
    }

    private func applyScriptOutput(_ text: String) {
        if text == "notrunning" {
            spotifyQuit()
            return
        }
        if text == "stopped" {
            nowPlaying = nil
            artwork = nil
            artworkTrackID = nil
            return
        }
        let parts = text.components(separatedBy: SpotifyScript.separator)
        guard parts.count >= 8 else { return }

        let trackID = parts[4]
        let duration = (SpotifyScript.number(parts[5]) ?? 0) / 1000
        var position = SpotifyScript.number(parts[6]) ?? 0
        // Some Spotify versions report the position in milliseconds.
        if duration > 0, position > duration + 5, position / 1000 <= duration + 5 {
            position /= 1000
        }
        if !parts[7].isEmpty { knownArtworkURL[trackID] = parts[7] }

        if parts.count >= 11 {
            shuffling = parts[8] == "true"
            repeating = parts[9] == "true"
            if let level = SpotifyScript.number(parts[10]) { volume = Int(level.rounded()) }
        }

        // Just seeked? Keep our own position rather than a possibly stale one.
        if Date() < seekGraceUntil, let current = nowPlaying, current.trackID == trackID {
            position = current.currentPosition()
        }

        nowPlaying = NowPlaying(
            trackID: trackID,
            title: parts[1],
            artist: parts[2],
            album: parts[3],
            duration: duration,
            position: position,
            positionAt: Date(),
            isPlaying: parts[0] == "playing"
        )
        loadArtworkIfNeeded()
    }

    private func apply(_ event: SpotifyEvent) {
        isRunning = true
        if event.state == "Stopped" {
            nowPlaying = nil
            artwork = nil
            artworkTrackID = nil
            return
        }
        guard let trackID = event.trackID else { return }

        let playing = event.state == "Playing"
        let previous = nowPlaying
        let sameTrack = previous?.trackID == trackID
        let position = event.position ?? (sameTrack ? (previous?.currentPosition() ?? 0) : 0)

        nowPlaying = NowPlaying(
            trackID: trackID,
            title: event.title ?? (sameTrack ? previous?.title ?? "" : ""),
            artist: event.artist ?? (sameTrack ? previous?.artist ?? "" : ""),
            album: event.album ?? (sameTrack ? previous?.album ?? "" : ""),
            duration: event.durationMs.map { $0 / 1000 } ?? (sameTrack ? previous?.duration ?? 0 : 0),
            position: position,
            positionAt: Date(),
            isPlaying: playing
        )
        loadArtworkIfNeeded()
    }

    private func spotifyQuit() {
        isRunning = false
        nowPlaying = nil
        artwork = nil
        artworkTrackID = nil
    }

    private func loadArtworkIfNeeded() {
        guard let track = nowPlaying, track.trackID != artworkTrackID else { return }
        artworkTrackID = track.trackID
        let trackID = track.trackID
        let knownURL = knownArtworkURL[trackID]
        Task {
            let data = await SpotifyArtwork.fetch(trackID: trackID, artworkURL: knownURL)
            guard nowPlaying?.trackID == trackID else { return }
            artwork = data.flatMap { NSImage(data: $0) }
        }
    }
}

enum SpotifyScript {
    static let separator = "|~|"

    /// AppleScript writes numbers in your locale ("12,5") and sometimes in
    /// scientific notation ("8.8614E+4").
    static func number(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    /// Never launches Spotify: it bails out unless it's already running.
    static let status: [String] = [
        "if application id \"\(spotifyBundleID)\" is running then",
        "tell application id \"\(spotifyBundleID)\"",
        "set s to (player state as string)",
        "if s is \"stopped\" then return \"stopped\"",
        "set t to current track",
        "set art to \"\"",
        "try",
        "set art to artwork url of t",
        "end try",
        "set sep to \"\(separator)\"",
        "return s & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & (id of t) & sep & ((duration of t) as string) & sep & ((player position) as string) & sep & art & sep & (shuffling as string) & sep & (repeating as string) & sep & ((sound volume) as string)",
        "end tell",
        "end if",
        "return \"notrunning\"",
    ]
}

enum SpotifyArtwork {
    /// Uses the artwork URL from AppleScript when we have it, otherwise asks
    /// Spotify's public oEmbed endpoint (no login needed) for the cover.
    static func fetch(trackID: String, artworkURL: String?) async -> Data? {
        var imageURL = artworkURL.flatMap { URL(string: $0) }

        if imageURL == nil, trackID.hasPrefix("spotify:track:") {
            let id = String(trackID.dropFirst("spotify:track:".count))
            var components = URLComponents(string: "https://open.spotify.com/oembed")
            components?.queryItems = [URLQueryItem(name: "url", value: "https://open.spotify.com/track/\(id)")]
            if let url = components?.url,
               let response = try? await URLSession.shared.data(from: url),
               let json = try? JSONSerialization.jsonObject(with: response.0) as? [String: Any],
               let thumbnail = json["thumbnail_url"] as? String {
                imageURL = URL(string: thumbnail)
            }
        }

        guard let imageURL, let response = try? await URLSession.shared.data(from: imageURL) else { return nil }
        return response.0
    }
}

enum ScriptResult: Sendable {
    case output(String)
    case denied
    case failed
}

/// Small helpers for running system command-line tools off the main thread.
enum Shell {
    static func run(_ executable: String, _ arguments: [String]) -> (status: Int32, out: String, err: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe
        do {
            try process.run()
        } catch {
            return (-1, "", "\(error)")
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        let err = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
    }

    static func osascript(_ lines: [String]) -> ScriptResult {
        let result = run("/usr/bin/osascript", lines.flatMap { ["-e", $0] })
        if result.status == 0 {
            return .output(result.out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if result.err.contains("-1743") || result.err.localizedCaseInsensitiveContains("not authorized") {
            return .denied
        }
        return .failed
    }
}
