import AppKit
import SwiftUI

@main
struct NotchlingApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // No regular windows: the pet lives in its own floating panel.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: NotchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon, no menu bar takeover.
        NSApp.setActivationPolicy(.accessory)

        let controller = NotchController()
        controller.start()
        self.controller = controller
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.save()
    }
}
