import Foundation

// MARK: - Files shared with the hook script

/// Claude Code runs a tiny shell script on each hook event. The script drops the
/// event's JSON into ~/.notchling/events, and Notchling picks it up from there.
/// That way the hook returns instantly and works whether or not Notchling is running.
enum ClaudeHookFiles {
    /// Your home folder. Overridable so tests can point it at a scratch folder.
    static var home = FileManager.default.homeDirectoryForCurrentUser

    static var root: URL { home.appendingPathComponent(".notchling") }
    static var events: URL { root.appendingPathComponent("events") }
    static var script: URL { root.appendingPathComponent("claude-hook.sh") }

    /// What goes into Claude Code's settings.json.
    static let command = "sh ~/.notchling/claude-hook.sh"
    static let marker = ".notchling/claude-hook.sh"

    static let scriptBody = """
    #!/bin/sh
    # Notchling <- Claude Code. Saves each hook event where Notchling can see it.
    # Never blocks Claude Code: it always exits 0 straight away.
    dir="$HOME/.notchling/events"
    mkdir -p "$dir" 2>/dev/null || exit 0
    tmp="$dir/.$$.tmp"
    {
      printf '{"app":"%s","received":%s,"hook":' "${__CFBundleIdentifier:-$TERM_PROGRAM}" "$(date +%s)"
      cat
      printf '}\\n'
    } > "$tmp" 2>/dev/null && mv "$tmp" "$dir/$(date +%s)-$$.json" 2>/dev/null
    exit 0
    """

    /// Reads and deletes every waiting event. Events older than 15 minutes
    /// (left over from when Notchling wasn't running) are thrown away.
    static func drain(now: Date = Date()) -> [ClaudeHookEvent] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: events.path) else { return [] }
        var result: [ClaudeHookEvent] = []
        for name in names where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let file = events.appendingPathComponent(name)
            let data = try? Data(contentsOf: file)
            try? fm.removeItem(at: file)
            guard let data, let event = parse(data), now.timeIntervalSince(event.received) < 15 * 60 else { continue }
            result.append(event)
        }
        return result.sorted { $0.received < $1.received }
    }

    static func parse(_ data: Data) -> ClaudeHookEvent? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let hook = json["hook"] as? [String: Any],
              let name = hook["hook_event_name"] as? String,
              let session = hook["session_id"] as? String else { return nil }

        let received = (json["received"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } ?? Date()
        let app = (json["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return ClaudeHookEvent(
            name: name,
            sessionID: session,
            cwd: hook["cwd"] as? String,
            message: hook["message"] as? String,
            notificationType: hook["notification_type"] as? String,
            app: app,
            received: received
        )
    }
}

struct ClaudeHookEvent: Sendable {
    var name: String
    var sessionID: String
    var cwd: String?
    var message: String?
    var notificationType: String?
    var app: String?
    var received: Date
}

// MARK: - Installing the hooks into Claude Code's settings

enum ClaudeHookInstaller {
    /// Notification = waiting for you; Stop = finished; the rest mean "working
    /// again" or "gone", which clears the alert.
    static let events = ["Notification", "Stop", "UserPromptSubmit", "PostToolUse", "SessionEnd"]

    enum Problem: Error, CustomStringConvertible {
        case unreadable(String)
        case writeFailed(String)

        var description: String {
            switch self {
            case .unreadable(let path): return "Couldn't read \(path)/settings.json as JSON, so it was left alone."
            case .writeFailed(let path): return "Couldn't write \(path)/settings.json."
            }
        }
    }

    /// ~/.claude, plus any ~/.claude-something folder that looks like a
    /// CLAUDE_CONFIG_DIR (it has settings, a login or projects in it).
    static func configDirs() -> [URL] {
        let fm = FileManager.default
        let home = ClaudeHookFiles.home
        var dirs = [home.appendingPathComponent(".claude")]
        if let names = try? fm.contentsOfDirectory(atPath: home.path) {
            for name in names.sorted() where name.hasPrefix(".claude-") || name.hasPrefix(".claude_") {
                let dir = home.appendingPathComponent(name)
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: dir.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
                let looksLikeConfig = ["settings.json", ".credentials.json", "projects"].contains {
                    fm.fileExists(atPath: dir.appendingPathComponent($0).path)
                }
                if looksLikeConfig { dirs.append(dir) }
            }
        }
        return dirs
    }

    static func displayName(_ dir: URL) -> String { "~/" + dir.lastPathComponent }

    static func installedDirs() -> [String] {
        configDirs().filter { dir in
            guard let settings = readSettings(dir), let hooks = settings["hooks"] as? [String: Any] else { return false }
            return events.allSatisfy { containsOurs(hooks[$0]) }
        }.map(displayName)
    }

    /// Adds Notchling's hook to every config folder. Leaves your other hooks
    /// alone and keeps a one-time backup of the original settings file.
    @discardableResult
    static func install() throws -> [String] {
        try writeScript()
        var updated: [String] = []
        for dir in configDirs() {
            guard var settings = readSettings(dir) else { throw Problem.unreadable(displayName(dir)) }
            var hooks = (settings["hooks"] as? [String: Any]) ?? [:]
            for event in events where !containsOurs(hooks[event]) {
                var groups = (hooks[event] as? [[String: Any]]) ?? []
                var group: [String: Any] = ["hooks": [["type": "command", "command": ClaudeHookFiles.command]]]
                if event == "Notification" || event == "PostToolUse" { group["matcher"] = "" }
                groups.append(group)
                hooks[event] = groups
            }
            settings["hooks"] = hooks
            try write(settings, to: dir)
            updated.append(displayName(dir))
        }
        return updated
    }

    /// Removes only Notchling's entries.
    static func uninstall() throws {
        for dir in configDirs() {
            guard var settings = readSettings(dir), var hooks = settings["hooks"] as? [String: Any] else { continue }
            var changed = false
            for event in events {
                guard let groups = hooks[event] as? [[String: Any]] else { continue }
                let kept = groups.filter { !isOurs($0) }
                if kept.count != groups.count {
                    changed = true
                    hooks[event] = kept.isEmpty ? nil : kept
                }
            }
            guard changed else { continue }
            settings["hooks"] = hooks.isEmpty ? nil : hooks
            try write(settings, to: dir)
        }
    }

    // MARK: Helpers

    static func containsOurs(_ value: Any?) -> Bool {
        ((value as? [[String: Any]]) ?? []).contains(where: isOurs)
    }

    static func isOurs(_ group: [String: Any]) -> Bool {
        ((group["hooks"] as? [[String: Any]]) ?? []).contains {
            ($0["command"] as? String)?.contains(ClaudeHookFiles.marker) == true
        }
    }

    /// Missing file → empty settings. Unparseable file → nil, so we never overwrite it.
    static func readSettings(_ dir: URL) -> [String: Any]? {
        let file = dir.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: file) else { return [:] }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func write(_ settings: [String: Any], to dir: URL) throws {
        let fm = FileManager.default
        let file = dir.appendingPathComponent("settings.json")
        let backup = dir.appendingPathComponent("settings.json.notchling-backup")
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if fm.fileExists(atPath: file.path) && !fm.fileExists(atPath: backup.path) {
                try fm.copyItem(at: file, to: backup)
            }
            let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .withoutEscapingSlashes])
            try data.write(to: file, options: .atomic)
        } catch {
            throw Problem.writeFailed(displayName(dir))
        }
    }

    static func writeScript() throws {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: ClaudeHookFiles.events, withIntermediateDirectories: true)
            try ClaudeHookFiles.scriptBody.write(to: ClaudeHookFiles.script, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ClaudeHookFiles.script.path)
        } catch {
            throw Problem.writeFailed("~/.notchling")
        }
    }
}

// MARK: - Watching sessions

/// Turns hook events into notch alerts: "my-project wants to use Bash",
/// "my-project finished — your turn". Clears them once you're back at it.
@MainActor
final class ClaudeSessionMonitor: ObservableObject {
    struct Session: Identifiable, Equatable {
        enum State: Equatable {
            case working
            case needsYou(String)
            case finished
        }

        var id: String
        var project: String
        var app: String?
        var state: State
        var updated: Date
    }

    @Published private(set) var sessions: [String: Session] = [:]
    @Published private(set) var installedIn: [String] = []
    @Published private(set) var problem: String?

    private let alerts: AlertCenter

    init(alerts: AlertCenter) {
        self.alerts = alerts
        installedIn = ClaudeHookInstaller.installedDirs()
        // Anything queued while Notchling wasn't running is stale.
        _ = ClaudeHookFiles.drain(now: .distantFuture)
    }

    var isConnected: Bool { !installedIn.isEmpty }

    var waitingCount: Int {
        sessions.values.filter {
            if case .needsYou = $0.state { return true }
            return false
        }.count
    }

    func connect() {
        do {
            try ClaudeHookInstaller.install()
            problem = nil
        } catch {
            problem = "\(error)"
        }
        installedIn = ClaudeHookInstaller.installedDirs()
    }

    func disconnect() {
        do {
            try ClaudeHookInstaller.uninstall()
            problem = nil
        } catch {
            problem = "\(error)"
        }
        installedIn = ClaudeHookInstaller.installedDirs()
        for id in sessions.keys { alerts.resolve("claude:\(id)") }
        sessions = [:]
    }

    /// Called a couple of times a second by the controller.
    func poll() {
        for event in ClaudeHookFiles.drain() {
            apply(event)
        }
        // Forget sessions nobody has touched for two hours.
        let cutoff = Date().addingTimeInterval(-2 * 3600)
        let stale = sessions.values.filter { $0.updated < cutoff }.map(\.id)
        for id in stale {
            sessions[id] = nil
            alerts.resolve("claude:\(id)")
        }
    }

    func apply(_ event: ClaudeHookEvent) {
        let id = event.sessionID
        let alertID = "claude:\(id)"
        let project = event.cwd.map { URL(fileURLWithPath: $0).lastPathComponent }
            ?? sessions[id]?.project
            ?? "Claude Code"

        var session = sessions[id] ?? Session(id: id, project: project, app: nil, state: .working, updated: event.received)
        session.project = project
        if let app = event.app { session.app = ClaudeSessionMonitor.bundleID(for: app) }
        session.updated = event.received

        switch event.name {
        case "Notification":
            switch event.notificationType {
            case "auth_success":
                return
            case "idle_prompt":
                // Already finished a while ago; a gentle reminder, not a sticky alert.
                session.state = .finished
                alerts.post(NotchAlert(id: alertID, kind: .claudeDone, title: project,
                                       subtitle: "is still waiting for your reply",
                                       symbol: "ellipsis.bubble.fill", appBundleID: session.app))
            default:
                let text = ClaudeSessionMonitor.shorten(event.message) ?? "needs you"
                session.state = .needsYou(text)
                alerts.post(NotchAlert(id: alertID, kind: .claudeNeedsYou, title: project, subtitle: text,
                                       symbol: "hand.raised.fill", appBundleID: session.app))
            }
        case "Stop":
            session.state = .finished
            alerts.post(NotchAlert(id: alertID, kind: .claudeDone, title: project,
                                   subtitle: "finished — your turn",
                                   symbol: "checkmark.circle.fill", appBundleID: session.app))
        case "UserPromptSubmit", "PostToolUse":
            session.state = .working
            alerts.resolve(alertID)
        case "SessionEnd":
            sessions[id] = nil
            alerts.resolve(alertID)
            return
        default:
            break
        }
        sessions[id] = session
    }

    /// "Claude needs your permission to use Bash" → "wants to use Bash".
    static func shorten(_ message: String?) -> String? {
        guard var text = message?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let permission = "Claude needs your permission to use "
        if text.hasPrefix(permission) {
            text = "wants to use " + text.dropFirst(permission.count)
        } else if text.hasPrefix("Claude ") {
            text = String(text.dropFirst("Claude ".count))
        }
        if text.hasSuffix(".") { text.removeLast() }
        return text.count > 64 ? String(text.prefix(63)) + "…" : text
    }

    /// The hook records the app the terminal runs in; fall back to TERM_PROGRAM names.
    static func bundleID(for app: String) -> String {
        switch app {
        case "Apple_Terminal": return "com.apple.Terminal"
        case "iTerm.app": return "com.googlecode.iterm2"
        case "vscode": return "com.microsoft.VSCode"
        case "WarpTerminal": return "dev.warp.Warp-Stable"
        case "ghostty": return "com.mitchellh.ghostty"
        default: return app
        }
    }
}
