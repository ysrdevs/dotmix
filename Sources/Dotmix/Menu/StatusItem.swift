import AppKit

/// The menu both the menu bar item (on a right click) and the window's own button show.
@MainActor
enum AppMenu {
    static func build() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let login = LoginItem.state
        menu.addItem(ActionItem(login == .needsApproval ? "Open at Login (allow it in System Settings)" : "Open at Login", checked: login != .off) {
            if login == .needsApproval { LoginItem.openSystemSettings() } else { LoginItem.set(login == .off) }
        })
        let colour = NSMenuItem(title: "Colour", action: nil, keyEquivalent: "")
        let colours = NSMenu()
        for accent in Accent.allCases {
            colours.addItem(ActionItem(accent.title, checked: Preferences.shared.accent == accent) {
                Preferences.shared.accent = accent
                NotificationCenter.default.post(name: .lookChanged, object: nil)
                Updates.accentChanged()
            })
        }
        colour.submenu = colours
        menu.addItem(colour)
        menu.addItem(.separator())
        menu.addItem(ActionItem(Updates.waitingVersion.map { "Update to \($0)…" } ?? "Check for Updates…") {
            PanelController.shared.close()
            Updates.check(byHand: true)
        })
        menu.addItem(ActionItem("Look for Updates Daily", checked: Preferences.shared.checksForUpdates) {
            Preferences.shared.checksForUpdates.toggle()
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem("About \(App.name)") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        })
        menu.addItem(ActionItem("Quit \(App.name)", key: "q") { NSApp.terminate(nil) })
        return menu
    }
}

/// The item in the menu bar: a click opens the window, a right click the menu.
@MainActor
final class StatusItemController: NSObject {
    static let shared = StatusItemController()

    private(set) var item: NSStatusItem?

    /// Debug: a scratch home keeps a run out of the menu bar unless DOTMIX_MENU=on asks for the item.
    static let disabled = App.environment["DOTMIX_MENU"] == "off" || (App.scratchHome != nil && App.environment["DOTMIX_MENU"] != "on")

    func install() {
        guard !Self.disabled, item == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.icon()
        item.button?.toolTip = "\(App.name): how loud each app is"
        item.button?.setAccessibilityLabel(App.name)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        self.item = item
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true {
            guard let button = item?.button else { return }
            PanelController.shared.close()
            AppMenu.build().popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 5), in: button)
        } else {
            PanelController.shared.toggle(under: item?.button?.window?.frame, at: event?.timestamp ?? ProcessInfo.processInfo.systemUptime)
        }
    }

    func showPanel() {
        PanelController.shared.open(under: item?.button?.window?.frame)
    }

    /// Three faders, each a column of small dots with one large one, as a template the menu bar inks itself.
    static func icon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setFill()
            let knobs = [3, 1, 2]
            for column in 0..<3 {
                let x = 3.75 + CGFloat(column) * 5.25
                for row in 0..<5 {
                    let y = 2.5 + CGFloat(row) * 3.25
                    let radius: CGFloat = row == knobs[column] ? 1.95 : 0.8
                    NSBezierPath(ovalIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
