import Foundation

/// Something worth popping out of the notch for.
struct NotchAlert: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case claudeNeedsYou     // permission prompt, question, waiting for input
        case claudeDone         // a session finished its turn
        case usageWarning       // a limit is getting close (or will be soon)
        case usageReset         // a limit just refilled
        case update             // a new build of Notchling is ready
        case saved              // track saved to your playlist

        /// Higher shows first.
        var priority: Int {
            switch self {
            case .claudeNeedsYou: return 5
            case .usageWarning: return 4
            case .claudeDone: return 3
            case .usageReset: return 2
            case .update: return 1
            case .saved: return 0
            }
        }

        /// Seconds before it tidies itself away (nil = stays until resolved or dismissed).
        var lifetime: Double? {
            switch self {
            case .claudeNeedsYou: return nil
            case .usageWarning: return 25
            case .claudeDone: return 12
            case .usageReset: return 8
            case .update: return 20
            case .saved: return 3
            }
        }
    }

    var id: String
    var kind: Kind
    var title: String
    var subtitle: String
    var symbol: String
    /// App to bring forward when the alert is clicked (e.g. the terminal running Claude Code).
    var appBundleID: String?
    var createdAt: Date = Date()
}

/// The queue of alerts. Producers post and resolve by id; the notch shows the most important one.
@MainActor
final class AlertCenter: ObservableObject {
    @Published private(set) var alerts: [NotchAlert] = []

    /// The alert the notch should show right now.
    var current: NotchAlert? {
        alerts.max { a, b in
            a.kind.priority == b.kind.priority ? a.createdAt < b.createdAt : a.kind.priority < b.kind.priority
        }
    }

    func post(_ alert: NotchAlert) {
        if let index = alerts.firstIndex(where: { $0.id == alert.id }) {
            alerts[index] = alert
        } else {
            alerts.append(alert)
        }
    }

    func resolve(_ id: String) {
        alerts.removeAll { $0.id == id }
    }

    func resolve(where match: (NotchAlert) -> Bool) {
        alerts.removeAll(where: match)
    }

    /// Drops alerts that have outlived their kind's lifetime.
    func expire(now: Date = Date()) {
        let before = alerts.count
        let kept = alerts.filter { alert in
            guard let lifetime = alert.kind.lifetime else { return true }
            return now.timeIntervalSince(alert.createdAt) < lifetime
        }
        if kept.count != before { alerts = kept }
    }
}
