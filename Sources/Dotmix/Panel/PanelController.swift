import AppKit

/// A window with no title bar that can still take the keyboard, so Escape closes it.
final class MixPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// The window under the menu bar item: made when first asked for, shown and hidden after that.
@MainActor
final class PanelController {
    static let shared = PanelController(mixer: Mixer.shared)

    let panel: MixPanel
    let view: PanelView
    private let mixer: Mixer
    private var monitor: Any?
    private var anchor: CGRect?

    /// In a scratch home every window stays far off screen: pictures come from the views themselves.
    static let offScreen = App.scratchHome != nil

    init(mixer: Mixer) {
        self.mixer = mixer
        view = PanelView(mixer: mixer)
        panel = MixPanel(contentRect: CGRect(x: 0, y: 0, width: PanelView.width, height: view.fittingHeight), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.contentView = view
        panel.onCancel = { [weak self] in self?.close() }
        view.onResize = { [weak self] in self?.place() }
    }

    var isOpen: Bool { panel.isVisible }

    /// When a click outside last put the window away, on the clock events are stamped with.
    private var dismissedAt: TimeInterval?

    /// A click on the menu bar item: shows the window, or puts it away if it is showing. `time` is the click's
    /// own stamp.
    ///
    /// macOS draws menu bar items outside the app, so a click on the item also counts as a click outside the
    /// window and may already have put it away by the time this is called. The same click must not then open
    /// it again.
    func toggle(under anchor: CGRect?, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if isOpen {
            close()
        } else if let dismissedAt, abs(time - dismissedAt) < 0.3 {
            self.dismissedAt = nil
        } else {
            open(under: anchor)
        }
    }

    /// A click somewhere outside the window, stamped `time`: puts the window away, as it does a menu.
    func clickedOutside(at time: TimeInterval) {
        guard isOpen else { return }
        dismissedAt = time
        close()
    }

    func open(under anchor: CGRect?) {
        self.anchor = anchor
        dismissedAt = nil
        mixer.panelOpen = true
        view.refresh()
        place()
        panel.orderFrontRegardless()
        panel.makeKey()
        view.startMeters()
        guard monitor == nil, !Self.offScreen else { return }
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let time = event.timestamp
            MainActor.assumeIsolated { self?.clickedOutside(at: time) }
        }
    }

    func close() {
        guard isOpen else { return }
        view.stopMeters()
        panel.orderOut(nil)
        mixer.panelOpen = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Where the window goes: its top just under the menu bar item, centred on it, kept on the screen.
    static func frame(size: CGSize, anchor: CGRect?, screen: CGRect) -> CGRect {
        let anchor = anchor ?? CGRect(x: screen.maxX - 60, y: screen.maxY, width: 24, height: 0)
        var x = anchor.midX - size.width / 2
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        let top = min(anchor.minY - 6, screen.maxY - 4)
        return CGRect(x: x.rounded(), y: (top - size.height).rounded(), width: size.width, height: size.height)
    }

    private func place() {
        let size = CGSize(width: PanelView.width, height: view.fittingHeight)
        if Self.offScreen {
            panel.setFrame(CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size), display: true)
            return
        }
        let screen = NSScreen.screens.first { screen in anchor.map { screen.frame.intersects($0) } ?? false } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        panel.setFrame(Self.frame(size: size, anchor: anchor, screen: visible), display: true)
    }
}
