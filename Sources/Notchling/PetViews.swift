import AppKit
import SwiftUI

// MARK: - Root

@MainActor
struct NotchRootView: View {
    @ObservedObject var brain: PetBrain
    @ObservedObject var spotify: SpotifyMonitor
    @ObservedObject var usage: UsageMonitor
    @ObservedObject var library: SpotifyLibrary
    @ObservedObject var claude: ClaudeSessionMonitor
    @ObservedObject var updater: Updater
    let openSettings: @MainActor () -> Void
    let onAlertTap: @MainActor (NotchAlert) -> Void
    let onAlertDismiss: @MainActor (NotchAlert) -> Void

    var body: some View {
        let geometry = brain.geometry
        let size = brain.bodySize
        let topRadius = brain.topRadius

        ZStack(alignment: .top) {
            // The body: black, so it melts into the real notch.
            ZStack(alignment: .top) {
                Color.black

                if brain.expanded {
                    ExpandedPanel(brain: brain, spotify: spotify, usage: usage, library: library,
                                  claude: claude, updater: updater, openSettings: openSettings)
                        .frame(width: size.width, height: size.height)
                        .transition(.opacity.animation(.easeOut(duration: 0.2).delay(0.1)))
                } else {
                    ZStack {
                        PetFace(
                            look: brain.look,
                            gaze: brain.gaze,
                            eye: PetBrain.compactEye,
                            spacing: PetBrain.compactEyeSpacing,
                            mouth: brain.mouth,
                            squash: brain.squash,
                            color: brain.eyeColor,
                            dancing: brain.dancing
                        )
                        .position(brain.faceCenter)

                        if let alert = brain.alert, brain.showingBanner {
                            // Something to tell you: pops out beside the face.
                            AlertBanner(
                                alert: alert,
                                width: size.width,
                                centerY: brain.faceCenter.y,
                                onTap: { onAlertTap(alert) },
                                onDismiss: { onAlertDismiss(alert) }
                            )
                            .transition(.opacity)
                        } else {
                            // Album art on the left of the chin, equalizer + usage ring on the right.
                            ChinWidgets(
                                width: size.width,
                                centerY: brain.faceCenter.y,
                                artwork: spotify.artwork,
                                showMusic: brain.musicPlaying && brain.activity != .asleep,
                                usage: brain.usageGlance
                            )
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .transition(.opacity.animation(.easeOut(duration: 0.12)))
                }
            }
            .frame(width: size.width + topRadius * 2, height: size.height)
            .clipShape(NotchShape(topRadius: topRadius, bottomRadius: brain.bottomRadius))

            ParticleLayer(particles: brain.particles)
                .frame(width: geometry.canvasSize.width, height: geometry.canvasSize.height)
                .allowsHitTesting(false)
        }
        .frame(width: geometry.canvasSize.width, height: geometry.canvasSize.height, alignment: .top)
        .animation(.spring(response: 0.38, dampingFraction: 0.72), value: size)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Alert banner (compact)

struct AlertBanner: View {
    let alert: NotchAlert
    let width: CGFloat
    let centerY: CGFloat
    let onTap: () -> Void
    let onDismiss: () -> Void

    private var tint: Color {
        switch alert.kind {
        case .claudeNeedsYou: return UsageStyle.color(for: 70)
        case .usageWarning: return UsageStyle.color(for: 90)
        case .saved: return Color(red: 1.0, green: 0.42, blue: 0.62)
        case .claudeDone, .usageReset, .update: return UsageStyle.color(for: 0)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: alert.symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(alert.title)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !alert.subtitle.isEmpty {
                    Text(alert.subtitle)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.5))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 62)
        .padding(.trailing, 10)
        .frame(width: width, height: 36)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .position(x: width / 2, y: centerY)
    }
}

// MARK: - Chin widgets (compact)

struct ChinWidgets: View {
    let width: CGFloat
    let centerY: CGFloat
    let artwork: NSImage?
    let showMusic: Bool
    let usage: Double?

    var body: some View {
        let rightWidth: CGFloat = (showMusic ? 14 : 0) + (usage != nil ? 14 : 0) + (showMusic && usage != nil ? 6 : 0)

        ZStack {
            if showMusic {
                AlbumThumb(image: artwork, size: 16)
                    .position(x: 20, y: centerY)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
            if rightWidth > 0 {
                HStack(spacing: 6) {
                    if showMusic {
                        EqualizerBars(color: Color.white.opacity(0.85))
                            .frame(width: 14, height: 12)
                    }
                    if let usage {
                        UsageRing(percent: usage)
                            .frame(width: 13, height: 13)
                    }
                }
                .position(x: width - 12 - rightWidth / 2, y: centerY)
                .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: showMusic)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: usage != nil)
    }
}

struct AlbumThumb: View {
    let image: NSImage?
    let size: CGFloat

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Color.white.opacity(0.12)
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.7))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    }
}

/// Four little bars bouncing at slightly different speeds.
struct EqualizerBars: View {
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 1.6) {
                ForEach(0..<4, id: \.self) { index in
                    let speed = 3.1 + Double(index) * 0.9
                    let level = 0.3 + 0.7 * abs(sin(t * speed + Double(index) * 1.7))
                    Capsule()
                        .fill(color)
                        .frame(width: 2.2, height: max(3, 12 * CGFloat(level)))
                }
            }
        }
    }
}

enum UsageStyle {
    static func color(for percent: Double) -> Color {
        switch percent {
        case ..<60: return Color(red: 0.56, green: 0.98, blue: 0.86)
        case ..<85: return Color(red: 1.0, green: 0.76, blue: 0.38)
        default: return Color(red: 1.0, green: 0.42, blue: 0.45)
        }
    }

    /// "2h 10m", "3d 4h", "45m".
    static func resetText(_ date: Date?) -> String {
        guard let date else { return "" }
        let seconds = Int(date.timeIntervalSinceNow)
        if seconds <= 60 { return "now" }
        let minutes = seconds / 60
        let hours = minutes / 60
        let days = hours / 24
        if days > 0 { return "\(days)d \(hours % 24)h" }
        if hours > 0 { return "\(hours)h \(minutes % 60)m" }
        return "\(minutes)m"
    }
}

struct UsageRing: View {
    let percent: Double

    var body: some View {
        let fraction = CGFloat(min(max(percent, 0), 100) / 100)
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.16), lineWidth: 2.2)
            Circle()
                .trim(from: 0, to: max(0.02, fraction))
                .stroke(UsageStyle.color(for: percent), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.easeOut(duration: 0.5), value: percent)
    }
}

// MARK: - Body shape

/// A notch silhouette: concave flares where it meets the top edge of the
/// screen, rounded corners at the bottom.
struct NotchShape: Shape {
    var topRadius: CGFloat
    var bottomRadius: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topRadius, bottomRadius) }
        set {
            topRadius = newValue.first
            bottomRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let tr = max(0, min(topRadius, rect.width / 4, rect.height / 2))
        let br = max(0, min(bottomRadius, (rect.width - 2 * tr) / 2, rect.height - tr))

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr, y: rect.minY + tr),
            control: CGPoint(x: rect.minX + tr, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.minX + tr, y: rect.maxY - br))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + tr + br, y: rect.maxY),
            control: CGPoint(x: rect.minX + tr, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - tr - br, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - tr, y: rect.maxY - br),
            control: CGPoint(x: rect.maxX - tr, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY + tr))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY),
            control: CGPoint(x: rect.maxX - tr, y: rect.minY)
        )
        path.closeSubpath()
        return path
    }
}

// MARK: - Face

struct PetFace: View {
    let look: EyeLook
    let gaze: CGPoint
    let eye: CGSize
    let spacing: CGFloat
    /// nil = no mouth, false = closed, true = open.
    let mouth: Bool?
    let squash: Bool
    let color: Color
    var dancing: Bool = false

    var body: some View {
        // While music plays the whole face bobs and sways to a ~120 bpm beat.
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !dancing)) { context in
            let beat = dancing ? context.date.timeIntervalSinceReferenceDate * 2 * Double.pi * 1.0 : 0
            face
                .offset(
                    x: CGFloat(sin(beat / 2)) * eye.width * 0.22,
                    y: -CGFloat(abs(sin(beat))) * eye.height * 0.2
                )
                .rotationEffect(.degrees(sin(beat / 2) * 7))
        }
    }

    private var face: some View {
        let lookX = gaze.x * eye.width * 0.5
        let lookY = gaze.y * eye.height * 0.22

        return ZStack {
            PetEye(look: look, size: eye, color: color)
                .offset(x: -spacing / 2 + lookX, y: lookY)
            PetEye(look: look, size: eye, color: color)
                .offset(x: spacing / 2 + lookX, y: lookY)

            if let open = mouth {
                Capsule(style: .continuous)
                    .fill(color)
                    .frame(
                        width: eye.width * (open ? 0.85 : 1.0),
                        height: open ? eye.height * 0.5 : max(2, eye.height * 0.15)
                    )
                    .shadow(color: color.opacity(0.6), radius: eye.width * 0.3)
                    .offset(x: lookX * 0.5, y: eye.height * 0.95 + lookY * 0.5)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .scaleEffect(x: squash ? 1.12 : 1, y: squash ? 0.86 : 1)
        .animation(.easeOut(duration: 0.14), value: gaze)
        .animation(.spring(response: 0.16, dampingFraction: 0.75), value: look)
        .animation(.easeOut(duration: 0.07), value: mouth)
        .animation(.spring(response: 0.18, dampingFraction: 0.45), value: squash)
    }
}

struct PetEye: View {
    let look: EyeLook
    let size: CGSize
    let color: Color

    private static let pink = Color(red: 1.0, green: 0.42, blue: 0.62)

    var body: some View {
        ZStack {
            switch look {
            case .happy:
                HappyEyeShape()
                    .stroke(color, style: StrokeStyle(lineWidth: size.width * 0.34, lineCap: .round, lineJoin: .round))
                    .frame(width: size.width * 1.05, height: size.height * 0.42)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            case .love:
                Image(systemName: "heart.fill")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundStyle(PetEye.pink)
                    .frame(width: size.width * 1.4, height: size.width * 1.4)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            case .dizzy:
                SpinningSwirl(color: color, diameter: size.width * 1.35)
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            default:
                // open / blink / sleepy / asleep / surprised all morph one shape.
                RoundedRectangle(cornerRadius: lidShape.corner, style: .continuous)
                    .fill(color)
                    .frame(width: lidShape.size.width, height: lidShape.size.height)
                    .offset(y: lidShape.dropY)
            }
        }
        .frame(width: size.width * 1.5, height: size.height * 1.5)
        .shadow(color: (look == .love ? PetEye.pink : color).opacity(0.7), radius: size.width * 0.35)
    }

    private var lidShape: (size: CGSize, corner: CGFloat, dropY: CGFloat) {
        let w = size.width
        let h = size.height
        switch look {
        case .blink, .asleep:
            let height = max(1.5, h * 0.13)
            return (CGSize(width: w * 1.08, height: height), height / 2, look == .asleep ? h * 0.22 : h * 0.1)
        case .sleepy:
            return (CGSize(width: w, height: h * 0.42), w * 0.3, h * 0.24)
        case .surprised:
            let d = w * 1.2
            return (CGSize(width: d, height: h * 1.12), d * 0.5, 0)
        default:
            return (CGSize(width: w, height: h), w * 0.45, 0)
        }
    }
}

/// The "^" of a happy squint.
struct HappyEyeShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.maxY),
            control: CGPoint(x: rect.midX, y: rect.minY - rect.height)
        )
        return path
    }
}

struct SpinningSwirl: View {
    let color: Color
    let diameter: CGFloat

    var body: some View {
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Image(systemName: "hurricane")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(color)
                .frame(width: diameter, height: diameter)
                .rotationEffect(.degrees(turn * 360))
        }
    }
}

// MARK: - Particles

struct ParticleLayer: View {
    let particles: [Particle]

    var body: some View {
        ZStack {
            ForEach(particles) { particle in
                ParticleView(particle: particle)
            }
        }
    }
}

struct ParticleView: View {
    let particle: Particle
    @State private var launched = false
    @State private var faded = false

    var body: some View {
        glyph
            .scaleEffect(launched ? particle.endScale : particle.startScale)
            .offset(
                x: launched ? particle.travel.width : 0,
                y: launched ? particle.travel.height : 0
            )
            .opacity(faded ? 0 : 1)
            .position(particle.origin)
            .onAppear {
                let move: Animation = particle.accelerates
                    ? .easeIn(duration: particle.lifetime)
                    : .easeOut(duration: particle.lifetime)
                withAnimation(move) { launched = true }
                withAnimation(.easeIn(duration: particle.lifetime)) { faded = true }
            }
    }

    @ViewBuilder
    private var glyph: some View {
        switch particle.kind {
        case .heart:
            Image(systemName: "heart.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(Color(red: 1.0, green: 0.42, blue: 0.62))
        case .z(let letter):
            outlined(Text(letter).font(.system(size: 12, weight: .heavy, design: .rounded)))
        case .word(let text):
            outlined(Text(text).font(.system(size: 10, weight: .heavy, design: .rounded)))
        case .sweat:
            Image(systemName: "drop.fill")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color(red: 0.55, green: 0.8, blue: 1.0))
        case .keycap(let key):
            Text(key)
                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                .foregroundStyle(Color.white)
                .frame(width: 14, height: 14)
                .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.4), lineWidth: 0.75)
                }
        }
    }

    /// White text with a dark halo, readable on light or dark menu bars.
    private func outlined(_ text: Text) -> some View {
        text
            .foregroundStyle(Color.white)
            .shadow(color: Color.black.opacity(0.9), radius: 0.5)
            .shadow(color: Color.black.opacity(0.6), radius: 2)
    }
}
