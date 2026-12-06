import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        installMainMenu()
        if DebugTools.runIfAsked() { return }

        Mixer.shared.start()
        StatusItemController.shared.install()
        Updates.start()
        // After a sleep the outputs may have changed under the engines: make them again.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Mixer.shared.backend.rebuild() }
        }
        // The first time ever, show the window, so it is plain where the app lives.
        if !Preferences.shared.welcomed {
            Preferences.shared.welcomed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { StatusItemController.shared.showPanel() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Every app gets its own sound back at once.
        Mixer.shared.backend.shutDown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening the app again while it runs shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        StatusItemController.shared.showPanel()
        return false
    }

    /// An app with no menu bar of its own still needs a menu for Command-Q to mean something in its window.
    private func installMainMenu() {
        let main = NSMenu()
        let app = NSMenuItem()
        let menu = NSMenu()
        menu.addItem(withTitle: "About \(App.name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(App.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = menu
        main.addItem(app)
        NSApp.mainMenu = main
    }
}
