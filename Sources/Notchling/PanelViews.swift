import AppKit
import SwiftUI

// MARK: - Expanded panel

@MainActor
struct ExpandedPanel: View {
    @ObservedObject var brain: PetBrain
    @ObservedObject var spotify: SpotifyMonitor
    @ObservedObject var usage: UsageMonitor
    @ObservedObject var library: SpotifyLibrary
    @ObservedObject var claude: ClaudeSessionMonitor
    @ObservedObject var updater: Updater
    let openSettings: @MainActor () -> Void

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
            MusicCard(spotify: spotify, library: library, openSettings: openSettings)
                .frame(width: width - PanelLayout.musicX - inset, height: 104, alignment: .topLeading)
                .padding(.leading, PanelLayout.musicX)
                .padding(.top, top + 14)

            // Claude usage
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: width - inset * 2, height: 1)
                .padding(.leading, inset)
                .padding(.top, top + PanelLayout.topSection - 4)

            UsageSection(usage: usage, claude: claude, updater: updater, openSettings: openSettings)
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
    var tint: Color = Color.white.opacity(0.9)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(tint)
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
    @ObservedObject var library: SpotifyLibrary
    let openSettings: @MainActor () -> Void

    private static let accent = Color(red: 0.56, green: 0.98, blue: 0.86)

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

                        // Drag (or click) anywhere on the bar to jump.
                        Scrubber(track: track) { seconds in spotify.seek(to: seconds) }
                            .padding(.top, 6)

                        HStack(spacing: 8) {
                            IconButton(symbol: "shuffle", size: 11,
                                       tint: spotify.shuffling ? MusicCard.accent : Color.white.opacity(0.4)) {
                                spotify.toggleShuffle()
                            }
                            IconButton(symbol: "backward.fill") { spotify.previous() }
                            IconButton(symbol: track.isPlaying ? "pause.fill" : "play.fill", size: 15) {
                                spotify.playPause()
                            }
                            IconButton(symbol: "forward.fill") { spotify.next() }
                            IconButton(symbol: "repeat", size: 11,
                                       tint: spotify.repeating ? MusicCard.accent : Color.white.opacity(0.4)) {
                                spotify.toggleRepeat()
                            }
                            Spacer(minLength: 0)
                            SaveButton(track: track, library: library, openSettings: openSettings)
                        }
                        .padding(.top, 2)

                        if spotify.needsAutomationPermission {
                            notice("To control Spotify, allow it under System Settings → Privacy & Security → Automation.")
                        } else if let problem = library.lastError {
                            notice(problem)
                        } else {
                            VolumeRow(volume: spotify.volume) { level, final in
                                spotify.setVolume(level, final: final)
                            }
                            .padding(.top, 1)
                        }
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
                if spotify.needsAutomationPermission {
                    notice("To control Spotify, allow it under System Settings → Privacy & Security → Automation.")
                }
            }
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium, design: .rounded))
            .foregroundStyle(UsageStyle.color(for: 70))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Speaker – slider – speaker. Changes go to Spotify as you drag.
struct VolumeRow: View {
    let volume: Int
    let onChange: (Int, Bool) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.45))
            ThinSlider(
                value: Double(volume) / 100,
                onScrub: { fraction in onChange(Int((fraction * 100).rounded()), false) },
                onCommit: { fraction in onChange(Int((fraction * 100).rounded()), true) }
            )
            .frame(width: 120, height: 12)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color.white.opacity(0.45))
        }
    }
}

/// Elapsed time – draggable bar – time left.
struct Scrubber: View {
    let track: NowPlaying
    let onSeek: (Double) -> Void

    /// Where you're dragging to (0–1), so the time updates as you scrub.
    @State private var preview: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = track.duration
            let live = duration > 0 ? min(1, max(0, track.currentPosition(at: context.date) / duration)) : 0
            let shown = (preview ?? live) * duration

            HStack(spacing: 7) {
                Text(Scrubber.clock(shown))
                    .frame(width: 30, alignment: .trailing)
                ThinSlider(
                    value: live,
                    onScrub: { fraction in preview = fraction },
                    onCommit: { fraction in
                        preview = nil
                        if duration > 0 { onSeek(fraction * duration) }
                    }
                )
                .frame(height: 14)
                Text("-" + Scrubber.clock(max(0, duration - shown)))
                    .frame(width: 34, alignment: .leading)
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

/// A slim bar with a knob that grows while you drag it.
struct ThinSlider: View {
    let value: Double                       // 0–1
    var onScrub: ((Double) -> Void)? = nil  // while dragging
    let onCommit: (Double) -> Void          // when you let go

    @State private var dragValue: Double?

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let shown = CGFloat(min(1, max(0, dragValue ?? value)))
            let dragging = dragValue != nil
            let knob: CGFloat = dragging ? 12 : 8
            let track: CGFloat = dragging ? 5 : 3

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .frame(height: track)
                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: width * shown, height: track)
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: Color.black.opacity(0.4), radius: 1)
                    .offset(x: min(max(0, width * shown - knob / 2), width - knob))
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let fraction = Double(min(1, max(0, drag.location.x / width)))
                        dragValue = fraction
                        onScrub?(fraction)
                    }
                    .onEnded { drag in
                        let fraction = Double(min(1, max(0, drag.location.x / width)))
                        dragValue = nil
                        onCommit(fraction)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: dragging)
        }
    }
}

/// The heart: saves the playing track to your chosen playlist.
@MainActor
struct SaveButton: View {
    let track: NowPlaying
    @ObservedObject var library: SpotifyLibrary
    let openSettings: @MainActor () -> Void

    private static let pink = Color(red: 1.0, green: 0.42, blue: 0.62)

    var body: some View {
        let saved = library.isSaved(track.trackID)
        if library.savingURI == track.trackID {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 24, height: 22)
        } else {
            IconButton(
                symbol: saved ? "heart.fill" : "heart",
                size: 13,
                tint: saved ? SaveButton.pink : Color.white.opacity(library.isReady ? 0.9 : 0.4)
            ) {
                if library.isReady {
                    library.save(track)
                } else {
                    openSettings()     // not set up yet: take them to Settings
                }
            }
        }
    }
}

// MARK: - Claude usage

@MainActor
struct UsageSection: View {
    @ObservedObject var usage: UsageMonitor
    @ObservedObject var claude: ClaudeSessionMonitor
    @ObservedObject var updater: Updater
    let openSettings: @MainActor () -> Void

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

                if claude.waitingCount > 0 {
                    Label("\(claude.waitingCount) waiting for you", systemImage: "hand.raised.fill")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(UsageStyle.color(for: 70))
                }

                IconButton(symbol: "arrow.clockwise", size: 10) {
                    Task { await usage.refresh() }
                }
                if case .installing(let step) = updater.state {
                    Text(step)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.6))
                } else if let release = updater.availableRelease, updater.blocker == nil {
                    PillButton(title: "Update to build \(release.build)", symbol: "arrow.down.circle.fill") {
                        updater.install()
                    }
                }
                PillButton(title: "Settings…", symbol: "gearshape.fill") {
                    openSettings()
                }
            }
            .frame(height: PanelLayout.header)

            if usage.entries.isEmpty {
                Text(usage.isRefreshing
                     ? "Looking for Claude accounts…"
                     : "No accounts yet. Sign in to Claude Code, or add one under Settings…")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(height: PanelLayout.row, alignment: .leading)
            } else {
                ForEach(usage.entries.prefix(PanelLayout.maxRows)) { entry in
                    UsageRow(
                        entry: entry,
                        sessionLimitAt: usage.forecasts[LimitWindow.key(entry.id, .session)],
                        weeklyLimitAt: usage.forecasts[LimitWindow.key(entry.id, .weekly)],
                        history: usage.sparkline(for: entry.id)
                    )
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
    var sessionLimitAt: Date? = nil
    var weeklyLimitAt: Date? = nil
    var history: [Double] = []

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
            .frame(width: 150, alignment: .leading)

            if let status = entry.status {
                Text(status)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(UsageStyle.color(for: 70))
                    .lineLimit(1)
            } else if entry.source == .admin {
                SpendText(month: entry.monthSpend ?? 0, today: entry.todaySpend ?? 0)
            } else {
                MiniBar(title: "5h", window: entry.session, limitAt: sessionLimitAt)
                MiniBar(title: "week", window: entry.weekly, limitAt: weeklyLimitAt)
                Sparkline(values: history)
                    .frame(width: 46, height: 14)
            }

            Spacer(minLength: 0)
        }
        .frame(height: PanelLayout.row)
    }
}

struct MiniBar: View {
    let title: String
    let window: UsageWindow?
    /// When it'll run out at the current pace (only set if that's before it resets).
    var limitAt: Date? = nil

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
                    .frame(width: max(4, 56 * CGFloat(min(percent, 100) / 100)))
            }
            .frame(width: 56, height: 5)
            Text(window.map { "\(Int($0.percent.rounded()))%" } ?? "–")
                .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(Color.white.opacity(0.9))
                .frame(width: 32, alignment: .leading)
            if let limitAt {
                // On pace to run out before it resets.
                Text("out \(UsageAlertRules.clock(limitAt, now: Date()))")
                    .font(.system(size: 9, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(UsageStyle.color(for: 90))
                    .frame(width: 56, alignment: .leading)
            } else {
                Text(UsageStyle.resetText(window?.resetsAt))
                    .font(.system(size: 9, weight: .medium, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.35))
                    .frame(width: 56, alignment: .leading)
            }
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

/// The last few hours of a 5-hour limit, as a tiny line.
struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { proxy in
            if values.count >= 2 {
                let points = Sparkline.points(values, in: proxy.size)
                Path { path in
                    path.move(to: points[0])
                    for point in points.dropFirst() { path.addLine(to: point) }
                }
                .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))

                Circle()
                    .fill(UsageStyle.color(for: values.last ?? 0))
                    .frame(width: 3.5, height: 3.5)
                    .position(points[points.count - 1])
            }
        }
    }

    static func points(_ values: [Double], in size: CGSize) -> [CGPoint] {
        let step = size.width / CGFloat(max(1, values.count - 1))
        return values.enumerated().map { index, value in
            let clamped = CGFloat(min(max(value, 0), 100) / 100)
            return CGPoint(x: CGFloat(index) * step, y: size.height - clamped * size.height)
        }
    }
}
