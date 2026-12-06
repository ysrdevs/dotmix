import AppKit

/// A slider made of dots: lit up to where the volume stands, and brighter up to how loud the app is right now.
///
/// Nothing is drawn while it moves. The dots are one picture used as a mask; under it lie a few plain coloured
/// layers whose widths are whole numbers of dots. Moving the slider or the meter changes a width, and only
/// when it passes a dot.
final class DotSlider: NSView {
    var scale = SliderScale() { didSet { refresh(force: true) } }
    /// Whether the lit part is a quiet bed for a meter (an app) or the whole show (the output).
    var metered = true { didSet { refresh(force: true) } }
    var isEnabled = true

    var onBegin: (() -> Void)?
    var onChange: ((Double) -> Void)?
    var onEnd: (() -> Void)?

    static let pitch = Look.sliderPitch
    static let rows = 2
    static let height = CGFloat(rows) * pitch

    private(set) var volume: Double = 1
    private(set) var level: Double = 0
    private(set) var muted = false
    private(set) var dimmed = false

    private let holder = CALayer.plain()
    private let dots = CALayer.plain()
    private let unlit = CALayer.plain()
    private let mark = CALayer.plain()
    private let bed = CALayer.plain()
    private let hotBed = CALayer.plain()
    private let meter = CALayer.plain()
    private let hotMeter = CALayer.plain()
    private let head = CALayer.plain()
    private var maskKey = ""
    private var shownKey = ""
    private var held = false
    private var scrollEnd: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(holder)
        for part in [unlit, mark, bed, hotBed, meter, hotMeter, head] { holder.addSublayer(part) }
        dots.contentsGravity = .resize
        dots.magnificationFilter = .nearest
        holder.mask = dots
        setAccessibilityRole(.slider)
        NotificationCenter.default.addObserver(forName: .lookChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(force: true) }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// How many dots wide the slider is: as many whole ones as fit.
    var columns: Int { max(Int(bounds.width / Self.pitch), 1) }

    /// How many dots are lit, and how many of those the meter has reached. For checks.
    var shown: (lit: Int, meter: Int) {
        let lit = scale.lit(volume, columns: columns)
        return (lit, muted ? 0 : Int((level * Double(lit)).rounded()))
    }

    override func layout() {
        super.layout()
        let size = CGSize(width: CGFloat(columns) * Self.pitch, height: Self.height)
        withoutAnimation {
            holder.frame = CGRect(x: 0, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            dots.frame = holder.bounds
        }
        let scale = dotScale
        let key = "\(columns)|\(scale)"
        if key != maskKey {
            maskKey = key
            dots.contentsScale = scale
            dots.contents = Dots.grid(columns: columns, rows: Self.rows, pitch: Self.pitch, scale: scale, color: .white)
        }
        refresh(force: true)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    func set(volume: Double, muted: Bool, dimmed: Bool) {
        self.volume = volume
        self.muted = muted
        self.dimmed = dimmed
        refresh(force: false)
    }

    /// How loud the app is right now, from 0 to 1.
    func setLevel(_ level: Double) {
        self.level = min(max(level, 0), 1)
        refresh(force: false)
    }

    private func refresh(force: Bool) {
        let count = columns
        let lit = scale.lit(volume, columns: count)
        let knee = scale.mark(columns: count) ?? count
        let reached = muted || !metered ? 0 : Int((level * Double(lit)).rounded())
        let key = "\(count)|\(lit)|\(reached)|\(muted)|\(dimmed)|\(metered)|\(isEnabled)"
        guard force || key != shownKey else { return }
        shownKey = key

        let pitch = Self.pitch
        let height = Self.height
        func span(_ from: Int, _ to: Int) -> CGRect {
            CGRect(x: CGFloat(from) * pitch, y: 0, width: CGFloat(max(to - from, 0)) * pitch, height: height)
        }
        let accent = Look.accent
        let bedAlpha = muted ? 0 : (metered ? (dimmed ? 0.24 : 0.4) : 0.95)
        withoutAnimation {
            unlit.frame = span(0, count)
            unlit.backgroundColor = RGB.white.cg(0.09)
            mark.frame = span(knee - 1, knee)
            mark.backgroundColor = RGB.white.cg(scale.boost ? 0.26 : 0)
            bed.frame = span(0, min(lit, knee))
            bed.backgroundColor = muted ? RGB.white.cg(0.2) : accent.cg(bedAlpha)
            hotBed.frame = span(knee, lit)
            hotBed.backgroundColor = muted ? RGB.white.cg(0.2) : Look.hot.cg(metered ? (dimmed ? 0.3 : 0.5) : 0.95)
            meter.frame = span(0, min(reached, knee))
            meter.backgroundColor = accent.cg()
            hotMeter.frame = span(knee, reached)
            hotMeter.backgroundColor = Look.hot.cg()
            head.frame = span(lit - 1, lit)
            head.backgroundColor = RGB.white.cg(lit == 0 ? 0 : (muted ? 0.38 : (dimmed ? 0.7 : 0.96)))
        }
        setAccessibilityValue(muted ? "Muted" : "\(Volume.percent(volume)) percent")
    }

    // MARK: The hand

    /// The volume for a place across the slider, in points from its left edge.
    func volume(atX x: CGFloat) -> Double {
        let width = CGFloat(max(columns - 1, 1)) * Self.pitch
        return scale.snapped(at: Double((x - Self.pitch / 2) / width))
    }

    private func follow(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        onChange?(volume(atX: x))
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        if event.clickCount == 2 {
            onBegin?()
            onChange?(scale.boost ? 1 : volume)
            onEnd?()
            return
        }
        held = true
        onBegin?()
        follow(event)
    }

    override func mouseDragged(with event: NSEvent) {
        guard held else { return }
        follow(event)
    }

    override func mouseUp(with event: NSEvent) {
        guard held else { return }
        held = false
        onEnd?()
    }

    override func scrollWheel(with event: NSEvent) {
        // In a list too long for the window the wheel moves the list, not whichever slider is under it.
        if let scroll = enclosingScrollView, let document = scroll.documentView, document.frame.height > scroll.contentView.bounds.height + 0.5 {
            super.scrollWheel(with: event)
            return
        }
        guard isEnabled, !held else { return }
        let delta = event.hasPreciseScrollingDeltas ? Double(event.scrollingDeltaY) * 0.003 : Double(event.scrollingDeltaY) * 0.03
        guard delta != 0 else { return }
        if scrollEnd == nil { onBegin?() }
        scrollEnd?.cancel()
        let top = scale.boost ? Volume.most : 1
        onChange?((min(max(volume + delta, 0), top) * 100).rounded() / 100)
        let end = DispatchWorkItem { [weak self] in
            self?.scrollEnd = nil
            self?.onEnd?()
        }
        scrollEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: end)
    }

    override func accessibilityPerformIncrement() -> Bool {
        step(0.05)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        step(-0.05)
        return true
    }

    /// One step up or down, as the arrow keys and VoiceOver ask for.
    func step(_ amount: Double) {
        guard isEnabled else { return }
        onBegin?()
        onChange?((min(max(volume + amount, 0), scale.boost ? Volume.most : 1) * 100).rounded() / 100)
        onEnd?()
    }
}
