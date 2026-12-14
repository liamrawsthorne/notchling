import Foundation
import Security
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Models

enum UsageSource: String, Codable, Sendable {
    case claudeCode, web, admin
}

struct UsageWindow: Equatable, Sendable {
    var percent: Double          // 0–100
    var resetsAt: Date?
}

/// One row in the panel: a plan (session + weekly limits) or an API org (spend).
struct UsageEntry: Identifiable, Equatable, Sendable {
    var id: String
    var source: UsageSource
    var label: String
    var plan: String? = nil
    var session: UsageWindow? = nil
    var weekly: UsageWindow? = nil
    var monthSpend: Double? = nil     // dollars
    var todaySpend: Double? = nil
    var status: String? = nil         // shown instead of numbers when something's wrong

    /// The window closest to its limit.
    var tightest: Double? {
        [session?.percent, weekly?.percent].compactMap { $0 }.max()
    }
}

/// An account you added by hand. The secret itself lives in the Keychain.
struct StoredAccount: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var kind: UsageSource          // .web (claude.ai cookie) or .admin (Admin API key)
    var label: String
}

// MARK: - Monitor

/// Keeps every account's numbers fresh: Claude Code logins found on this Mac,
/// claude.ai accounts added with a session cookie, and API orgs added with an
/// Admin API key.
@MainActor
final class UsageMonitor: ObservableObject {
    @Published private(set) var entries: [UsageEntry] = []
    @Published private(set) var accounts: [StoredAccount] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var lastRefresh: Date?
    /// When each window will run out at the current pace (key: entry id | window).
    @Published private(set) var forecasts: [String: Date] = [:]

    /// Where limit warnings go. Set by the controller.
    weak var alerts: AlertCenter?

    private let defaults = UserDefaults(suiteName: "dev.notchling.pet") ?? .standard
    private var secretCache: [String: String] = [:]
    private var loop: Task<Void, Never>?
    private var history = UsageHistory()
    private var alerted = Set<String>()

    static let refreshEvery: Double = 180

    init() {
        if let data = defaults.data(forKey: "accounts"),
           let saved = try? JSONDecoder().decode([StoredAccount].self, from: data) {
            accounts = saved
        }
        if let data = defaults.data(forKey: "usageHistory"),
           let saved = try? JSONDecoder().decode(UsageHistory.self, from: data) {
            history = saved
        }
        alerted = Set(defaults.stringArray(forKey: "usageAlerted") ?? [])
    }

    /// Recent 5-hour percentages for the little graph in the panel.
    func sparkline(for entryID: String) -> [Double] {
        history.samples(entryID, .session).map(\.p)
    }

    /// Highest percentage across every plan window, for the little ring in the notch.
    var glance: Double? {
        entries.compactMap { $0.tightest }.max()
    }

    func start() {
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                try? await Task.sleep(nanoseconds: UInt64(UsageMonitor.refreshEvery * 1_000_000_000))
            }
        }
    }

    func refreshIfStale(olderThan seconds: Double) {
        if let lastRefresh, Date().timeIntervalSince(lastRefresh) < seconds { return }
        Task { await refresh() }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        var results: [UsageEntry] = []

        let logins = await Task.detached { ClaudeCodeLogins.discover() }.value
        results += await ClaudeAPI.claudeCodeEntries(logins)

        for account in accounts {
            guard let secret = secret(for: account.id) else {
                results.append(UsageEntry(id: account.id, source: account.kind, label: account.label,
                                          status: "key missing from Keychain — remove and re-add"))
                continue
            }
            switch account.kind {
            case .web:
                results += await ClaudeAPI.webEntries(account: account, cookie: secret)
            case .admin:
                results.append(await ClaudeAPI.adminEntry(account: account, key: secret))
            case .claudeCode:
                break
            }
        }

        let now = Date()
        let previous = entries
        entries = results
        lastRefresh = now

        // History → pace forecasts → alerts.
        history.record(results, at: now)
        var nextForecasts: [String: Date] = [:]
        for entry in results where entry.status == nil {
            for kind in LimitWindow.allCases {
                guard let window = kind.window(of: entry),
                      let eta = UsageForecaster.limitTime(window: window, kind: kind,
                                                          samples: history.samples(entry.id, kind), now: now)
                else { continue }
                nextForecasts[LimitWindow.key(entry.id, kind)] = eta
            }
        }
        forecasts = nextForecasts

        // Skip alerts on the very first refresh so launching doesn't shout about old news.
        if !previous.isEmpty {
            for alert in UsageAlertRules.check(previous: previous, current: results,
                                               forecasts: nextForecasts, alerted: &alerted, now: now) {
                alerts?.post(alert)
            }
        } else {
            _ = UsageAlertRules.check(previous: [], current: results, forecasts: nextForecasts,
                                      alerted: &alerted, now: now)
        }

        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: "usageHistory")
        }
        defaults.set(Array(alerted), forKey: "usageAlerted")
    }

    // MARK: Managing accounts

    @discardableResult
    func addAccount(kind: UsageSource, label: String, secret: String) -> Bool {
        let cleaned = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let id = "\(kind.rawValue)-\(UUID().uuidString)"
        guard SecretStore.save(cleaned, account: id) else { return false }
        secretCache[id] = cleaned

        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = kind == .admin ? "API org" : "claude.ai"
        accounts.append(StoredAccount(id: id, kind: kind, label: name.isEmpty ? fallback : name))
        persist()
        Task { await refresh() }
        return true
    }

    func removeAccount(_ id: String) {
        SecretStore.delete(account: id)
        secretCache[id] = nil
        accounts.removeAll { $0.id == id }
        entries.removeAll { $0.id == id || $0.id.hasPrefix(id + ":") }
        persist()
    }

    func entries(for account: StoredAccount) -> [UsageEntry] {
        entries.filter { $0.id == account.id || $0.id.hasPrefix(account.id + ":") }
    }

    private func secret(for id: String) -> String? {
        if let cached = secretCache[id] { return cached }
        let value = SecretStore.read(account: id)
        secretCache[id] = value
        return value
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: "accounts")
        }
    }
}

// MARK: - Keychain storage for the secrets you add

/// Secrets live in your login keychain under "dev.notchling.secrets".
///
/// They're written and read through Apple's /usr/bin/security tool rather than
/// directly. Notchling's builds aren't signed with a stable identity, so to
/// macOS every update looks like a different app, and items locked to "this
/// app only" would ask for your password after each update. Instead, items are
/// created readable by your own apps (-A), which is the same protection a
/// private file in your home folder has, but stored encrypted in the keychain.
enum SecretStore {
    private static let service = "dev.notchling.secrets"

    static func save(_ secret: String, account: String) -> Bool {
        delete(account: account)
        let result = Shell.run("/usr/bin/security", [
            "add-generic-password", "-a", account, "-s", service, "-l", "Notchling", "-A", "-w", secret,
        ])
        return result.status == 0
    }

    static func read(account: String) -> String? {
        let result = Shell.run("/usr/bin/security", ["find-generic-password", "-a", account, "-s", service, "-w"])
        guard result.status == 0 else { return nil }
        let value = result.out.trimmingCharacters(in: .newlines)
        return value.isEmpty ? nil : value
    }

    static func delete(account: String) {
        _ = Shell.run("/usr/bin/security", ["delete-generic-password", "-a", account, "-s", service])
    }
}

// MARK: - Claude Code logins on this Mac

struct ClaudeCodeLogin: Sendable {
    var origin: String
    var fromFile: Bool
    var accessToken: String
    var expiresAt: Date?
    var subscriptionType: String?
    var rateLimitTier: String?
}

/// Finds the OAuth logins Claude Code has saved. Read-only: it never refreshes
/// or rewrites them (that could sign Claude Code out).
enum ClaudeCodeLogins {
    static let servicePrefix = "Claude Code-credentials"

    static func discover() -> [ClaudeCodeLogin] {
        var blobs: [(origin: String, fromFile: Bool, text: String)] = []

        // 1. Keychain items: "Claude Code-credentials" plus the
        //    "Claude Code-credentials-<hash>" ones from CLAUDE_CONFIG_DIR logins.
        //    Read via /usr/bin/security, which Claude Code's items already trust.
        for service in keychainServices() {
            let result = Shell.run("/usr/bin/security", ["find-generic-password", "-s", service, "-w"])
            guard result.status == 0 else { continue }
            let suffix = service.dropFirst(servicePrefix.count).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            blobs.append((suffix.isEmpty ? "Claude Code" : "Claude Code (\(suffix))", false, result.out))
        }

        // 2. Credential files in ~/.claude, ~/.claude-work, … (older versions and config dirs).
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        if let names = try? fm.contentsOfDirectory(atPath: home.path) {
            for name in names.sorted() where name.hasPrefix(".claude") {
                let file = home.appendingPathComponent(name).appendingPathComponent(".credentials.json")
                if let text = try? String(contentsOf: file, encoding: .utf8) {
                    blobs.append(("~/\(name)", true, text))
                }
            }
        }

        var seenTokens = Set<String>()
        var logins: [ClaudeCodeLogin] = []
        for blob in blobs {
            guard let login = parse(blob.text, origin: blob.origin, fromFile: blob.fromFile),
                  seenTokens.insert(login.accessToken).inserted else { continue }
            // Skip long-abandoned credential files.
            if login.fromFile, let expires = login.expiresAt, expires < Date().addingTimeInterval(-30 * 86_400) {
                continue
            }
            logins.append(login)
        }
        return logins
    }

    /// Lists matching item names only (attributes, not secrets), so no prompt.
    static func keychainServices() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else {
            return [servicePrefix]
        }
        let services = items
            .compactMap { $0[kSecAttrService as String] as? String }
            .filter { $0.hasPrefix(servicePrefix) }
        return Array(Set(services)).sorted()
    }

    static func parse(_ text: String, origin: String, fromFile: Bool) -> ClaudeCodeLogin? {
        guard let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }

        var expiresAt: Date?
        if let ms = (oauth["expiresAt"] as? NSNumber)?.doubleValue, ms > 0 {
            expiresAt = Date(timeIntervalSince1970: ms / 1000)
        }
        return ClaudeCodeLogin(
            origin: origin,
            fromFile: fromFile,
            accessToken: token,
            expiresAt: expiresAt,
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String
        )
    }
}

// MARK: - Network calls

struct APIFailure: Error, Sendable {
    var status: Int          // 0 = no HTTP response
    var cloudflare: Bool = false
}

enum ClaudeAPI {
    static let oauthBeta = "oauth-2025-04-20"
    static let browserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    // Claude Code logins → api.anthropic.com/api/oauth/{profile,usage}
    static func claudeCodeEntries(_ logins: [ClaudeCodeLogin]) async -> [UsageEntry] {
        var entries: [UsageEntry] = []
        var seenAccounts = Set<String>()

        // Freshest logins first, so duplicates of the same account resolve to the live one.
        let ordered = logins.sorted { ($0.expiresAt ?? .distantFuture) > ($1.expiresAt ?? .distantFuture) }

        for login in ordered {
            let plan = planName(login.subscriptionType, login.rateLimitTier)
            if let expires = login.expiresAt, expires < Date() {
                entries.append(UsageEntry(id: "cc:\(login.origin)", source: .claudeCode, label: login.origin,
                                          plan: plan, status: "login expired — open Claude Code to refresh it"))
                continue
            }

            let headers = [
                "Authorization": "Bearer \(login.accessToken)",
                "anthropic-beta": oauthBeta,
                "Accept": "application/json",
            ]

            var label = login.origin
            var accountKey = login.origin
            if case .success(let profile) = await getJSON("https://api.anthropic.com/api/oauth/profile", headers: headers) {
                let parsed = parseProfile(profile)
                if let email = parsed.email { label = email }
                if let key = parsed.accountID ?? parsed.email { accountKey = key }
            }
            guard seenAccounts.insert(accountKey).inserted else { continue }

            var entry = UsageEntry(id: "cc:\(accountKey)", source: .claudeCode, label: label, plan: plan)
            switch await getJSON("https://api.anthropic.com/api/oauth/usage", headers: headers) {
            case .success(let json):
                fillPlanUsage(&entry, from: json)
            case .failure(let failure):
                entry.status = failure.status == 401 || failure.status == 403
                    ? "login rejected — open Claude Code to sign in again"
                    : describe(failure)
            }
            entries.append(entry)
        }
        return entries
    }

    // claude.ai session cookie → claude.ai/api/organizations/{id}/usage
    static func webEntries(account: StoredAccount, cookie: String) async -> [UsageEntry] {
        let headers = [
            "Cookie": cookie.contains("=") ? cookie : "sessionKey=\(cookie)",
            "Accept": "application/json",
            "Accept-Language": "en-US,en;q=0.9",
            "Referer": "https://claude.ai/",
            "User-Agent": browserAgent,
        ]

        let orgs: [[String: Any]]
        switch await getJSON("https://claude.ai/api/organizations", headers: headers) {
        case .failure(let failure):
            let status = failure.status == 401 || (failure.status == 403 && !failure.cloudflare)
                ? "session expired — paste a fresh sessionKey"
                : describe(failure)
            return [UsageEntry(id: account.id, source: .web, label: account.label, status: status)]
        case .success(let json):
            orgs = (json as? [[String: Any]]) ?? []
        }

        var found: [(entry: UsageEntry, org: String)] = []
        for org in orgs.prefix(5) {
            guard let uuid = org["uuid"] as? String else { continue }
            guard case .success(let json) = await getJSON("https://claude.ai/api/organizations/\(uuid)/usage", headers: headers) else {
                continue
            }
            var entry = UsageEntry(id: "\(account.id):\(uuid)", source: .web, label: account.label, plan: webPlan(org))
            fillPlanUsage(&entry, from: json)
            guard entry.session != nil || entry.weekly != nil else { continue }
            found.append((entry, org["name"] as? String ?? "org"))
        }

        if found.isEmpty {
            return [UsageEntry(id: account.id, source: .web, label: account.label,
                               status: "no plan limits found on this account")]
        }
        if found.count == 1 { return [found[0].entry] }
        return found.map { item in
            var entry = item.entry
            entry.label = "\(account.label) · \(item.org)"
            return entry
        }
    }

    // Admin API key → /v1/organizations/cost_report (month to date)
    static func adminEntry(account: StoredAccount, key: String) async -> UsageEntry {
        var entry = UsageEntry(id: account.id, source: .admin, label: account.label)
        let headers = ["x-api-key": key, "anthropic-version": "2023-06-01", "Accept": "application/json"]

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let now = Date()
        let monthStart = calendar.date(from: calendar.dateComponents([.year, .month], from: now)) ?? now
        let todayStart = calendar.startOfDay(for: now)

        var monthCents = 0.0
        var todayCents = 0.0
        var page: String?
        var pagesRead = 0

        repeat {
            var components = URLComponents(string: "https://api.anthropic.com/v1/organizations/cost_report")
            var items = [
                URLQueryItem(name: "starting_at", value: ISO8601DateFormatter().string(from: monthStart)),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "limit", value: "31"),
            ]
            if let page { items.append(URLQueryItem(name: "page", value: page)) }
            components?.queryItems = items
            page = nil

            guard let url = components?.url?.absoluteString else { break }
            switch await getJSON(url, headers: headers) {
            case .failure(let failure):
                entry.status = failure.status == 401 || failure.status == 403
                    ? "Admin key rejected"
                    : describe(failure)
                return entry
            case .success(let json):
                guard let dict = json as? [String: Any] else { break }
                for bucket in (dict["data"] as? [[String: Any]]) ?? [] {
                    let results = (bucket["results"] as? [[String: Any]]) ?? []
                    // Amounts are decimal strings in cents ("123.45" = $1.23).
                    let cents = results.reduce(0.0) { $0 + amount($1["amount"]) }
                    monthCents += cents
                    if let start = parseDate(bucket["starting_at"] as? String), start >= todayStart {
                        todayCents += cents
                    }
                }
                if (dict["has_more"] as? Bool) == true {
                    page = dict["next_page"] as? String
                }
            }
            pagesRead += 1
        } while page != nil && pagesRead < 4

        entry.monthSpend = monthCents / 100
        entry.todaySpend = todayCents / 100
        return entry
    }

    // MARK: Helpers

    static func getJSON(_ urlString: String, headers: [String: String]) async -> Result<Any, APIFailure> {
        guard let url = URL(string: urlString) else { return .failure(APIFailure(status: -1)) }
        var request = URLRequest(url: url, timeoutInterval: 20)
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            let contentType = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
            guard (200..<300).contains(status) else {
                let challenged = contentType.contains("text/html") || http?.value(forHTTPHeaderField: "cf-mitigated") != nil
                return .failure(APIFailure(status: status, cloudflare: challenged))
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) else {
                return .failure(APIFailure(status: status, cloudflare: contentType.contains("text/html")))
            }
            return .success(json)
        } catch {
            return .failure(APIFailure(status: 0))
        }
    }

    static func describe(_ failure: APIFailure) -> String {
        if failure.cloudflare { return "blocked by Cloudflare — will retry" }
        switch failure.status {
        case 0: return "offline — will retry"
        case 429: return "rate limited — will retry"
        case 500...599: return "Anthropic server error — will retry"
        default: return "error \(failure.status)"
        }
    }

    static func fillPlanUsage(_ entry: inout UsageEntry, from json: Any) {
        guard let dict = json as? [String: Any] else { return }
        entry.session = window(dict["five_hour"])
        entry.weekly = window(dict["seven_day"]) ?? window(dict["seven_day_oauth_apps"])
        if entry.session == nil && entry.weekly == nil {
            entry.status = "no plan limits on this account"
        }
    }

    static func window(_ value: Any?) -> UsageWindow? {
        guard let dict = value as? [String: Any],
              let percent = (dict["utilization"] as? NSNumber)?.doubleValue else { return nil }
        return UsageWindow(percent: percent, resetsAt: parseDate(dict["resets_at"] as? String))
    }

    static func parseProfile(_ json: Any) -> (email: String?, accountID: String?) {
        guard let dict = json as? [String: Any] else { return (nil, nil) }
        let account = dict["account"] as? [String: Any]
        let email = (account?["email"] as? String) ?? (account?["email_address"] as? String)
        let id = account?["uuid"] as? String
        return (email, id)
    }

    static func planName(_ type: String?, _ tier: String?) -> String? {
        guard let type, !type.isEmpty else { return nil }
        var name = type.prefix(1).uppercased() + type.dropFirst()
        if let tier {
            if tier.contains("20x") {
                name += " 20x"
            } else if tier.contains("5x") {
                name += " 5x"
            }
        }
        return name
    }

    static func webPlan(_ org: [String: Any]) -> String? {
        let capabilities = (org["capabilities"] as? [String]) ?? []
        if capabilities.contains("claude_max") { return "Max" }
        if capabilities.contains("claude_pro") { return "Pro" }
        return nil
    }

    static func amount(_ value: Any?) -> Double {
        if let text = value as? String { return Double(text) ?? 0 }
        if let number = value as? NSNumber { return number.doubleValue }
        return 0
    }

    /// Handles "2026-12-08T17:30:00Z" and "2026-12-08T17:30:00.123456+00:00".
    static func parseDate(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let trimmed = text.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: trimmed)
    }
}
