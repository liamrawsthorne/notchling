import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

/// Fixed measurements of the open panel (points, in the panel's own space).
enum PanelLayout {
    static let minWidth: CGFloat = 680
    static let widthOverNotch: CGFloat = 420
    static let topSection: CGFloat = 128       // pet + now playing
    static let header: CGFloat = 26            // "Claude usage" title row
    static let row: CGFloat = 26               // one account
    static let bottomPadding: CGFloat = 12
    static let maxRows = 6
    static let faceX: CGFloat = 70
    static let faceDrop: CGFloat = 50          // face centre below the notch
    static let statsX: CGFloat = 132
    static let musicX: CGFloat = 334
    static let sideInset: CGFloat = 22
}

/// Where the notch is and how big it is, in screen points.
struct NotchGeometry: Equatable {
    var notchWidth: CGFloat
    var notchHeight: CGFloat
    var screenFrame: CGRect
    var hasRealNotch: Bool

    /// Size of the black panel when you hover the notch.
    func expandedSize(rows: Int) -> CGSize {
        let visibleRows = CGFloat(max(1, min(PanelLayout.maxRows, rows)))
        return CGSize(
            width: max(notchWidth + PanelLayout.widthOverNotch, PanelLayout.minWidth),
            height: notchHeight + PanelLayout.topSection + PanelLayout.header
                + visibleRows * PanelLayout.row + PanelLayout.bottomPadding
        )
    }

    /// The transparent window is a bit bigger than the largest panel so
    /// floating hearts, z's and keycaps have room to drift.
    var canvasSize: CGSize {
        let largest = expandedSize(rows: PanelLayout.maxRows)
        return CGSize(width: largest.width + 160, height: largest.height + 60)
    }

    var canvasFrame: CGRect {
        hangingRect(canvasSize)
    }

    /// A rect of the given size hanging from the top-centre of the screen.
    func hangingRect(_ size: CGSize) -> CGRect {
        CGRect(
            x: screenFrame.midX - size.width / 2,
            y: screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
    }

    static func current() -> NotchGeometry {
        let screens = NSScreen.screens

        // Prefer the built-in display with a camera housing.
        if let screen = screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            var width: CGFloat = 200
            let left: NSRect? = screen.auxiliaryTopLeftArea
            let right: NSRect? = screen.auxiliaryTopRightArea
            if let left, let right {
                width = screen.frame.width - left.width - right.width
            }
            return NotchGeometry(
                notchWidth: width,
                notchHeight: screen.safeAreaInsets.top,
                screenFrame: screen.frame,
                hasRealNotch: true
            )
        }

        // No notch (external display, lid closed, older Mac): fake one in the menu bar.
        let screen = NSScreen.main ?? screens.first
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let menuBar = screen.map { $0.frame.maxY - $0.visibleFrame.maxY } ?? 24
        return NotchGeometry(
            notchWidth: 180,
            notchHeight: max(24, menuBar),
            screenFrame: frame,
            hasRealNotch: false
        )
    }
}

/// A borderless, transparent panel that floats above the menu bar and never
/// steals keyboard focus (so your typing keeps going where it should).
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Don't let AppKit nudge us down out of the menu bar area.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Lets clicks land on the first try even though the panel is never key.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Owns the panel and runs the heartbeat: read the mouse and keyboard timers,
/// let the brain decide what to do, then update click-through.
@MainActor
final class NotchController {
    private let brain: PetBrain
    private let spotify: SpotifyMonitor
    private let usage: UsageMonitor
    private let alerts: AlertCenter
    private let claude: ClaudeSessionMonitor
    private let library: SpotifyLibrary
    private let updater: Updater
    private let panel: NotchPanel
    private var accountsWindow: NSWindow?
    private var heartbeat: Task<Void, Never>?
    private var lastTick: Double
    private var lastScreenCheck: Double = 0
    private var lastSpotifyPoll: Double = 0
    private var lastAlertPoll: Double = 0
    private var wasExpanded = false

    init() {
        let geometry = NotchGeometry.current()
        brain = PetBrain(geometry: geometry)
        spotify = SpotifyMonitor()
        usage = UsageMonitor()
        alerts = AlertCenter()
        claude = ClaudeSessionMonitor(alerts: alerts)
        library = SpotifyLibrary()
        updater = Updater()
        panel = NotchPanel(
            contentRect: geometry.canvasFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        lastTick = CACurrentMediaTime()
        configurePanel()
    }

    private func configurePanel() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)

        usage.alerts = alerts
        library.alerts = alerts
        updater.alerts = alerts

        let root = NotchRootView(
            brain: brain,
            spotify: spotify,
            usage: usage,
            library: library,
            claude: claude,
            updater: updater,
            openSettings: { [weak self] in self?.showSettings() },
            onAlertTap: { [weak self] alert in self?.open(alert) },
            onAlertDismiss: { [weak self] alert in self?.alerts.resolve(alert.id) }
        )
        let host = FirstClickHostingView(rootView: root)
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.setFrame(brain.geometry.canvasFrame, display: false)
    }

    func start() {
        panel.orderFrontRegardless()
        brain.greet(now: CACurrentMediaTime())
        spotify.start()
        usage.start()
        library.start()
        updater.start()

        heartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let pause = self.tick()
                try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            }
        }
    }

    func save() {
        brain.save()
    }

    /// Clicking an alert brings its app forward (e.g. the terminal running that Claude session).
    func open(_ alert: NotchAlert) {
        if alert.kind == .update {
            updater.install()
            return
        }
        if let bundleID = alert.appBundleID,
           let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            app.activate(options: [.activateAllWindows])
        }
        alerts.resolve(alert.id)
    }

    func showSettings() {
        if accountsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Notchling settings"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: AccountsView(usage: usage, claude: claude, library: library, updater: updater))
            window.center()
            accountsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        accountsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Returns how long to wait before the next tick.
    private func tick() -> Double {
        let now = CACurrentMediaTime()
        let dt = min(0.3, max(0, now - lastTick))
        lastTick = now

        // Displays come and go (lid closed, monitor plugged in, resolution change).
        if now - lastScreenCheck > 2 {
            lastScreenCheck = now
            let geometry = NotchGeometry.current()
            if geometry != brain.geometry {
                brain.geometry = geometry
                panel.setFrame(geometry.canvasFrame, display: true)
            }
        }

        // "How long since any key went down?" needs no keylogging: we never
        // learn which key it was, only that one was pressed.
        let sinceKey = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
        // Claude Code hook events and alert housekeeping, twice a second.
        if now - lastAlertPoll > 0.5 {
            lastAlertPoll = now
            claude.poll()
            alerts.expire()
        }

        brain.update(
            now: now,
            dt: dt,
            mouse: NSEvent.mouseLocation,
            secondsSinceKey: sinceKey,
            musicPlaying: spotify.isPlaying,
            usageGlance: usage.glance,
            usageRows: usage.entries.count,
            alert: alerts.current
        )

        // Opening the panel freshens the numbers.
        if brain.expanded && !wasExpanded {
            usage.refreshIfStale(olderThan: 60)
            lastSpotifyPoll = now
            Task { await spotify.refresh() }
        } else if brain.expanded && now - lastSpotifyPoll > 5 {
            lastSpotifyPoll = now
            Task { await spotify.refresh() }
        }
        wasExpanded = brain.expanded

        // Only catch clicks while the pointer is over the open panel;
        // the rest of the time everything passes straight through.
        let ignore = !brain.wantsMouseEvents
        if panel.ignoresMouseEvents != ignore {
            panel.ignoresMouseEvents = ignore
        }

        return brain.isResting ? 0.25 : 1.0 / 30.0
    }
}
