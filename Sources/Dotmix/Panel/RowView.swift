import AppKit

/// One line of the window: a picture, a name, a small display with the volume, a slider and two buttons.
/// The output's line and every app's line are the same view, told what to show.
final class RowView: NSView {
    struct Model: Equatable {
        enum Picture: Equatable {
            case app(String?)
            case symbol(String)
        }

        var id: String
        var title: String
        /// A few quieter words after the name: where the app is sent, or what went wrong.
        var note = ""
        var noteIsProblem = false
        var picture: Picture
        var volume: Double
        var muted = false
        var playing = true
        /// The slider goes past 100% and has a meter (an app), or stops at 100% with none (the output).
        var isApp = true
        /// The words on the small display.
        var display: String
        var sliderEnabled = true
        var muteEnabled = true
        /// The second button: lit when the app has an output of its own.
        var routeSymbol = "arrow.triangle.branch"
        var routeLit = false
        var routeHelp = "Choose where this app plays"
    }

    static let height: CGFloat = 52
    static let pictureSize: CGFloat = 30

    var onBegin: (() -> Void)?
    var onVolume: ((Double) -> Void)?
    var onEnd: (() -> Void)?
    var onMute: (() -> Void)?
    /// The second button was pressed: the view is given so a menu can open under it.
    var onRoute: ((NSView) -> Void)?
    var onMenu: ((NSEvent) -> Void)?

    private(set) var model: Model
    let slider = DotSlider()
    private let picture = CALayer.plain()
    private let label = NSTextField(labelWithString: "")
    /// How many dots wide the small display is: four characters.
    static let displayColumns = 23
    private let display = DotDisplayLayer()
    let muteButton = RoundButton(symbol: "speaker.wave.2.fill", help: "Mute")
    let routeButton = RoundButton(symbol: "arrow.triangle.branch", help: "")
    private var shownLevel = 0.0
    private var pictureKey = ""

    init(_ model: Model) {
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 348, height: Self.height))
        wantsLayer = true
        picture.contentsGravity = .resizeAspect
        layer?.addSublayer(picture)
        display.columns = Self.displayColumns
        display.align = .right
        layer?.addSublayer(display)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isSelectable = false
        addSubview(label)
        addSubview(slider)
        addSubview(muteButton)
        addSubview(routeButton)
        slider.onBegin = { [weak self] in self?.onBegin?() }
        slider.onChange = { [weak self] in self?.onVolume?($0) }
        slider.onEnd = { [weak self] in self?.onEnd?() }
        muteButton.action = { [weak self] in self?.onMute?() }
        routeButton.action = { [weak self] in
            guard let self else { return }
            self.onRoute?(self.routeButton)
        }
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.show(force: true) }
        }
        show(force: true)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let inset = Look.inset
        let right = bounds.width - inset
        let textLeft = inset + Self.pictureSize + 10
        withoutAnimation {
            picture.frame = CGRect(x: inset, y: (Self.height - Self.pictureSize) / 2, width: Self.pictureSize, height: Self.pictureSize)
            display.frame = CGRect(x: right - display.size.width, y: 10, width: display.size.width, height: display.size.height)
        }
        label.frame = CGRect(x: textLeft, y: 7, width: right - display.size.width - 8 - textLeft, height: 17)
        muteButton.frame = CGRect(x: right - 20, y: 28, width: 20, height: 20)
        routeButton.frame = CGRect(x: right - 20 - 6 - 20, y: 28, width: 20, height: 20)
        slider.frame = CGRect(x: textLeft, y: 28, width: routeButton.frame.minX - 10 - textLeft, height: 20)
        show(force: true)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    func apply(_ next: Model) {
        guard next != model else { return }
        model = next
        show(force: false)
    }

    private func show(force: Bool) {
        let scale = dotScale
        let key = "\(model.picture)|\(scale)"
        if key != pictureKey {
            pictureKey = key
            picture.contentsScale = scale
            switch model.picture {
            case .app(let path): picture.contents = Icons.app(path, size: Self.pictureSize, scale: scale)
            case .symbol(let name): picture.contents = Icons.tile(name, size: Self.pictureSize, scale: scale)
            }
        }
        picture.opacity = model.playing || !model.isApp ? 1 : 0.55

        let text = NSMutableAttributedString(string: model.title, attributes: [
            .font: Look.font(12.5, .medium),
            .foregroundColor: (model.playing || !model.isApp ? Look.label : Look.secondary).ns(),
        ])
        if !model.note.isEmpty {
            text.append(NSAttributedString(string: "  " + model.note, attributes: [
                .font: Look.font(11, .regular),
                .foregroundColor: (model.noteIsProblem ? Look.red : Look.tertiary).ns(),
            ]))
        }
        label.attributedStringValue = text

        display.contentsScale = scale
        display.unlit = nil
        display.lit = model.muted ? Look.secondary : (model.isApp && model.volume > 1 ? Look.hot : Look.accent)
        display.set(model.display)

        slider.scale = SliderScale(boost: model.isApp)
        slider.metered = model.isApp
        slider.isEnabled = model.sliderEnabled
        slider.set(volume: model.volume, muted: model.muted, dimmed: model.isApp && !model.playing)
        slider.alphaValue = model.sliderEnabled ? 1 : 0.45
        slider.setAccessibilityLabel("\(model.title) volume")

        muteButton.symbol = model.muted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        muteButton.isOn = model.muted
        muteButton.toolTip = model.muted ? "Unmute \(model.title)" : "Mute \(model.title)"
        muteButton.setAccessibilityLabel(muteButton.toolTip)
        muteButton.alphaValue = model.muteEnabled ? 1 : 0.35
        routeButton.symbol = model.routeSymbol
        routeButton.isOn = model.routeLit
        routeButton.toolTip = model.routeHelp
        routeButton.setAccessibilityLabel(model.routeHelp)
    }

    /// Moves the meter towards how loud the app is now: up at once, down at an even pace.
    func meter(_ level: Double, elapsed: Double) {
        let target = model.isApp && !model.muted ? level : 0
        shownLevel = max(target, shownLevel - elapsed * 1.7)
        slider.setLevel(shownLevel)
    }

    /// Sets the meter with no easing, for a picture.
    func settle(_ level: Double) {
        shownLevel = model.isApp && !model.muted ? level : 0
        slider.setLevel(shownLevel)
    }

    override func rightMouseDown(with event: NSEvent) {
        onMenu?(event)
    }
}
