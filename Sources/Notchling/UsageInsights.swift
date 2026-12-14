import Foundation

enum LimitWindow: String, CaseIterable, Sendable {
    case session = "5h"
    case weekly = "week"

    var length: TimeInterval { self == .session ? 5 * 3600 : 7 * 86_400 }
    var name: String { self == .session ? "5-hour" : "weekly" }

    /// How far back recent pace is measured, and how much of it is needed to trust it.
    var lookback: TimeInterval { self == .session ? 45 * 60 : 24 * 3600 }
    var minimumSpan: TimeInterval { self == .session ? 10 * 60 : 2 * 3600 }
    /// How long history is kept.
    var keep: TimeInterval { self == .session ? 6 * 3600 : 26 * 3600 }

    func window(of entry: UsageEntry) -> UsageWindow? {
        self == .session ? entry.session : entry.weekly
    }

    static func key(_ entryID: String, _ window: LimitWindow) -> String { "\(entryID)|\(window.rawValue)" }
}

struct UsageSample: Codable, Equatable, Sendable {
    var t: Double   // seconds since 1970
    var p: Double   // percent
}

/// A few hours of percentages per account and window, kept between launches.
struct UsageHistory: Codable, Sendable {
    var series: [String: [UsageSample]] = [:]

    mutating func record(_ entries: [UsageEntry], at date: Date) {
        let now = date.timeIntervalSince1970
        for entry in entries {
            for window in LimitWindow.allCases {
                guard let value = window.window(of: entry) else { continue }
                let key = LimitWindow.key(entry.id, window)
                var samples = series[key] ?? []
                samples.append(UsageSample(t: now, p: value.percent))
                samples.removeAll { now - $0.t > window.keep }
                if samples.count > 600 { samples.removeFirst(samples.count - 600) }
                series[key] = samples
            }
        }
        // Drop series that have gone quiet (removed accounts).
        series = series.filter { _, samples in
            guard let last = samples.last else { return false }
            return now - last.t < 26 * 3600
        }
    }

    func samples(_ entryID: String, _ window: LimitWindow) -> [UsageSample] {
        series[LimitWindow.key(entryID, window)] ?? []
    }
}

enum UsageForecaster {
    /// When this window will hit 100% at the current pace, or nil if it won't
    /// before it resets (or there isn't enough to go on).
    static func limitTime(window: UsageWindow, kind: LimitWindow, samples: [UsageSample], now: Date) -> Date? {
        let percent = window.percent
        guard percent > 0, percent < 100 else { return nil }

        let windowStart = window.resetsAt.map { $0.addingTimeInterval(-kind.length) }
        let from = max(now.timeIntervalSince1970 - kind.lookback, windowStart?.timeIntervalSince1970 ?? 0)
        let recent = samples.filter { $0.t >= from }

        let rate: Double   // percent per second
        if let first = recent.first, let last = recent.last, last.t - first.t >= kind.minimumSpan {
            // Enough recent history: use the recent pace (0 if you've stopped).
            rate = max(0, (last.p - first.p) / (last.t - first.t))
        } else if let windowStart {
            // Otherwise, the average pace since this window started.
            let elapsed = now.timeIntervalSince(windowStart)
            guard elapsed >= kind.minimumSpan else { return nil }
            rate = percent / elapsed
        } else {
            return nil
        }

        guard rate > 0 else { return nil }
        let eta = now.addingTimeInterval((100 - percent) / rate)
        if let reset = window.resetsAt, eta >= reset { return nil }
        return eta
    }
}

enum UsageAlertRules {
    static let warnAt: Double = 80
    static let urgentAt: Double = 95
    static let paceWarning: TimeInterval = 60 * 60     // warn if the limit is under an hour away

    /// Compares the new numbers with the old ones and returns any alerts worth
    /// showing. `alerted` remembers what's already been said for each window.
    static func check(
        previous: [UsageEntry],
        current: [UsageEntry],
        forecasts: [String: Date],
        alerted: inout Set<String>,
        now: Date
    ) -> [NotchAlert] {
        var alerts: [NotchAlert] = []
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for entry in current where entry.status == nil {
            for kind in LimitWindow.allCases {
                guard let window = kind.window(of: entry) else { continue }
                let percent = window.percent
                // Identify this particular window (it changes when the limit resets).
                let stamp = Int((window.resetsAt?.timeIntervalSince1970 ?? 0) / 600)
                let windowKey = "\(LimitWindow.key(entry.id, kind))|\(stamp)"
                let alertID = "usage:\(LimitWindow.key(entry.id, kind))"
                let resets = window.resetsAt.map { "resets \(clock($0, now: now))" } ?? ""

                if percent >= urgentAt, alerted.insert(windowKey + "|95").inserted {
                    alerted.insert(windowKey + "|80")
                    alerts.append(NotchAlert(id: alertID, kind: .usageWarning,
                                             title: "\(entry.label): \(kind.name) limit at \(Int(percent.rounded()))%",
                                             subtitle: resets, symbol: "exclamationmark.triangle.fill"))
                } else if percent >= warnAt, alerted.insert(windowKey + "|80").inserted {
                    alerts.append(NotchAlert(id: alertID, kind: .usageWarning,
                                             title: "\(entry.label): \(kind.name) limit at \(Int(percent.rounded()))%",
                                             subtitle: resets, symbol: "gauge.with.dots.needle.67percent"))
                } else if let eta = forecasts[LimitWindow.key(entry.id, kind)],
                          eta.timeIntervalSince(now) < paceWarning, percent >= 40,
                          alerted.insert(windowKey + "|pace").inserted {
                    alerts.append(NotchAlert(id: alertID, kind: .usageWarning,
                                             title: "\(entry.label) hits its \(kind.name) limit ~\(clock(eta, now: now))",
                                             subtitle: "at your current pace" + (resets.isEmpty ? "" : " · \(resets)"),
                                             symbol: "speedometer"))
                }

                // A limit that was well used just dropped: it reset.
                if let old = before[entry.id].flatMap({ kind.window(of: $0) }),
                   old.percent >= 50, percent <= old.percent - 40 {
                    alerts.append(NotchAlert(id: "usage-reset:\(LimitWindow.key(entry.id, kind))", kind: .usageReset,
                                             title: "\(entry.label): \(kind.name) limit refilled",
                                             subtitle: "back to \(Int(percent.rounded()))%", symbol: "arrow.counterclockwise.circle.fill"))
                }
            }
        }

        // Keep the memory small.
        if alerted.count > 300 {
            alerted = Set(alerted.sorted().suffix(200))
        }
        return alerts
    }

    /// "15:40" today, "Tue 09:00" otherwise.
    static func clock(_ date: Date, now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale.current
        formatter.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return formatter.string(from: date)
    }
}
