import AppKit
import SwiftUI

@MainActor
final class DemoAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let controller = DemoController()
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let hostingView = NSHostingView(rootView: DemoView(controller: controller))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 248),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "MagSafe LED Demo"
        win.contentView = hostingView
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        self.window = win

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.resetSynchronouslyForExit()
    }
}

@main
struct MagSafeLEDDemoApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = DemoAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
