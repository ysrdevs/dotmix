import AppKit

/// A plain view that counts from the top, to hold others.
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// What the window shows when no app has made a sound: the faders in dots, and a line of words.
final class EmptyView: NSView {
    static let height: CGFloat = 132
    private let glyph = CALayer.plain()
    private let title = NSTextField(labelWithString: "Nothing is playing")
    private let detail = NSTextField(labelWithString: "Apps show up here when they make sound.")

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        glyph.magnificationFilter = .nearest
        layer?.addSublayer(glyph)
        title.font = Look.font(12.5, .medium)
        title.textColor = Look.label.ns()
        title.alignment = .center
        detail.font = Look.font(11.5)
        detail.textColor = Look.tertiary.ns()
        detail.alignment = .center
        addSubview(title)
        addSubview(detail)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let pitch: CGFloat = 5
        let size = Dots.glyphSize(Dots.faders, pitch: pitch)
        let scale = dotScale
        withoutAnimation {
            glyph.contentsScale = scale
            glyph.contents = Dots.glyph(Dots.faders, pitch: pitch, scale: scale, color: Look.accent.cg(), unlit: RGB.white.cg(0.07))
            glyph.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: 20, width: size.width, height: size.height)
        }
        title.frame = CGRect(x: 0, y: 78, width: bounds.width, height: 17)
        detail.frame = CGRect(x: 0, y: 97, width: bounds.width, height: 16)
    }
}

/// A few sentences and a button, set in a darker well: why macOS is about to ask a question, or what to do when
/// the answer was no.
final class NoticeCard: NSView {
    private let words = NSTextField(wrappingLabelWithString: "")
    let button = PillButton("")
    private var shown = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Look.well.cg()
        layer?.cornerRadius = 11
        words.font = Look.font(11.5)
        words.textColor = Look.secondary.ns()
        words.isSelectable = false
        addSubview(words)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    func set(_ text: String, button title: String, action: @escaping () -> Void) {
        button.action = action
        guard text + title != shown else { return }
        shown = text + title
        words.stringValue = text
        button.title = title
        needsLayout = true
    }

    /// How tall the card is at a width.
    func height(for width: CGFloat) -> CGFloat {
        let text = words.sizeThatFits(CGSize(width: width - 24, height: 1000))
        return ceil(text.height) + 12 + 10 + PillButton.height + 12
    }

    override func layout() {
        super.layout()
        let text = words.sizeThatFits(CGSize(width: bounds.width - 24, height: 1000))
        words.frame = CGRect(x: 12, y: 12, width: bounds.width - 24, height: ceil(text.height))
        button.frame = CGRect(x: 12, y: words.frame.maxY + 10, width: button.fitting, height: PillButton.height)
    }
}

/// The whole window: the output at the top, then a line for every app that makes sound.
@MainActor
final class PanelView: NSView {
    static let width: CGFloat = 348
    static let headerHeight: CGFloat = 42
    /// More apps than this and the list scrolls.
    static let mostRows = 7

    /// The height changed: the window follows.
    var onResize: (() -> Void)?

    private let mixer: Mixer
    private let backdrop = CAGradientLayer()
    private let display = DotDisplayLayer()
    private let menuButton = RoundButton(symbol: "ellipsis", help: "Settings")
    private let outputRow: RowView
    private let separator = CALayer.plain()
    private let scroll = NSScrollView()
    private let list = FlippedView()
    private let empty = EmptyView()
    private let notice = NoticeCard()
    private(set) var rowViews: [String: RowView] = [:]
    private var order: [String] = []
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private(set) var fittingHeight: CGFloat = 300

    init(mixer: Mixer) {
        self.mixer = mixer
        outputRow = RowView(RowView.Model(id: "output", title: "", picture: .symbol("speaker.wave.2.fill"), volume: 1, isApp: false, display: ""))
        super.init(frame: CGRect(x: 0, y: 0, width: Self.width, height: 300))
        wantsLayer = true
        layer?.cornerRadius = Look.cardRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = RGB.white.cg(0.1)
        backdrop.colors = [Look.cardTop.cg(), Look.card.cg()]
        backdrop.actions = ["bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(backdrop)
        display.columns = 59
        display.align = .left
        layer?.addSublayer(display)
        separator.backgroundColor = RGB.white.cg(0.07)
        layer?.addSublayer(separator)

        addSubview(menuButton)
        menuButton.action = { [weak self] in
            guard let self else { return }
            AppMenu.build().popUp(positioning: nil, at: CGPoint(x: 0, y: self.menuButton.bounds.maxY + 6), in: self.menuButton)
        }
        addSubview(outputRow)
        outputRow.onVolume = { [weak self] in self?.mixer.setMasterVolume($0) }
        outputRow.onMute = { [weak self] in
            guard let self else { return }
            self.mixer.setMasterMuted(!self.mixer.snapshot.muted)
        }
        outputRow.onRoute = { [weak self] view in self?.outputMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: view.bounds.maxY + 6), in: view) }

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = list
        addSubview(scroll)
        addSubview(empty)
        addSubview(notice)

        NotificationCenter.default.addObserver(forName: .mixChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.display.lit = Look.accent
                self?.refresh()
            }
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    // MARK: What is shown

    /// The words of the display at the top.
    static func headline(playing: Int) -> String {
        playing == 0 ? "QUIET" : "\(playing) PLAYING"
    }

    static func outputModel(_ snapshot: Snapshot, output: OutputDevice?) -> RowView.Model {
        var model = RowView.Model(id: "output", title: output?.name ?? "No output", picture: .symbol(output?.symbol ?? "speaker.slash.fill"),
                                  volume: Double(snapshot.volume ?? 1), isApp: false, display: "")
        model.muted = snapshot.muted
        model.sliderEnabled = snapshot.volume != nil
        model.muteEnabled = snapshot.canMute
        model.display = snapshot.muted ? "MUTE" : (snapshot.volume.map { "\(Int(($0 * 100).rounded()))%" } ?? "FIXED")
        model.routeSymbol = "chevron.up.chevron.down"
        model.routeHelp = "Choose where the Mac plays"
        return model
    }

    static func model(for row: MixRow) -> RowView.Model {
        var model = RowView.Model(id: row.id, title: row.name, picture: .app(row.path), volume: row.setting.volume, display: Volume.words(row.setting))
        model.muted = row.setting.muted
        model.playing = row.playing
        if let problem = row.problem {
            model.note = problem
            model.noteIsProblem = true
        } else if let device = row.device {
            model.note = "→ " + device.name
        } else if row.deviceMissing {
            model.note = "→ not connected"
        }
        model.routeLit = row.setting.device != nil
        model.routeHelp = "Choose where \(row.name) plays"
        return model
    }

    /// What the card under the output says, if anything has to be said.
    static func noticeWords(_ permission: Permission.State) -> (text: String, button: String)? {
        switch permission {
        case .unknown:
            return ("To change an app's volume, Dotmix takes in that app's sound and plays it back quieter or louder. macOS will ask whether it may record this Mac's audio. Nothing is recorded and nothing is kept.", "Continue")
        case .denied:
            return ("Dotmix is switched off under Screen & System Audio Recording in System Settings, so it cannot change an app's volume.", "Open System Settings")
        case .granted, .unavailable:
            return nil
        }
    }

    func refresh() {
        let scale = dotScale
        display.contentsScale = scale
        display.unlit = nil
        display.lit = mixer.playingCount == 0 ? Look.secondary : Look.accent
        display.set(Self.headline(playing: mixer.playingCount))
        outputRow.apply(Self.outputModel(mixer.snapshot, output: mixer.output))

        let rows = mixer.rows
        let ids = rows.map(\.id)
        for (id, view) in rowViews where !ids.contains(id) {
            view.removeFromSuperview()
            rowViews[id] = nil
        }
        for row in rows {
            let model = Self.model(for: row)
            if let view = rowViews[row.id] {
                view.apply(model)
            } else {
                let view = RowView(model)
                let id = row.id
                view.onBegin = { [weak self] in self?.mixer.beginDrag(id) }
                view.onVolume = { [weak self] in self?.mixer.setVolume($0, for: id) }
                view.onEnd = { [weak self] in self?.mixer.endDrag(id) }
                view.onMute = { [weak self] in
                    guard let self, let row = self.mixer.row(id) else { return }
                    self.mixer.setMuted(!row.setting.muted, for: id)
                }
                view.onRoute = { [weak self] button in
                    self?.routeMenu(for: id).popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.maxY + 6), in: button)
                }
                view.onMenu = { [weak self] event in
                    guard let self, let view = self.rowViews[id] else { return }
                    NSMenu.popUpContextMenu(self.rowMenu(for: id), with: event, for: view)
                }
                list.addSubview(view)
                rowViews[id] = view
            }
        }
        order = ids

        if let words = Self.noticeWords(mixer.permission) {
            let denied = mixer.permission == .denied
            notice.set(words.text, button: words.button) { [weak self] in
                if denied { Permission.openSettings() } else { self?.mixer.askPermission() }
            }
            notice.isHidden = false
        } else {
            notice.isHidden = true
        }
        empty.isHidden = !rows.isEmpty
        scroll.isHidden = rows.isEmpty
        arrange()
    }

    /// Puts everything in its place and works out how tall the window has to be.
    private func arrange() {
        let width = Self.width
        withoutAnimation {
            backdrop.frame = CGRect(x: 0, y: 0, width: width, height: max(bounds.height, fittingHeight))
            display.frame = CGRect(x: Look.inset + 1, y: 15, width: display.size.width, height: display.size.height)
            separator.frame = CGRect(x: Look.inset, y: Self.headerHeight + RowView.height + 3, width: width - Look.inset * 2, height: 1)
        }
        menuButton.frame = CGRect(x: width - Look.inset - 20, y: 11, width: 20, height: 20)
        outputRow.frame = CGRect(x: 0, y: Self.headerHeight - 2, width: width, height: RowView.height)
        var y = Self.headerHeight + RowView.height + 8
        if !notice.isHidden {
            let height = notice.height(for: width - Look.inset * 2)
            notice.frame = CGRect(x: Look.inset, y: y + 4, width: width - Look.inset * 2, height: height)
            y += height + 10
        }
        if order.isEmpty {
            empty.frame = CGRect(x: 0, y: y, width: width, height: EmptyView.height)
            y += EmptyView.height
        } else {
            for (index, id) in order.enumerated() {
                rowViews[id]?.frame = CGRect(x: 0, y: CGFloat(index) * RowView.height, width: width, height: RowView.height)
            }
            let visible = CGFloat(min(order.count, Self.mostRows)) * RowView.height
            list.frame = CGRect(x: 0, y: 0, width: width, height: CGFloat(order.count) * RowView.height)
            scroll.frame = CGRect(x: 0, y: y, width: width, height: visible)
            y += visible
        }
        let height = y + 8
        if height != fittingHeight {
            fittingHeight = height
            onResize?()
        }
    }

    override func layout() {
        super.layout()
        withoutAnimation { backdrop.frame = bounds }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refresh()
    }

    // MARK: Meters

    /// Starts moving the meters, once for every frame the screen shows.
    func startMeters() {
        guard link == nil, !Look.still else { settleMeters(); return }
        lastTick = CACurrentMediaTime()
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stopMeters() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let elapsed = min(now - lastTick, 0.1)
        lastTick = now
        for (id, view) in rowViews { view.meter(mixer.level(for: id), elapsed: elapsed) }
    }

    /// Shows every meter where it stands, with no motion.
    func settleMeters() {
        for (id, view) in rowViews { view.settle(mixer.level(for: id)) }
    }

    // MARK: Menus

    /// The outputs of the Mac, to choose the one it plays through.
    func outputMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(.heading("Play through"))
        for device in mixer.snapshot.devices {
            menu.addItem(ActionItem(device.name, symbol: device.symbol, checked: device.uid == mixer.snapshot.defaultUID) { [weak self] in
                self?.mixer.chooseOutput(device.uid)
            })
        }
        return menu
    }

    /// Where one app plays: the Mac's output, or one of its own.
    func routeMenu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let row = mixer.row(id) else { return menu }
        menu.addItem(.heading("\(row.name) plays through"))
        let same = mixer.output.map { "The Mac's output (\($0.name))" } ?? "The Mac's output"
        menu.addItem(ActionItem(same, symbol: "arrow.uturn.backward", checked: row.setting.device == nil) { [weak self] in self?.mixer.setDevice(nil, for: id) })
        menu.addItem(.separator())
        for device in mixer.snapshot.devices {
            menu.addItem(ActionItem(device.name, symbol: device.symbol, checked: row.setting.device == device.uid) { [weak self] in
                self?.mixer.setDevice(device.uid, for: id)
            })
        }
        if row.deviceMissing {
            menu.addItem(ActionItem("An output that is not connected", checked: true, enabled: false) {})
        }
        return menu
    }

    func rowMenu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let row = mixer.row(id) else { return menu }
        menu.addItem(ActionItem(row.setting.muted ? "Unmute" : "Mute", symbol: row.setting.muted ? "speaker.wave.2" : "speaker.slash") { [weak self] in
            self?.mixer.setMuted(!row.setting.muted, for: id)
        })
        menu.addItem(ActionItem("Back to 100%", symbol: "arrow.counterclockwise", enabled: !row.setting.isPlain) { [weak self] in self?.mixer.reset(id) })
        menu.addItem(.separator())
        let route = NSMenuItem(title: "Plays Through", action: nil, keyEquivalent: "")
        route.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: nil)
        route.submenu = routeMenu(for: id)
        menu.addItem(route)
        return menu
    }
}
