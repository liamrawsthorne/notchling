import AppKit
import QuartzCore
import SwiftUI

enum PetActivity: Equatable {
    case awake, eating, asleep, dizzy, loved
}

enum EyeLook: Equatable {
    case open, blink, sleepy, asleep, surprised, happy, love, dizzy
}

struct Particle: Identifiable {
    enum Kind {
        case heart
        case z(String)
        case keycap(String)
        case word(String)
        case sweat
    }

    let id = UUID()
    let kind: Kind
    /// Start point in canvas coordinates (SwiftUI space, y grows downward).
    let origin: CGPoint
    let travel: CGSize
    let lifetime: Double
    let born: Double
    let startScale: CGFloat
    let endScale: CGFloat
    /// Keycaps get sucked in (speed up); everything else drifts away (slows down).
    let accelerates: Bool
}

/// Everything the pet thinks and feels. The controller feeds it the pointer
/// position and the "seconds since last key" timer ~30 times a second; the
/// views just draw whatever it publishes.
@MainActor
final class PetBrain: ObservableObject {
    private enum Tuning {
        static let drowsyAfter: Double = 40         // seconds of no input
        static let sleepAfter: Double = 75
        static let eatingWindow: Double = 1.1       // stays in "munching" mode this long after a key
        static let hoverDelay: Double = 0.15        // dwell before the panel opens
        static let leaveDelay: Double = 0.35        // grace period before it closes
        static let wakeRadius: Double = 170         // pointer this close to the nest wakes it
        static let bellyPerKey: Double = 0.003      // ~330 keys from empty to full
        static let bellyEmptySeconds: Double = 30 * 60
        static let hungryBelow: Double = 0.2
        static let stuffedAbove: Double = 0.95
        static let shakeSpeed: Double = 1400        // points/second
        static let shakeReversals = 4
        static let ringWhileAsleepAbove: Double = 70
        static let sweatAbove: Double = 90
        static let bannerHoverDelay: Double = 0.9     // longer, so you can click the banner
    }

    private enum Keys {
        static let name = "name", day = "day", keysToday = "keysToday",
                   petsToday = "petsToday", belly = "belly", savedAt = "savedAt"
    }

    static let compactEye = CGSize(width: 9, height: 12)
    static let compactEyeSpacing: CGFloat = 26
    static let bigEye = CGSize(width: 18, height: 24)
    static let bigEyeSpacing: CGFloat = 40

    private static let defaultNames = ["Nib", "Pip", "Mochi", "Bean", "Tofu", "Nugget", "Biscuit", "Pixel", "Dumpling", "Momo"]
    private static let keycapGlyphs: [String] =
        "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map { String($0) } + ["⌘", "⇧", "⌥", "⏎", "?", "!", "1", "7", "{", "}"]

    // MARK: Published state

    @Published var geometry: NotchGeometry
    @Published private(set) var expanded = false
    // Starts "asleep" so the very first update pops it out of the notch.
    @Published private(set) var activity: PetActivity = .asleep
    @Published private(set) var drowsy = false
    @Published private(set) var surprised = false
    @Published private(set) var blinking = false
    @Published private(set) var typingFast = false
    @Published private(set) var gaze: CGPoint = .zero
    @Published private(set) var mouthOpen = false
    @Published private(set) var squash = false
    @Published private(set) var particles: [Particle] = []

    // The outside world, fed in by the controller every tick.
    @Published private(set) var musicPlaying = false
    @Published private(set) var usageGlance: Double?      // tightest Claude limit, 0–100
    @Published private(set) var usageRows = 0
    /// The alert being shown in the notch (nil when there isn't one).
    @Published private(set) var alert: NotchAlert?
    @Published private(set) var cheering = false

    @Published private(set) var name: String
    @Published private(set) var keysToday: Int
    @Published private(set) var petsToday: Int
    @Published private(set) var belly: Double

    // MARK: Private state

    private let store: UserDefaults
    private var day: String
    private var bellyExact: Double
    private var asleep = false
    private var napLock = false          // after "Nap", ignore the pointer until it has wandered off
    private var mouseInsidePanel = false

    private var lastKeyEventTime: Double?
    private var lastKeyAt: Double = -1000
    private var lastMouse: CGPoint?
    private var lastMouseMoveAt: Double = 0
    private var lastPetAt: Double = -1000
    private var lastWokeAt: Double = 0
    private var lastMusicAt: Double = -1000
    private var lastSweatAt: Double = 0
    private var cheerUntil: Double = 0
    private var lastTapAt: Double = 0
    private var mouseInsideBanner = false
    private var recentKeys: [Double] = []
    private var reversals: [Double] = []
    private var lastShakeSign: Double = 0

    private var nextBlinkAt: Double = 0
    private var blinkEndAt: Double = 0
    private var mouthCloseAt: Double = 0
    private var squashEndAt: Double = 0
    private var dizzyUntil: Double = 0
    private var lovedUntil: Double = 0
    private var surprisedUntil: Double = 0
    private var hoverAt: Double?
    private var leftAt: Double?

    private var lastZAt: Double = 0
    private var zFlip = false
    private var lastKeycapAt: Double = 0
    private var keysSinceBurp = 0

    private var dirty = false
    private var lastSave: Double = 0
    private var lastHousekeeping: Double = 0

    init(geometry: NotchGeometry) {
        let store = UserDefaults(suiteName: "dev.notchling.pet") ?? .standard

        var name = store.string(forKey: Keys.name) ?? ""
        if name.isEmpty {
            name = PetBrain.defaultNames.randomElement() ?? "Nib"
            store.set(name, forKey: Keys.name)
        }

        let today = PetBrain.dayString(Date())
        let sameDay = store.string(forKey: Keys.day) == today

        // The belly keeps emptying while the app isn't running.
        var belly = (store.object(forKey: Keys.belly) as? Double) ?? 0.5
        if let savedAt = store.object(forKey: Keys.savedAt) as? Date {
            belly -= Date().timeIntervalSince(savedAt) / Tuning.bellyEmptySeconds
        }
        belly = min(1, max(0, belly))

        self.store = store
        self.geometry = geometry
        self.name = name
        self.day = today
        self.keysToday = sameDay ? store.integer(forKey: Keys.keysToday) : 0
        self.petsToday = sameDay ? store.integer(forKey: Keys.petsToday) : 0
        self.bellyExact = belly
        self.belly = belly
    }

    // MARK: - Derived state for the views

    var wantsMouseEvents: Bool {
        (expanded && mouseInsidePanel) || (showingBanner && mouseInsideBanner)
    }

    /// An alert is popping out of the notch (the open panel hides it).
    var showingBanner: Bool { alert != nil && !expanded }
    var isResting: Bool { asleep && !expanded }

    var look: EyeLook {
        switch activity {
        case .asleep: return .asleep
        case .dizzy: return .dizzy
        case .loved: return .love
        case .eating, .awake:
            if surprised { return .surprised }
            if cheering { return .happy }
            if activity == .eating && typingFast { return .happy }
            if blinking { return .blink }
            if drowsy { return .sleepy }
            return .open
        }
    }

    /// nil = no mouth, false = closed line, true = open.
    var mouth: Bool? {
        switch activity {
        case .eating: return mouthOpen
        case .dizzy: return false
        default: return nil
        }
    }

    var isHungry: Bool { belly < Tuning.hungryBelow }

    /// Bobs along while Spotify is playing.
    var dancing: Bool { musicPlaying && activity == .awake && !drowsy && !surprised && !showingBanner }

    /// Asleep, but a Claude limit is close enough that it keeps a sliver
    /// of chin out so the usage ring stays visible.
    var sleepingLightly: Bool { activity == .asleep && (usageGlance ?? 0) >= Tuning.ringWhileAsleepAbove }

    var eyeColor: Color {
        if isHungry && activity != .loved {
            return Color(red: 1.0, green: 0.76, blue: 0.38)   // amber when hungry
        }
        return Color(red: 0.56, green: 0.98, blue: 0.86)       // minty otherwise
    }

    var moodText: String {
        switch activity {
        case .asleep: return "asleep"
        case .dizzy: return "dizzy!"
        case .loved: return "purring"
        case .eating: return typingFast ? "feasting" : "munching"
        case .awake:
            if (usageGlance ?? 0) >= Tuning.sweatAbove { return "nervous about limits" }
            if musicPlaying { return "vibing" }
            if isHungry { return "hungry" }
            if belly > Tuning.stuffedAbove { return "stuffed" }
            if drowsy { return "drowsy" }
            return "content"
        }
    }

    /// Size of the black body hanging from the top of the screen
    /// (the real notch hides the top part of it).
    var bodySize: CGSize {
        let g = geometry
        if expanded { return g.expandedSize(rows: usageRows) }
        if showingBanner {
            return CGSize(width: max(g.notchWidth + 190, 380), height: g.notchHeight + 40 + (squash ? 3 : 0))
        }
        switch activity {
        case .asleep:
            if sleepingLightly {
                return CGSize(width: g.notchWidth, height: g.notchHeight + 16)
            }
            // Small enough to hide entirely behind the real notch.
            return CGSize(width: g.notchWidth - 14, height: max(6, g.notchHeight - 6))
        case .eating:
            return CGSize(width: g.notchWidth + (squash ? 8 : 0), height: g.notchHeight + 30)
        case .dizzy, .loved:
            return CGSize(width: g.notchWidth + 6, height: g.notchHeight + 24)
        case .awake:
            return CGSize(width: g.notchWidth, height: g.notchHeight + (drowsy ? 13 : 22))
        }
    }

    var topRadius: CGFloat { expanded || showingBanner ? 10 : (activity == .asleep ? 4 : 7) }
    var bottomRadius: CGFloat { expanded ? 26 : (showingBanner ? 20 : (activity == .asleep ? 8 : 13)) }

    /// Centre of the face, in the body's own coordinates.
    var faceCenter: CGPoint {
        let g = geometry
        if expanded {
            return CGPoint(x: PanelLayout.faceX, y: g.notchHeight + PanelLayout.faceDrop)
        }
        if showingBanner {
            return CGPoint(x: 36, y: g.notchHeight + 19)
        }
        let y: CGFloat
        switch activity {
        case .asleep: y = sleepingLightly ? g.notchHeight + 8 : g.notchHeight - 4
        case .eating: y = g.notchHeight + 10
        default: y = g.notchHeight + (drowsy ? 5 : 11)
        }
        return CGPoint(x: bodySize.width / 2, y: y)
    }

    private var canvasFaceCenter: CGPoint {
        let canvas = geometry.canvasSize
        let face = faceCenter
        return CGPoint(x: canvas.width / 2 - bodySize.width / 2 + face.x, y: face.y)
    }

    // MARK: - Actions from the UI

    func greet(now: Double) {
        lastWokeAt = now
        lastMouseMoveAt = now
        surprisedUntil = now + 1.0
        nextBlinkAt = now + 1.6
        spawnWord("hi!", now: now)
    }

    func pet() {
        let now = CACurrentMediaTime()
        lastPetAt = now
        petsToday += 1
        dirty = true
        if asleep { wake(now: now, startled: false) }
        dizzyUntil = 0
        lovedUntil = now + 1.8
        spawnHearts(now: now)
    }

    func toggleNap() {
        let now = CACurrentMediaTime()
        if asleep {
            wake(now: now, startled: false)
        } else {
            fallAsleep(now: now)
            napLock = true
        }
    }

    // MARK: - The heartbeat

    func update(
        now: Double,
        dt: Double,
        mouse: CGPoint,
        secondsSinceKey: Double,
        musicPlaying playing: Bool,
        usageGlance glance: Double?,
        usageRows rows: Int,
        alert incoming: NotchAlert?
    ) {
        senseWorld(now: now, musicPlaying: playing, usageGlance: glance, usageRows: rows)
        senseAlert(now: now, incoming: incoming)
        senseKeyboard(now: now, secondsSinceKey: secondsSinceKey)
        let moved = senseMouse(now: now, dt: dt, mouse: mouse)
        updateHover(now: now, mouse: mouse)
        updateSleep(now: now, mouse: mouse, moved: moved)
        updateTimers(now: now)
        updateActivity(now: now)
        updateGaze(now: now, mouse: mouse)
        updateBelly(dt: dt)
        updateParticles(now: now)
        housekeeping(now: now)
    }

    private func senseWorld(now: Double, musicPlaying playing: Bool, usageGlance glance: Double?, usageRows rows: Int) {
        if playing != musicPlaying {
            musicPlaying = playing
            // Music wakes it up; it won't nod off while something's playing.
            if playing && asleep { wake(now: now, startled: false) }
        }
        if playing { lastMusicAt = now }

        let rounded = glance.map { $0.rounded() }
        if rounded != usageGlance { usageGlance = rounded }
        if rows != usageRows { usageRows = rows }

        // Nervous sweat when a Claude limit is nearly used up.
        if let tight = usageGlance, tight >= Tuning.sweatAbove,
           !asleep, !expanded, now - lastSweatAt > 6 {
            lastSweatAt = now
            spawnSweat(now: now)
        }
    }

    /// Reacts when a new alert arrives, and keeps tapping on the glass while
    /// Claude is waiting for you.
    private func senseAlert(now: Double, incoming: NotchAlert?) {
        if incoming?.id != alert?.id || incoming?.title != alert?.title || incoming?.subtitle != alert?.subtitle {
            let isNew = incoming != nil && incoming?.id != alert?.id
            alert = incoming
            if let incoming, isNew {
                if asleep { wake(now: now, startled: incoming.kind == .claudeNeedsYou) }
                switch incoming.kind {
                case .claudeNeedsYou:
                    surprisedUntil = now + 0.8
                    spawnWord("!", now: now)
                case .claudeDone:
                    cheerUntil = now + 2.5
                    spawnWord("done!", now: now)
                case .usageWarning:
                    lastSweatAt = 0      // sweat straight away
                case .usageReset:
                    cheerUntil = now + 2
                    spawnWord("refilled!", now: now)
                    spawnHearts(now: now)
                case .saved:
                    lovedUntil = now + 1.6
                    spawnWord("saved!", now: now)
                    spawnHearts(now: now)
                case .update:
                    surprisedUntil = now + 0.8
                    spawnWord("new me!", now: now)
                }
            }
        }

        // Tap tap tap on the glass.
        if alert?.kind == .claudeNeedsYou, !expanded, now - lastTapAt > 1.3 {
            lastTapAt = now
            squash = true
            squashEndAt = now + 0.12
        }
        // Worried sweat for limit warnings.
        if alert?.kind == .usageWarning, now - lastSweatAt > 3 {
            lastSweatAt = now
            spawnSweat(now: now)
        }
    }

    private func senseKeyboard(now: Double, secondsSinceKey: Double) {
        // Absolute time of the most recent key press. If it moved forward
        // since the last tick, someone pressed a key: snack time.
        let keyTime = now - secondsSinceKey
        defer { lastKeyEventTime = keyTime }
        guard let previous = lastKeyEventTime else { return }
        if keyTime > previous + 0.004 {
            handleKeystroke(now: now)
        }
    }

    private func senseMouse(now: Double, dt: Double, mouse: CGPoint) -> Bool {
        let previous = lastMouse ?? mouse
        lastMouse = mouse
        let dx = Double(mouse.x - previous.x)
        let dy = Double(mouse.y - previous.y)
        let moved = abs(dx) + abs(dy) > 0.5
        if moved { lastMouseMoveAt = now }
        if dt > 0 { detectShake(vx: dx / dt, now: now) }
        return moved
    }

    /// Several fast left-right reversals in quick succession = you shook it.
    private func detectShake(vx: Double, now: Double) {
        if abs(vx) > Tuning.shakeSpeed {
            let sign: Double = vx > 0 ? 1 : -1
            if sign != lastShakeSign {
                if lastShakeSign != 0 { reversals.append(now) }
                lastShakeSign = sign
            }
        }
        reversals.removeAll { now - $0 > 1.2 }
        if reversals.count >= Tuning.shakeReversals && !asleep && now >= dizzyUntil {
            reversals.removeAll()
            dizzyUntil = now + 2.8
            lovedUntil = 0
            spawnWord("whoa", now: now)
        }
    }

    private func updateHover(now: Double, mouse: CGPoint) {
        let g = geometry
        if expanded {
            mouseInsidePanel = g.hangingRect(g.expandedSize(rows: usageRows)).insetBy(dx: -10, dy: -10).contains(mouse)
            if mouseInsidePanel {
                leftAt = nil
            } else {
                if leftAt == nil { leftAt = now }
                if let since = leftAt, now - since > Tuning.leaveDelay {
                    setExpanded(false, now: now)
                }
            }
        } else {
            mouseInsidePanel = false
            let notch = g.hangingRect(CGSize(width: g.notchWidth, height: g.notchHeight))
            let zone = notch.union(g.hangingRect(bodySize)).insetBy(dx: -4, dy: -4)
            mouseInsideBanner = showingBanner && zone.contains(mouse)
            let delay = showingBanner ? Tuning.bannerHoverDelay : Tuning.hoverDelay
            if zone.contains(mouse) {
                if hoverAt == nil { hoverAt = now }
                if let since = hoverAt, now - since > delay {
                    setExpanded(true, now: now)
                }
            } else {
                hoverAt = nil
            }
        }
    }

    private func setExpanded(_ value: Bool, now: Double) {
        guard value != expanded else { return }
        expanded = value
        hoverAt = nil
        leftAt = nil
        if value {
            if asleep && !napLock { wake(now: now, startled: true) }
        } else {
            mouseInsidePanel = false
        }
    }

    private func updateSleep(now: Double, mouse: CGPoint, moved: Bool) {
        let g = geometry
        let idle = now - max(lastKeyAt, lastMouseMoveAt, lastPetAt, lastWokeAt, lastMusicAt)

        if asleep {
            let nestX = Double(g.screenFrame.midX)
            let nestY = Double(g.screenFrame.maxY - g.notchHeight / 2)
            let distance = hypot(Double(mouse.x) - nestX, Double(mouse.y) - nestY)
            let near = distance < Tuning.wakeRadius
            if napLock {
                if !near { napLock = false }
            } else if near && moved && !expanded {
                wake(now: now, startled: true)
            }
        } else if !expanded && idle > Tuning.sleepAfter {
            fallAsleep(now: now)
        }

        let isDrowsy = !asleep && !expanded && idle > Tuning.drowsyAfter
        if isDrowsy != drowsy { drowsy = isDrowsy }
    }

    private func updateTimers(now: Double) {
        if mouthOpen && now >= mouthCloseAt { mouthOpen = false }
        if squash && now >= squashEndAt { squash = false }

        let isSurprised = now < surprisedUntil
        if isSurprised != surprised { surprised = isSurprised }
        let isCheering = now < cheerUntil
        if isCheering != cheering { cheering = isCheering }

        recentKeys.removeAll { now - $0 > 2 }
        let fast = recentKeys.count >= 10       // 5+ keys a second
        if fast != typingFast { typingFast = fast }

        if blinking {
            if now >= blinkEndAt { blinking = false }
        } else if now >= nextBlinkAt && !asleep {
            blinking = true
            blinkEndAt = now + 0.15
            // Every so often, a quick double blink.
            nextBlinkAt = Double.random(in: 0...1) < 0.2
                ? now + 0.35
                : now + Double.random(in: 2.2...5.5)
        }
    }

    private func updateActivity(now: Double) {
        let next: PetActivity
        if asleep {
            next = .asleep
        } else if now < dizzyUntil {
            next = .dizzy
        } else if now < lovedUntil {
            next = .loved
        } else if now - lastKeyAt < Tuning.eatingWindow {
            next = .eating
        } else {
            next = .awake
        }
        if next != activity { activity = next }
    }

    private func updateGaze(now: Double, mouse: CGPoint) {
        let target: CGPoint
        switch activity {
        case .asleep, .dizzy:
            target = .zero
        case .eating:
            // Typing with the mouse parked: watch the keyboard.
            target = now - lastMouseMoveAt > 0.8 ? CGPoint(x: 0, y: 1) : gazeToward(mouse)
        case .awake, .loved:
            if showingBanner && now - lastMouseMoveAt > 1 {
                // Glance at the message it's showing you.
                target = CGPoint(x: 0.6, y: 0.1)
            } else if bellyExact < Tuning.hungryBelow && now - lastMouseMoveAt > 4 {
                // Hungry and bored: stare at the keyboard, glancing side to side.
                let side: CGFloat = Int(now / 1.8) % 2 == 0 ? -0.35 : 0.35
                target = CGPoint(x: side, y: 1)
            } else {
                target = gazeToward(mouse)
            }
        }
        if abs(target.x - gaze.x) > 0.02 || abs(target.y - gaze.y) > 0.02 {
            gaze = target
        }
    }

    /// -1...1 on each axis; positive y means "look down" (SwiftUI's y axis).
    private func gazeToward(_ mouse: CGPoint) -> CGPoint {
        let g = geometry
        let face = faceCenter
        // Face position in screen coordinates (AppKit: y grows upward).
        let faceX = g.screenFrame.midX - bodySize.width / 2 + face.x
        let faceY = g.screenFrame.maxY - face.y
        let dx = mouse.x - faceX
        let dy = faceY - mouse.y
        // Up close (panel open) the eyes follow small movements; from afar they saturate gently.
        let reachX: CGFloat = expanded ? 110 : 260
        let reachY: CGFloat = expanded ? 70 : 180
        return CGPoint(x: dx / (abs(dx) + reachX), y: dy / (abs(dy) + reachY))
    }

    private func updateBelly(dt: Double) {
        bellyExact = max(0, bellyExact - dt / Tuning.bellyEmptySeconds)
        if abs(bellyExact - belly) >= 0.005 { belly = bellyExact }
    }

    private func updateParticles(now: Double) {
        if !particles.isEmpty {
            let alive = particles.filter { now - $0.born < $0.lifetime + 0.15 }
            if alive.count != particles.count { particles = alive }
        }
        if asleep && !expanded && now - lastZAt > 1.7 {
            lastZAt = now
            spawnZ(now: now)
        }
    }

    private func housekeeping(now: Double) {
        if now - lastHousekeeping > 20 {
            lastHousekeeping = now

            let today = PetBrain.dayString(Date())
            if today != day {
                day = today
                keysToday = 0
                petsToday = 0
                dirty = true
            }

            // Pick up a rename done with `defaults write dev.notchling.pet name …`.
            if let stored = store.string(forKey: Keys.name), !stored.isEmpty, stored != name {
                name = stored
            }
        }
        if dirty && now - lastSave > 5 { save() }
    }

    // MARK: - Reactions

    private func handleKeystroke(now: Double) {
        lastKeyAt = now
        recentKeys.append(now)
        keysToday += 1
        bellyExact = min(1, bellyExact + Tuning.bellyPerKey)
        dirty = true

        if asleep {
            // The first key just wakes it up.
            wake(now: now, startled: true)
            return
        }
        if now < dizzyUntil { return }

        // Chomp.
        mouthOpen.toggle()
        mouthCloseAt = now + 0.1
        squash.toggle()
        squashEndAt = now + 0.08

        if !expanded && now - lastKeycapAt > 0.09 && particles.count < 16 {
            lastKeycapAt = now
            spawnKeycap(now: now)
        }

        if bellyExact > Tuning.stuffedAbove {
            keysSinceBurp += 1
            if keysSinceBurp >= 45 {
                keysSinceBurp = 0
                spawnWord("burp!", now: now)
            }
        }
    }

    private func fallAsleep(now: Double) {
        asleep = true
        lastZAt = now
        dizzyUntil = 0
        lovedUntil = 0
        surprisedUntil = 0
    }

    private func wake(now: Double, startled: Bool) {
        asleep = false
        napLock = false
        lastWokeAt = now
        nextBlinkAt = now + 1.4
        if startled {
            surprisedUntil = now + 0.9
            spawnWord("!", now: now)
        }
    }

    // MARK: - Particles

    private func spawnKeycap(now: Double) {
        // A random keycap (never the key you actually pressed — it can't know)
        // flies up from below and gets gobbled.
        let face = canvasFaceCenter
        let mouth = CGPoint(x: face.x, y: face.y + PetBrain.compactEye.height * 0.95)
        let start = CGPoint(
            x: mouth.x + CGFloat.random(in: -54...54),
            y: mouth.y + CGFloat.random(in: 30...46)
        )
        particles.append(Particle(
            kind: .keycap(PetBrain.keycapGlyphs.randomElement() ?? "A"),
            origin: start,
            travel: CGSize(width: mouth.x - start.x, height: mouth.y - start.y),
            lifetime: 0.4,
            born: now,
            startScale: 1.0,
            endScale: 0.2,
            accelerates: true
        ))
    }

    private func spawnZ(now: Double) {
        let g = geometry
        let origin = CGPoint(x: g.canvasSize.width / 2 + g.notchWidth / 2 + 6, y: g.notchHeight - 8)
        zFlip.toggle()
        particles.append(Particle(
            kind: .z(zFlip ? "Z" : "z"),
            origin: origin,
            travel: CGSize(width: CGFloat.random(in: 24...36), height: CGFloat.random(in: 12...22)),
            lifetime: 2.2,
            born: now,
            startScale: 0.5,
            endScale: 1.25,
            accelerates: false
        ))
    }

    private func spawnHearts(now: Double) {
        let face = canvasFaceCenter
        for i in 0..<3 {
            let lane = CGFloat(i - 1)
            particles.append(Particle(
                kind: .heart,
                origin: CGPoint(x: face.x + lane * 14, y: face.y - 6),
                travel: CGSize(
                    width: lane * 18 + CGFloat.random(in: -8...8),
                    height: CGFloat.random(in: (-46)...(-26))
                ),
                lifetime: 1.1 + Double(i) * 0.12,
                born: now,
                startScale: 0.4,
                endScale: 1.15,
                accelerates: false
            ))
        }
    }

    private func spawnSweat(now: Double) {
        let face = canvasFaceCenter
        particles.append(Particle(
            kind: .sweat,
            origin: CGPoint(x: face.x + PetBrain.compactEyeSpacing / 2 + 9, y: face.y - 5),
            travel: CGSize(width: 3, height: 14),
            lifetime: 1.2,
            born: now,
            startScale: 0.7,
            endScale: 1.0,
            accelerates: true
        ))
    }

    private func spawnWord(_ text: String, now: Double) {
        let face = canvasFaceCenter
        particles.append(Particle(
            kind: .word(text),
            origin: CGPoint(x: face.x + 34, y: face.y + 6),
            travel: CGSize(width: 22, height: 12),
            lifetime: 1.3,
            born: now,
            startScale: 0.6,
            endScale: 1.1,
            accelerates: false
        ))
    }

    // MARK: - Persistence

    func save() {
        store.set(day, forKey: Keys.day)
        store.set(keysToday, forKey: Keys.keysToday)
        store.set(petsToday, forKey: Keys.petsToday)
        store.set(bellyExact, forKey: Keys.belly)
        store.set(Date(), forKey: Keys.savedAt)
        dirty = false
        lastSave = CACurrentMediaTime()
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func dayString(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }
}
