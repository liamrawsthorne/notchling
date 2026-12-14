import AppKit
import SwiftUI

// MARK: - Expanded panel

@MainActor
struct ExpandedPanel: View {
    @ObservedObject var brain: PetBrain
    @ObservedObject var spotify: SpotifyMonitor
    @ObservedObject var usage: UsageMonitor
    let openAccounts: @MainActor () -> Void

    var body: some View {
        let top = brain.geometry.notchHeight
        let face = brain.faceCenter
        let width = brain.bodySize.width
        let inset = PanelLayout.sideInset

        ZStack(alignment: .topLeading) {
            // Pet
            PetFace(
                look: brain.look,
                gaze: brain.gaze,
                eye: PetBrain.bigEye,
                spacing: PetBrain.bigEyeSpacing,
                mouth: brain.mouth,
                squash: brain.squash,
                color: brain.eyeColor,
                dancing: brain.dancing
            )
            .frame(width: 104, height: 76)
            .contentShape(Rectangle())
            .onTapGesture { brain.pet() }
            .position(face)

            Text(brain.activity == .asleep ? "shh… napping" : "click to pet")
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.32))
                .position(x: face.x, y: face.y + 44)

            PetStats(brain: brain)
                .padding(.leading, PanelLayout.statsX)
                .padding(.top, top + 12)

            // Now playing
            MusicCard(spotify: spotify)
                .frame(width: width - PanelLayout.musicX - inset, height: 92, alignment: .topLeading)
                .padding(.leading, PanelLayout.musicX)
                .padding(.top, top + 14)

            // Claude usage
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: width - inset * 2, height: 1)
                .padding(.leading, inset)
                .padding(.top, top + PanelLayout.topSection - 4)

            UsageSection(usage: usage, openAccounts: openAccounts)
                .frame(width: width - inset * 2, alignment: .topLeading)
                .padding(.leading, inset)
                .padding(.top, top + PanelLayout.topSection + 2)
        }
    }
}

// MARK: - Pet column

@MainActor
struct PetStats: View {
    @ObservedObject var brain: PetBrain

    var body: some View {
        let napping = brain.activity == .asleep

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(brain.name)
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                Text(brain.moodText)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(brain.eyeColor.opacity(0.9))
                    .lineLimit(1)
            }

            BellyBar(value: brain.belly, color: brain.eyeColor)

            HStack(spacing: 12) {
                Stat(value: brain.keysToday, label: "keys eaten")
                Stat(value: brain.petsToday, label: brain.petsToday == 1 ? "pet" : "pets")
            }

            HStack(spacing: 8) {
                PillButton(
                    title: napping ? "Wake up" : "Nap",
                    symbol: napping ? "sun.max.fill" : "moon.zzz.fill"
                ) {
                    brain.toggleNap()
                }
                PillButton(title: "Quit", symbol: "power") {
                    NSApp.terminate(nil)
                }
            }
        }
        .frame(width: PanelLayout.musicX - PanelLayout.statsX - 14, alignment: .leading)
    }
}

struct BellyBar: View {
    let value: Double
    let color: Color

    var body: some View {
        HStack(spacing: 7) {
            Text("belly")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.5))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(color)
                    .frame(width: max(6, 120 * CGFloat(value)))
            }
            .frame(width: 120, height: 6)
            .animation(.easeOut(duration: 0.3), value: value)
        }
    }
}

struct Stat: View {
    let value: Int
    let label: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(value.formatted())
                .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white)
            Text(label)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.5))
        }
    }
}

struct PillButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 9, weight: .bold))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(Color.white.opacity(0.88))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.12), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct IconButton: View {
    let symbol: String
    var size: CGFloat = 12
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Now playing

@MainActor
struct MusicCard: View {
    @ObservedObject var spotify: SpotifyMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let track = spotify.nowPlaying {
                HStack(alignment: .top, spacing: 12) {
                    AlbumThumb(image: spotify.artwork, size: 72)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title.isEmpty ? "Unknown track" : track.title)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white)
                            .lineLimit(1)
                        Text(track.artist)
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.6))
                            .lineLimit(1)

                        ProgressLine(track: track)
                            .padding(.top, 6)

                        HStack(spacing: 14) {
                            IconButton(symbol: "backward.fill") { spotify.previous() }
                            IconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 15) {
                                spotify.playPause()
                            }
                            IconButton(symbol: "forward.fill") { spotify.next() }
                        }
                        .padding(.top, 2)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "music.note")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.5))
                    Text(spotify.isRunning ? "Nothing playing in Spotify" : "Spotify isn't open")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.65))
                }
                if !spotify.isRunning {
                    PillButton(title: "Open Spotify", symbol: "play.circle.fill") { spotify.launch() }
                }
            }

            if spotify.needsAutomationPermission {
                Text("To use the buttons, allow Spotify under System Settings → Privacy & Security → Automation.")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .foregroundStyle(UsageStyle.color(for: 70))
                    .lineLimit(2)
            }
        }
    }
}

struct ProgressLine: View {
    let track: NowPlaying

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let position = track.currentPosition(at: context.date)
            let fraction = track.duration > 0 ? min(1, max(0, position / track.duration)) : 0

            HStack(spacing: 6) {
                Text(ProgressLine.clock(position))
                    .frame(width: 30, alignment: .trailing)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.15))
                    Capsule().fill(Color.white.opacity(0.85))
                        .frame(width: 110 * CGFloat(fraction))
                }
                .frame(width: 110, height: 3)
                Text(ProgressLine.clock(track.duration))
                    .frame(width: 30, alignment: .leading)
            }
            .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(Color.white.opacity(0.5))
        }
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let whole = Int(seconds)
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

// MARK: - Claude usage

@MainActor
struct UsageSection: View {
    @ObservedObject var usage: UsageMonitor
    let openAccounts: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("CLAUDE USAGE")
                    .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .tracking(0.8)

                if usage.isRefreshing {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 12, height: 12)
                } else if let last = usage.lastRefresh {
                    Text("updated \(UsageSection.ago(last))")
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.3))
                }

                Spacer(minLength: 0)

                IconButton(symbol: "arrow.clockwise", size: 10) {
                    Task { await usage.refresh() }
                }
                PillButton(title: "Accounts…", symbol: "person.2.fill") {
                    openAccounts()
                }
            }
            .frame(height: PanelLayout.header)

            if usage.entries.isEmpty {
                Text(usage.isRefreshing
                     ? "Looking for Claude accounts…"
                     : "No accounts yet. Sign in to Claude Code, or add one under Accounts…")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(height: PanelLayout.row, alignment: .leading)
            } else {
                ForEach(usage.entries.prefix(PanelLayout.maxRows)) { entry in
                    UsageRow(entry: entry)
                }
            }
        }
    }

    static func ago(_ date: Date) -> String {
        let seconds = Int(Date().timeIntervalSince(date))
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        return "\(seconds / 3600)h ago"
    }
}

struct UsageRow: View {
    let entry: UsageEntry

    private var icon: String {
        switch entry.source {
        case .claudeCode: return "terminal.fill"
        case .web: return "globe"
        case .admin: return "dollarsign.circle.fill"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.45))
                .frame(width: 14)

            HStack(spacing: 5) {
                Text(entry.label)
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let plan = entry.plan {
                    Text(plan)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.white.opacity(0.1), in: Capsule())
                        .fixedSize()
                }
            }
            .frame(width: 176, alignment: .leading)

            if let status = entry.status {
                Text(status)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(UsageStyle.color(for: 70))
                    .lineLimit(1)
            } else if entry.source == .admin {
                SpendText(month: entry.monthSpend ?? 0, today: entry.todaySpend ?? 0)
            } else {
                MiniBar(title: "5h", window: entry.session)
                MiniBar(title: "week", window: entry.weekly)
            }

            Spacer(minLength: 0)
        }
        .frame(height: PanelLayout.row)
    }
}

struct MiniBar: View {
    let title: String
    let window: UsageWindow?

    var body: some View {
        let percent = window?.percent ?? 0

        HStack(spacing: 5) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.45))
                .frame(width: 26, alignment: .trailing)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(UsageStyle.color(for: percent))
                    .frame(width: max(4, 60 * CGFloat(min(percent, 100) / 100)))
            }
            .frame(width: 60, height: 5)
            Text(window.map { "\(Int($0.percent.rounded()))%" } ?? "–")
                .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 32, alignment: .leading)
            Text(UsageStyle.resetText(window?.resetsAt))
                .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.35))
                .frame(width: 44, alignment: .leading)
        }
    }
}

struct SpendText: View {
    let month: Double
    let today: Double

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(String(format: "$%.2f", month))
                .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white)
            Text("this month")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.45))
            Text("·  \(String(format: "$%.2f", today)) today")
                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}
