import AppKit

/// Ways to look at the app and check it without touching it by hand: pictures of a made-up Mac written to
/// files, and checks that run inside the app and print what they found.
///
///     DOTMIX_HOME=<scratch> DOTMIX_SCALE=2 DOTMIX_STILL=1 DOTMIX_DEMO=mix DOTMIX_CAPTURE=out.png Dotmix
///     DOTMIX_HOME=<scratch> Dotmix --self-test core
///     Dotmix --list
///
/// Pictures and checks refuse to run without DOTMIX_HOME, so they can never change the real settings, and in
/// a scratch home the app shows made-up apps and never touches the Mac's sound.
@MainActor
enum DebugTools {
    /// True when this run is a picture or a check, not the app proper.
    static func runIfAsked() -> Bool {
        let arguments = CommandLine.arguments
        if UpdateDebug.runIfAsked() { return true }
        if arguments.contains("--list") {
            listApps()
            exit(0)
        }
        let wantsTest = arguments.firstIndex(of: "--self-test").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let capture = App.environment["DOTMIX_CAPTURE"]
        let icon = App.environment["DOTMIX_CAPTURE_ICON"]
        guard wantsTest != nil || capture != nil || icon != nil else { return false }
        guard App.scratchHome != nil else {
            print("Set DOTMIX_HOME to a scratch folder first.")
            exit(2)
        }
        if let wantsTest {
            Task { @MainActor in
                let failed = await SelfTest.run(wantsTest)
                exit(failed == 0 ? 0 : 1)
            }
        } else if let icon {
            let ok = Capture.writeMenuBarIcon(to: icon)
            print(ok ? "CAPTURE \(icon)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        } else if let capture {
            DispatchQueue.main.async { captureDemo(to: capture) }
        }
        return true
    }

    /// What the audio system knows right now, sorted into apps. Reads only: nothing is listened to.
    private static func listApps() {
        var order: [String] = []
        var groups: [String: (identity: AppIdentity, lines: [String], playing: Bool)] = [:]
        for process in ProcessList.read() {
            let identity = SystemFacts.identity(of: process)
            if groups[identity.key] == nil {
                order.append(identity.key)
                groups[identity.key] = (identity, [], false)
            }
            groups[identity.key]!.lines.append("      pid \(process.pid)  \(process.bundleID.isEmpty ? "(no identifier)" : process.bundleID)\(process.playing ? "  playing" : "")")
            if process.playing { groups[identity.key]!.playing = true }
        }
        for key in order {
            guard let group = groups[key] else { continue }
            print("\(group.playing ? "playing" : "quiet  ")  \(group.identity.name)  [\(key)]\(group.identity.path.map { "  \($0)" } ?? "")")
            group.lines.forEach { print($0) }
        }
        let output = Devices.defaultOutput()
        for device in Devices.outputs() {
            let volume = Devices.volume(of: device.id).map { "\(Int(($0 * 100).rounded()))%" } ?? "no volume of its own"
            print("output\(device.id == output ? "*" : " ")  \(device.name)  [\(device.symbol)]  \(volume)")
        }
        print("allowed to take in sound: \(Permission.state.rawValue)")
    }

    private static func captureDemo(to path: String) {
        Mixer.shared.start()
        let controller = PanelController.shared
        controller.open(under: nil)
        let wait = Double(App.environment["DOTMIX_CAPTURE_DELAY"] ?? "") ?? 0.8
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            controller.view.refresh()
            controller.view.layoutSubtreeIfNeeded()
            controller.view.settleMeters()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                let plain = App.environment["DOTMIX_BACKDROP"] == "none"
                let ok = Capture.write(controller.view, to: path, backdrop: !plain)
                print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
                exit(ok ? 0 : 1)
            }
        }
    }
}

/// Pictures of views, taken from the views themselves. Nothing here looks at the screen.
@MainActor
enum Capture {
    /// The view as a bitmap at the capture scale.
    static func image(of view: NSView) -> CGImage? {
        let scale = Look.fixedScale ?? 2
        let size = view.bounds.size
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    /// Writes the view as a PNG: on its own, or under a strip of made-up menu bar with the shadow a window has.
    static func write(_ view: NSView, to path: String, backdrop: Bool, margin: CGFloat = 48) -> Bool {
        guard let image = image(of: view) else { return false }
        let scale = Look.fixedScale ?? 2
        var result = image
        if backdrop {
            let bar: CGFloat = 25
            let size = CGSize(width: view.bounds.width + margin * 2, height: view.bounds.height + margin * 2 + bar)
            guard let composed = Dots.bitmap(size: size, scale: scale, { context in
                let colors: [UInt32] = [0x2B3A67, 0x4A3F78, 0x8A4F7D]
                let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { RGB($0).cg() } as CFArray, locations: nil)!
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                // A menu bar with nobody's real items in it, and the app's own in the middle.
                context.setFillColor(RGB.black.cg(0.28))
                context.fill(CGRect(x: 0, y: 0, width: size.width, height: bar))
                context.setFillColor(RGB.white.cg(0.7))
                for index in 0..<4 {
                    context.addEllipse(in: CGRect(x: size.width - 30 - CGFloat(index) * 26, y: bar / 2 - 6, width: 12, height: 12))
                }
                for (index, width) in [14.0, 44, 26, 30].enumerated() {
                    context.addPath(CGPath(roundedRect: CGRect(x: 18 + [0.0, 30, 90, 132][index], y: bar / 2 - 3.5, width: width, height: 7), cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
                }
                context.fillPath()
                if let icon = menuBarIcon(scale: scale, ink: RGB.white.cg(0.95)) {
                    context.setFillColor(RGB.white.cg(0.16))
                    context.addPath(CGPath(roundedRect: CGRect(x: size.width / 2 - 14, y: 2, width: 28, height: bar - 4), cornerWidth: 5, cornerHeight: 5, transform: nil))
                    context.fillPath()
                    context.saveGState()
                    context.translateBy(x: size.width / 2 - 9, y: bar / 2 - 9 + 18)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(icon, in: CGRect(x: 0, y: 0, width: 18, height: 18))
                    context.restoreGState()
                }
                let rect = CGRect(x: margin, y: bar + 6, width: view.bounds.width, height: view.bounds.height)
                let shape = CGPath(roundedRect: rect, cornerWidth: Look.cardRadius, cornerHeight: Look.cardRadius, transform: nil)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 30 * scale, color: NSColor.black.withAlphaComponent(0.5).cgColor)
                context.setFillColor(Look.card.cg())
                context.addPath(shape)
                context.fillPath()
                context.restoreGState()
                context.saveGState()
                context.addPath(shape)
                context.clip()
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: rect.size))
                context.restoreGState()
            }) else { return false }
            result = composed
        }
        return png(result, scale: scale, to: path)
    }

    /// The menu bar item's picture in one colour.
    static func menuBarIcon(scale: CGFloat, ink: CGColor) -> CGImage? {
        let icon = StatusItemController.icon()
        guard let mask = icon.bitmap(scale: scale) else { return nil }
        return Dots.bitmap(size: icon.size, scale: scale) { context in
            let rect = CGRect(origin: .zero, size: icon.size)
            context.clip(to: rect, mask: mask)
            context.setFillColor(ink)
            context.fill(rect)
        }
    }

    /// The menu bar item much enlarged, dark on light and light on dark, to judge its shape.
    static func writeMenuBarIcon(to path: String) -> Bool {
        let size = CGSize(width: 260, height: 130)
        guard let image = Dots.bitmap(size: size, scale: 2, { context in
            for (index, pair) in [(RGB(0xE8E8EA), RGB.black), (RGB(0x26262A), RGB.white)].enumerated() {
                let x = CGFloat(index) * 130
                context.setFillColor(pair.0.cg())
                context.fill(CGRect(x: x, y: 0, width: 130, height: 130))
                if let large = menuBarIcon(scale: 10, ink: pair.1.cg(0.9)) {
                    context.saveGState()
                    context.translateBy(x: x + 20, y: 20 + 90)
                    context.scaleBy(x: 1, y: -1)
                    context.interpolationQuality = .none
                    context.draw(large, in: CGRect(x: 0, y: 0, width: 90, height: 90))
                    context.restoreGState()
                }
                if let small = menuBarIcon(scale: 2, ink: pair.1.cg(0.9)) {
                    context.saveGState()
                    context.translateBy(x: x + 108, y: 4 + 18)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(small, in: CGRect(x: 0, y: 0, width: 18, height: 18))
                    context.restoreGState()
                }
            }
        }) else { return false }
        return png(image, scale: 2, to: path)
    }

    static func png(_ image: CGImage, scale: CGFloat, to path: String) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}
