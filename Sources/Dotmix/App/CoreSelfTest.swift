import AppKit
import CoreAudio

/// Checks of everything that needs no real sound: the sums, sorting processes into apps, the work done on each
/// piece of sound, what the mixer decides, and the window, on a made-up Mac.
@MainActor
enum CoreSelfTest {
    static func run() async -> Int {
        volume()
        owner()
        dsp()
        settings()
        mixer()
        window()
        return SelfTest.finish()
    }

    private static func near(_ a: Double, _ b: Double, _ within: Double = 0.0001) -> Bool { abs(a - b) <= within }

    // MARK: Sums

    private static func volume() {
        let check = SelfTest.check
        check(Volume.gain(1) == 1 && Volume.gain(0) == 0, "an app's own volume is a gain of 1, silence 0")
        check(Volume.gain(0.5) == 0.25 && Volume.gain(2) == 4, "half way is a quarter of the strength, the top four times")
        check(Volume.gain(3) == 4 && Volume.gain(-1) == 0, "a volume outside the slider is held to its ends")
        check(Volume.percent(0.454) == 45 && Volume.percent(2) == 200, "a volume reads as a whole percent")
        check(Volume.words(AppSetting(volume: 0.3)) == "30%" && Volume.words(AppSetting(volume: 0.3, muted: true)) == "MUTE", "the small display says the percent, or MUTE")

        let scale = SliderScale()
        check(near(scale.place(of: 1), 0.75) && near(scale.volume(at: 0.75), 1), "100% sits three quarters along a slider")
        var round = true
        for value in [0, 0.1, 0.5, 0.99, 1, 1.01, 1.5, 2] where !near(scale.volume(at: scale.place(of: value)), value) { round = false }
        check(round, "a volume and its place on the slider turn into each other and back")
        check(scale.volume(at: -1) == 0 && scale.volume(at: 5) == 2, "a place off the ends is the end")
        check(scale.snapped(at: 0.76) == 1 && scale.snapped(at: 0.735) == 1, "close to 100% the pointer is pulled to exactly 100%")
        check(scale.snapped(at: 0.6) == 0.8 && scale.snapped(at: 0.9) != 1, "elsewhere it is not pulled, and stops on whole percents")
        check(scale.lit(0, columns: 37) == 0 && scale.lit(0.01, columns: 37) == 1 && scale.lit(2, columns: 37) == 37, "no dot is lit only at silence, all only at the top")
        check(scale.lit(1, columns: 37) == scale.mark(columns: 37), "at 100% the lit dots end on the 100% mark")
        let plain = SliderScale(boost: false)
        check(plain.volume(at: 0.5) == 0.5 && plain.place(of: 3) == 1 && plain.mark(columns: 37) == nil, "the output's slider runs straight from 0 to 100% and has no mark")
        check(DSP.meter(1) == 1 && DSP.meter(0) == 0 && near(DSP.meter(Float(pow(10, -24.0 / 20))), 0.5, 0.001) && DSP.meter(0.001) == 0, "a meter runs from 48 dB under full to full")
    }

    // MARK: Whose sound

    private static func owner() {
        let check = SelfTest.check
        check(Owner.outermostApp(in: "/Applications/Browser.app/Contents/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper") == "/Applications/Browser.app", "a helper inside an app is found to be in that app")
        check(Owner.outermostApp(in: "/usr/bin/afplay") == nil && Owner.outermostApp(in: "/Applications/My.app.backup/tool") == nil, "a program outside any app is in none")

        // A made-up Mac: a browser with a helper, the shared web player answering to a mail app, a player
        // started from a terminal, and a system program on its own.
        let facts: [pid_t: ProcessFacts] = [
            10: ProcessFacts(name: "Browser", path: "/Applications/Browser.app/Contents/MacOS/Browser", responsible: 10, parent: 1),
            11: ProcessFacts(name: "Browser Helper", path: "/Applications/Browser.app/Contents/Frameworks/Browser Helper.app/Contents/MacOS/Browser Helper", responsible: 10, parent: 10),
            20: ProcessFacts(name: "Letters", path: "/Applications/Letters.app/Contents/MacOS/Letters", responsible: 20, parent: 1),
            21: ProcessFacts(name: "com.apple.WebKit.GPU", path: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU", responsible: 20, parent: 1),
            30: ProcessFacts(name: "Console", path: "/Applications/Utilities/Console.app/Contents/MacOS/Console", responsible: 30, parent: 1),
            31: ProcessFacts(name: "zsh", path: "/bin/zsh", responsible: nil, parent: 30),
            32: ProcessFacts(name: "afplay", path: "/usr/bin/afplay", responsible: nil, parent: 31),
            40: ProcessFacts(name: "systemsoundserverd", path: "/usr/sbin/systemsoundserverd", responsible: 40, parent: 1),
            50: ProcessFacts(name: "loop-a", path: "/usr/local/bin/loop-a", responsible: 51, parent: 51),
            51: ProcessFacts(name: "loop-b", path: "/usr/local/bin/loop-b", responsible: 50, parent: 50),
        ]
        var asked: [String] = []
        func app(_ path: String) -> AppIdentity? {
            asked.append(path)
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            return AppIdentity(key: "test." + name.lowercased(), name: name, path: path)
        }
        func who(_ pid: pid_t, _ bundleID: String = "") -> AppIdentity {
            Owner.identity(pid: pid, bundleID: bundleID, facts: { facts[$0] }, app: app)
        }
        check(who(10).name == "Browser" && who(11, "test.browser.helper") == who(10), "a browser's helper makes the browser's sound")
        check(who(21, "com.apple.WebKit.GPU").name == "Letters", "the shared web player makes the sound of the app it answers to")
        check(who(32).name == "Console" && who(32).path == "/Applications/Utilities/Console.app", "a player started from a terminal makes the terminal's sound")
        check(who(40, "systemsoundserverd").name == "System Sounds" && who(40, "systemsoundserverd").path == nil, "the program that plays alerts is called System Sounds")
        check(who(50, "").name == "loop-a" && who(50).key == "program:loop-a", "two programs that answer to each other do not go round for ever")
        check(who(99, "some.daemon").key == "some.daemon" && who(99).key == "process:99", "a process nothing is known about still gets a line of its own")
        let named = Owner.identity(pid: 60, bundleID: "", facts: { _ in ProcessFacts(name: "game_osx", path: "/Users/x/Library/Game.AppBundle/game_osx", responsible: nil, parent: 1) }, app: app, running: { _ in AppIdentity(key: "test.game", name: "Game", path: nil) })
        check(named.name == "Game", "an app whose folder does not end in .app goes by what macOS calls it")
    }

    // MARK: The work on each piece of sound

    /// Buffers of sound made by hand, as the audio system hands them over.
    private final class Buffers {
        let list: UnsafeMutableAudioBufferListPointer
        let channels: [Int]
        let frames: Int

        init(channels: [Int], frames: Int, room: Int? = nil) {
            self.channels = channels
            self.frames = room ?? frames
            list = AudioBufferList.allocate(maximumBuffers: channels.count)
            for (index, count) in channels.enumerated() {
                let data = UnsafeMutablePointer<Float>.allocate(capacity: self.frames * count)
                data.initialize(repeating: 9, count: self.frames * count)
                list[index] = AudioBuffer(mNumberChannels: UInt32(count), mDataByteSize: UInt32(self.frames * count * 4), mData: UnsafeMutableRawPointer(data))
            }
        }

        subscript(buffer: Int, frame: Int, channel: Int) -> Float {
            get { list[buffer].mData!.assumingMemoryBound(to: Float.self)[frame * channels[buffer] + channel] }
            set { list[buffer].mData!.assumingMemoryBound(to: Float.self)[frame * channels[buffer] + channel] = newValue }
        }

        deinit {
            for buffer in list { buffer.mData?.deallocate() }
            free(list.unsafeMutablePointer)
        }
    }

    private static func dsp() {
        let check = SelfTest.check
        check(DSP.softClip(0.5) == 0.5 && DSP.softClip(-0.75) == -0.75, "a sound under three quarters of full is not touched")
        var bound = true, rising = true
        var last: Float = 0
        for step in 0...400 {
            let x = Float(step) * 0.01
            let y = DSP.softClip(x)
            if y > 1 || y < last - 0.000001 { bound = false }
            if DSP.softClip(-x) != -y { rising = false }
            last = y
        }
        check(bound && rising, "a raised sound is bent over smoothly: never past full, never backwards, the same both ways")
        check(abs(DSP.softClip(0.7501) - 0.7501) < 0.0001, "the bend begins without a step")

        // Stereo in, stereo out, at half strength.
        let frames = 64
        let input = Buffers(channels: [2], frames: frames)
        for i in 0..<frames {
            input[0, i, 0] = 0.4
            input[0, i, 1] = -0.2
        }
        let line = Line()
        line.gain = 0.5
        line.settle()
        let out = Buffers(channels: [2], frames: frames)
        DSP.render(ins: input.list, outs: out.list, line: line.raw)
        var exact = true
        for i in 0..<frames where out[0, i, 0] != 0.2 || out[0, i, 1] != -0.1 { exact = false }
        check(exact, "at a steady half strength every sample comes out exactly halved, left to left and right to right")
        check(line.takePeak() == 0.4 && line.takePeak() == 0, "the meter hears the loudest sample before the gain, once")
        check(line.frames == frames, "the frames handled are counted")

        // A moved slider glides.
        line.gain = 0
        DSP.render(ins: input.list, outs: out.list, line: line.raw)
        var glide = true
        for i in 1..<frames where !(out[0, i, 0] < out[0, i - 1, 0] && out[0, i - 1, 0] - out[0, i, 0] < 0.01) { glide = false }
        check(glide && out[0, 0, 0] == 0.2 && out[0, frames - 1, 0] > 0, "a new strength is reached in even steps over the piece, with no jump")
        DSP.render(ins: input.list, outs: out.list, line: line.raw)
        check(out[0, 0, 0] == 0 && out[0, frames - 1, 1] == 0, "and held from the next piece on")

        // One channel out, and more than two.
        line.gain = 1
        line.settle()
        let mono = Buffers(channels: [1], frames: frames)
        DSP.render(ins: input.list, outs: mono.list, line: line.raw)
        check(abs(mono[0, 5, 0] - 0.1) < 0.000001, "an output with one channel gets left and right mixed")
        let four = Buffers(channels: [4], frames: frames)
        DSP.render(ins: input.list, outs: four.list, line: line.raw)
        check(four[0, 5, 0] == 0.4 && four[0, 5, 1] == -0.2 && four[0, 5, 2] == 0 && four[0, 5, 3] == 0, "an output with more channels gets left and right, and silence on the rest")
        let split = Buffers(channels: [1, 1, 1], frames: frames)
        DSP.render(ins: input.list, outs: split.list, line: line.raw)
        check(split[0, 5, 0] == 0.4 && split[1, 5, 0] == -0.2 && split[2, 5, 0] == 0, "channels handed over one buffer each are filled the same way")
        let apart = Buffers(channels: [1, 1], frames: frames)
        for i in 0..<frames {
            apart[0, i, 0] = 0.3
            apart[1, i, 0] = 0.6
        }
        DSP.render(ins: apart.list, outs: out.list, line: line.raw)
        check(out[0, 9, 0] == 0.3 && out[0, 9, 1] == 0.6, "a tap that hands left and right over apart is read the same way")
        let single = Buffers(channels: [1], frames: frames)
        for i in 0..<frames { single[0, i, 0] = 0.25 }
        DSP.render(ins: single.list, outs: out.list, line: line.raw)
        check(out[0, 9, 0] == 0.25 && out[0, 9, 1] == 0.25, "a one-channel tap plays on both sides")

        // Room for more than was handed over, nothing handed over, and only watching.
        let wide = Buffers(channels: [2], frames: frames, room: frames * 2)
        DSP.render(ins: input.list, outs: wide.list, line: line.raw)
        check(wide[0, frames - 1, 0] == 0.4 && wide[0, frames, 0] == 0 && wide[0, frames * 2 - 1, 1] == 0, "room past the end of the sound is filled with silence")
        DSP.render(ins: nil, outs: out.list, line: line.raw)
        check(out[0, 0, 0] == 0 && out[0, frames - 1, 1] == 0, "with nothing to play the output is silence, not what was there before")
        _ = line.takePeak()
        line.silent = true
        DSP.render(ins: input.list, outs: out.list, line: line.raw)
        check(out[0, 3, 0] == 0 && line.takePeak() == 0.4, "a line that only watches plays nothing and still hears the level")
        line.silent = false

        // Raised to the top with a full-scale sound.
        for i in 0..<frames {
            input[0, i, 0] = i % 2 == 0 ? 1 : -1
            input[0, i, 1] = 0.1
        }
        line.gain = 4
        line.settle()
        DSP.render(ins: input.list, outs: out.list, line: line.raw)
        var inside = true
        for i in 0..<frames where abs(out[0, i, 0]) > 1 { inside = false }
        check(inside && abs(out[0, 0, 0]) > 0.99 && abs(out[0, 3, 1] - 0.4) < 0.000001, "raised four times, a full sound stays inside full and a quiet one is simply four times louder")
        line.gain = 9
        check(line.gain == 4, "a line never takes a strength past four")
    }

    // MARK: Settings

    private static func settings() {
        let check = SelfTest.check
        let preferences = Preferences.shared
        check(AppSetting().isPlain && !AppSetting(volume: 0.99).isPlain && !AppSetting(muted: true).isPlain && !AppSetting(device: "x").isPlain, "a setting is plain only at 100%, unmuted, on the Mac's output")
        let kept = AppSetting(volume: 0.35, muted: true, device: "some-output")
        check(AppSetting(stored: kept.stored) == kept && AppSetting(stored: [:]) == AppSetting(), "a setting survives being written down and read back")
        check(AppSetting(volume: 7).volume == 2 && AppSetting(stored: ["volume": -3.0]).volume == 0, "a volume from a damaged file is held to the slider")
        preferences.set(kept, for: "test.kept")
        check(preferences.setting(for: "test.kept") == kept && preferences.setting(for: "test.never") == AppSetting(), "what was chosen for an app is kept under the app")
        let file = App.scratchHome!.appendingPathComponent("settings.plist")
        let written = (try? Data(contentsOf: file)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        check((written?["apps"] as? [String: Any])?["test.kept"] != nil, "and written to the settings file at once")
        preferences.set(AppSetting(), for: "test.kept")
        check(!preferences.rememberedApps.contains("test.kept"), "a plain setting is forgotten, not kept")
    }

    // MARK: What the mixer decides

    private static func makeMixer(_ scene: String) -> (Mixer, DemoBackend) {
        for key in Preferences.shared.rememberedApps { Preferences.shared.set(AppSetting(), for: key) }
        let demo = Demo.scene(scene)
        Demo.install(demo)
        let backend = DemoBackend(scene: demo)
        let mixer = Mixer(backend: backend)
        mixer.start()
        return (mixer, backend)
    }

    private static func mixer() {
        let check = SelfTest.check
        Permission.pretend(.granted)
        let (mixer, backend) = makeMixer("mix")
        let music = Demo.key("Music"), safari = Demo.key("Safari"), faceTime = Demo.key("FaceTime"), podcasts = Demo.key("Podcasts")
        check(mixer.rows.map(\.name) == ["FaceTime", "Music", "Podcasts", "Safari"], "apps are listed by name (\(mixer.rows.map(\.name).joined(separator: ", ")))")
        check(mixer.playingCount == 3 && mixer.row(podcasts)?.playing == false, "three are playing; one is listed for its setting alone")
        check(backend.plans[music] == nil, "an app left at 100% is not touched while the window is shut")
        check(backend.plans[safari]?.kind == .play && backend.plans[safari]?.outputUID == Demo.speakers.uid && backend.plans[safari]?.run == true, "a turned-down app is played back through the Mac's output")
        check(backend.plans[faceTime]?.kind == .play && backend.plans[faceTime]?.outputUID == Demo.headphones.uid, "an app with an output of its own is played through that one")
        check(backend.plans[podcasts]?.kind == .mute && backend.plans[podcasts]?.run == false, "a muted app is only silenced")
        check(mixer.line(for: safari)?.gain == Volume.gain(0.45) && mixer.line(for: podcasts)?.gain == 0 && mixer.line(for: music)?.gain == 1, "each line is told its strength")
        check(mixer.row(faceTime)?.device == Demo.headphones && mixer.row(faceTime)?.deviceMissing == false, "the line knows the output it is sent to")

        mixer.panelOpen = true
        check(backend.plans[music]?.kind == .meter, "with the window open, an untouched app that is playing is watched for its meter")
        check(near(mixer.level(for: music), DSP.meter(0.55)) && mixer.level(for: podcasts) == 0, "the meters read each app's level")
        mixer.panelOpen = false
        check(backend.plans[music] == nil, "and left alone again when the window shuts")

        // The hand on a slider.
        mixer.beginDrag(music)
        check(backend.plans[music]?.kind == .play, "taking hold of a slider at 100% readies the app to be played back")
        mixer.setVolume(0, for: music)
        check(backend.plans[music]?.kind == .play && mixer.line(for: music)?.gain == 0, "dragged down to nothing it is still played back, at no strength")
        mixer.setVolume(1, for: music)
        mixer.endDrag(music)
        check(backend.plans[music] == nil && Preferences.shared.setting(for: music).isPlain, "let go at 100% it is left alone and nothing is remembered")
        mixer.setVolume(0, for: music)
        check(backend.plans[music]?.kind == .mute, "left at nothing it is silenced")
        mixer.setMuted(false, for: music)
        check(mixer.row(music)?.setting == AppSetting(), "unmuting an app at nothing brings it back to 100%")
        mixer.setMuted(true, for: safari)
        check(backend.plans[safari]?.kind == .mute && mixer.row(safari)?.setting.volume == 0.45, "muting keeps where the slider stood")
        mixer.setVolume(0.6, for: safari)
        check(mixer.row(safari)?.setting == AppSetting(volume: 0.6) && backend.plans[safari]?.kind == .play, "moving a muted app's slider unmutes it")
        mixer.setVolume(5, for: safari)
        check(mixer.row(safari)?.setting.volume == 2, "a slider cannot be pushed past its end")
        mixer.reset(safari)
        check(mixer.row(safari)?.setting.isPlain == true && backend.plans[safari] == nil, "Back to 100% makes an app plain again")

        // Outputs.
        mixer.setDevice(Demo.display.uid, for: music)
        check(backend.plans[music]?.kind == .play && backend.plans[music]?.outputUID == Demo.display.uid, "sending an app to another output plays it back there, at 100% too")
        mixer.setDevice(Demo.speakers.uid, for: music)
        check(backend.plans[music] == nil && mixer.row(music)?.device == Demo.speakers, "an app sent to the output the Mac is on anyway needs nothing done")
        mixer.chooseOutput(Demo.headphones.uid)
        check(backend.chosenOutputs == [Demo.headphones.uid] && mixer.output == Demo.headphones, "choosing an output makes it the Mac's")
        check(backend.plans[music]?.kind == .play && backend.plans[music]?.outputUID == Demo.speakers.uid, "the app sent to the speakers now needs playing back there")
        check(backend.plans[faceTime]?.kind == .play && backend.plans[faceTime]?.outputUID == Demo.headphones.uid, "and one sent to the headphones still plays there")
        backend.change { $0.devices.removeAll { $0.uid == Demo.speakers.uid } }
        check(mixer.row(music)?.deviceMissing == true && mixer.row(music)?.device == nil && backend.plans[music] == nil, "an output that is unplugged leaves its app on the Mac's output, the choice kept")
        check(Preferences.shared.setting(for: music).device == Demo.speakers.uid, "the choice is still there for when it comes back")
        mixer.setDevice(nil, for: music)

        // The Mac's own volume.
        mixer.setMasterVolume(0.3)
        check(backend.snapshot.volume == 0.3 && mixer.snapshot.volume == 0.3, "the output's slider sets the Mac's volume")
        mixer.setMasterMuted(true)
        mixer.setMasterVolume(0.5)
        check(mixer.snapshot.muted == false, "moving it while the Mac is muted unmutes the Mac")

        // Apps come and go.
        backend.change { $0.apps.removeAll { $0.identity.key == faceTime } }
        check(mixer.row(faceTime) == nil && backend.plans[faceTime] == nil, "an app that quits loses its line and its engine")
        backend.change { $0.apps.append(Demo.app("TV", playing: false)) }
        check(mixer.row(Demo.key("TV")) == nil, "an app that has made no sound is not listed")
        backend.change { snapshot in
            snapshot.apps = snapshot.apps.map { app in
                var app = app
                if app.identity.key == Demo.key("TV") { app.playing = true }
                return app
            }
        }
        check(mixer.row(Demo.key("TV"))?.playing == true, "it is listed once it does")
        backend.change { snapshot in
            snapshot.apps = snapshot.apps.map { app in
                var app = app
                if app.identity.key == Demo.key("TV") { app.playing = false }
                return app
            }
        }
        check(mixer.row(Demo.key("TV"))?.playing == false, "and stays listed, quiet, when it stops")
        backend.change { $0.apps.append(Demo.app("FaceTime", playing: false)) }
        check(mixer.row(faceTime) != nil && backend.plans[faceTime]?.kind == .play && backend.plans[faceTime]?.run == false, "an app with a setting is ready as soon as it is running, before it plays")
        backend.change { $0.failures[safari] = "could not reach the output" }
        check(mixer.row(safari)?.problem == "could not reach the output", "what went wrong for an app is shown on its line")

        // Before macOS has been asked, and after a no.
        Permission.pretend(.unknown)
        mixer.reconcile()
        check(backend.plans.isEmpty && mixer.permission == .unknown, "nothing is listened to before macOS has been asked")
        mixer.setVolume(0.5, for: music)
        check(Permission.state == .granted, "changing a volume has macOS ask")
        try? Task.checkCancellation()
        Permission.pretend(.denied)
        mixer.reconcile()
        check(backend.plans.isEmpty && mixer.row(music)?.setting.volume == 0.5, "after a no, settings are kept and nothing is listened to")
        Permission.pretend(.granted)
        mixer.reconcile()
        check(backend.plans[music]?.kind == .play, "after a yes they take effect")

        let (fixed, fixedBackend) = makeMixer("fixed")
        fixed.setMasterVolume(0.4)
        check(fixedBackend.snapshot.volume == nil && fixed.output == Demo.display, "an output with no volume of its own is left as it is")
    }

    // MARK: The window

    private static func window() {
        let check = SelfTest.check
        Permission.pretend(.granted)
        let (mixer, backend) = makeMixer("mix")
        let view = PanelView(mixer: mixer)
        let panel = NSPanel(contentRect: CGRect(x: -20_000, y: -20_000, width: PanelView.width, height: view.fittingHeight), styleMask: [.borderless], backing: .buffered, defer: true)
        panel.contentView = view
        view.refresh()
        view.layoutSubtreeIfNeeded()
        let music = Demo.key("Music"), safari = Demo.key("Safari"), podcasts = Demo.key("Podcasts")

        check(view.rowViews.count == 4, "the window has a line for each listed app")
        let top = PanelView.headerHeight + RowView.height + 8
        check(view.fittingHeight == top + 4 * RowView.height + 8, "it is as tall as its lines need (\(Int(view.fittingHeight)) points)")
        check(PanelView.headline(playing: 3) == "3 PLAYING" && PanelView.headline(playing: 0) == "QUIET", "the display at the top counts what is playing")
        let output = PanelView.outputModel(mixer.snapshot, output: mixer.output)
        check(output.title == "Studio Speakers" && output.display == "62%" && output.sliderEnabled && !output.isApp, "the first line is the Mac's output and its volume")
        var muted = mixer.snapshot
        muted.muted = true
        check(PanelView.outputModel(muted, output: mixer.output).display == "MUTE", "a muted output says MUTE")
        var none = mixer.snapshot
        none.volume = nil
        let fixed = PanelView.outputModel(none, output: Demo.display)
        check(fixed.display == "FULL" && !fixed.sliderEnabled, "an output with no volume of its own says FULL and its slider is off")
        let words = [fixed.display, "MUTE", "0%", "100%", "200%"]
        check(words.allSatisfy { DotFont.columns($0) <= RowView.displayColumns }, "every word a line's display can show fits on it")

        let row = PanelView.model(for: mixer.row(Demo.key("FaceTime"))!)
        check(row.note == "→ Headphones" && row.routeLit && row.display == "140%", "a line says where its app is sent")
        var broken = mixer.row(safari)!
        broken.problem = "could not start"
        check(PanelView.model(for: broken).noteIsProblem && PanelView.model(for: broken).note == "could not start", "or what went wrong, in place of that")
        var away = mixer.row(safari)!
        away.deviceMissing = true
        check(PanelView.model(for: away).note == "→ not connected", "or that its output is not connected")

        // A slider.
        guard let line = view.rowViews[safari], let musicLine = view.rowViews[music], let quietLine = view.rowViews[podcasts] else {
            check(false, "the lines are there to be tried")
            return
        }
        let slider = line.slider
        let columns = slider.columns
        check(columns >= 30 && slider.frame.width >= CGFloat(columns) * DotSlider.pitch, "a slider is a row of \(columns) dots")
        check(slider.shown.lit == SliderScale().lit(0.45, columns: columns), "it is lit up to its app's volume")
        line.settle(1)
        check(slider.shown.meter == slider.shown.lit, "a full sound lights the meter as far as the volume goes")
        line.settle(0.5)
        check(slider.shown.meter == Int((0.5 * Double(slider.shown.lit)).rounded()), "half a sound lights half of that")
        line.meter(0, elapsed: 0.1)
        check(slider.level > 0.3 && slider.level < 0.5, "a meter falls at an even pace, not at once")
        line.meter(0.9, elapsed: 0.016)
        check(slider.level == 0.9, "and rises at once")
        quietLine.settle(1)
        check(quietLine.slider.shown.meter == 0, "a muted app shows no meter")
        check(slider.volume(atX: 0) == 0 && slider.volume(atX: 10_000) == 2, "the ends of a slider are silence and the top")
        let knee = CGFloat(SliderScale.knee) * CGFloat(columns - 1) * DotSlider.pitch + DotSlider.pitch / 2
        check(slider.volume(atX: knee + 2) == 1, "just beside 100% is 100%")
        slider.onBegin?()
        slider.onChange?(0.8)
        slider.onEnd?()
        check(mixer.row(safari)?.setting.volume == 0.8 && line.model.display == "80%", "moving a slider sets the app's volume and the display follows")
        slider.step(0.05)
        check(mixer.row(safari)?.setting.volume == 0.85, "a step up is five percent")
        musicLine.slider.onBegin?()
        check(backend.plans[music]?.kind == .play, "holding a slider readies its app")
        musicLine.slider.onEnd?()
        check(backend.plans[music] == nil, "letting go of it untouched lets the app be")

        // Buttons and menus.
        line.muteButton.action?()
        check(mixer.row(safari)?.setting.muted == true && line.model.display == "MUTE" && line.muteButton.isOn, "the speaker button mutes")
        line.muteButton.action?()
        check(mixer.row(safari)?.setting.muted == false, "and unmutes")
        let routes = view.routeMenu(for: safari)
        let titles = routes.items.map { $0.isSeparatorItem ? "-" : $0.title }
        check(titles == ["Safari plays through", "The Mac's output (Studio Speakers)", "-", "Studio Speakers", "Headphones", "Studio Display"], "the outputs menu of an app lists the Mac's output and every other (\(titles.joined(separator: " | ")))")
        check(routes.items[1].state == .on, "with the one in use ticked")
        if let headphones = routes.items.first(where: { $0.title == "Headphones" }), let action = headphones.action {
            NSApp.sendAction(action, to: headphones.target, from: headphones)
        }
        check(mixer.row(safari)?.setting.device == Demo.headphones.uid && line.model.note == "→ Headphones", "choosing one sends the app there")
        let menu = view.rowMenu(for: safari)
        check(menu.items.map(\.title).prefix(2) == ["Mute", "Back to 100%"] && menu.items[1].isEnabled, "a right click offers Mute and Back to 100%")
        if let action = menu.items[1].action { NSApp.sendAction(action, to: menu.items[1].target, from: menu.items[1]) }
        check(mixer.row(safari)?.setting.isPlain == true, "Back to 100% clears everything chosen for the app")
        let outputs = view.outputMenu()
        check(outputs.items.map(\.title) == ["Play through", "Studio Speakers", "Headphones", "Studio Display"] && outputs.items[1].state == .on, "the output's menu lists the outputs, the Mac's ticked")

        // Many apps, none, and the card.
        let (many, _) = makeMixer("many")
        let tall = PanelView(mixer: many)
        tall.refresh()
        check(many.rows.count == 10 && tall.fittingHeight == top + CGFloat(PanelView.mostRows) * RowView.height + 8, "more than \(PanelView.mostRows) apps scroll in a window \(PanelView.mostRows) lines tall")
        let (nothing, _) = makeMixer("empty")
        let bare = PanelView(mixer: nothing)
        bare.refresh()
        check(bare.rowViews.isEmpty && bare.fittingHeight == top + EmptyView.height + 8, "with nothing playing the window says so")
        check(PanelView.noticeWords(.granted) == nil && PanelView.noticeWords(.unavailable) == nil, "nothing needs explaining once macOS has said yes")
        check(PanelView.noticeWords(.unknown)?.button == "Continue" && PanelView.noticeWords(.denied)?.button == "Open System Settings", "before that a card says what macOS will ask, and after a no where to change it")
        Permission.pretend(.unknown)
        nothing.reconcile()
        check(bare.fittingHeight > top + EmptyView.height + 8 + 60, "the card makes the window taller")
        Permission.pretend(.granted)

        // Where the window goes, and the rest.
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: PanelView.width, height: 300)
        let under = PanelController.frame(size: size, anchor: CGRect(x: 700, y: 875, width: 30, height: 25), screen: screen)
        check(under.midX == 715 && under.maxY == 869, "the window hangs centred under the menu bar item")
        let edge = PanelController.frame(size: size, anchor: CGRect(x: 1420, y: 875, width: 30, height: 25), screen: screen)
        check(edge.maxX == 1432, "and stays on the screen near its edge")
        // The menu bar item shows the window and puts it away.
        let controller = PanelController(mixer: mixer)
        controller.toggle(under: nil, at: 100)
        check(controller.isOpen && mixer.panelOpen, "a click on the menu bar item shows the window")
        controller.toggle(under: nil, at: 101)
        check(!controller.isOpen && !mixer.panelOpen, "a second click puts it away")
        controller.toggle(under: nil, at: 102)
        controller.clickedOutside(at: 103)
        check(!controller.isOpen, "a click anywhere else puts it away")
        controller.toggle(under: nil, at: 104)
        check(controller.isOpen, "and the next click on the item shows it again")
        // macOS may count a click on the item as a click outside first, and only then tell the item.
        controller.clickedOutside(at: 105)
        controller.toggle(under: nil, at: 105.004)
        check(!controller.isOpen, "a click on the item that macOS also counted as a click outside still puts the window away, and does not open it again")
        controller.toggle(under: nil, at: 105.9)
        check(controller.isOpen, "the click after that shows it")
        controller.close()
        let icon = StatusItemController.icon()
        check(icon.isTemplate && icon.size == NSSize(width: 18, height: 18), "the menu bar item's picture is a template 18 points square")
        let before = LoginItem.requests
        let titlesOfMenu = AppMenu.build().items.map { $0.isSeparatorItem ? "-" : $0.title }
        check(titlesOfMenu == ["Open at Login", "Colour", "-", "Check for Updates…", "Look for Updates Daily", "-", "About Dotmix", "Quit Dotmix"], "the menu offers Open at Login, Colour, updates, About and Quit (\(titlesOfMenu.joined(separator: " | ")))")
        check(LoginItem.requests == before, "looking at the menu changes nothing about opening at login")
        check(Capture.image(of: view) != nil, "the window can be drawn into a picture")
        _ = panel
    }
}
