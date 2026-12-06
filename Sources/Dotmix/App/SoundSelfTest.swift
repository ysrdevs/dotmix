import AppKit
import CoreAudio

/// Checks of the real thing: an app's sound taken in, silenced and played back by the same engine the app uses.
///
///     open -n -W --env DOTMIX_HOME=<scratch> --stdout <log> --stderr <log> Dotmix.app --args --self-test sound --real-sound
///
/// It only ever listens to players it starts itself (a quiet tone it writes into the scratch home) and to its
/// own output. It changes nothing about the Mac's sound: not the output, not the volume. It is heard, on
/// whatever the Mac is playing through, for about fifteen seconds. The first time ever, macOS asks whether
/// Dotmix may record the computer's audio; the check waits for the answer.
@MainActor
enum SoundSelfTest {
    static func run() async -> Int {
        guard CommandLine.arguments.contains("--real-sound") else {
            print("This check plays a quiet tone and takes in real sound. Add --real-sound to run it.")
            return 1
        }
        let results = await withCheckedContinuation { (done: CheckedContinuation<[(Bool, String)], Never>) in
            DispatchQueue(label: "com.ysr.dotmix.soundtest").async {
                let trial = SoundTrial()
                trial.run()
                trial.cleanUp()
                done.resume(returning: trial.results)
            }
        }
        for (ok, what) in results { SelfTest.check(ok, what) }
        return SelfTest.finish()
    }
}

/// One run of the sound check. Lives on a queue of its own, where waiting does no harm.
private final class SoundTrial {
    private(set) var results: [(Bool, String)] = []
    private let home = App.scratchHome ?? FileManager.default.temporaryDirectory
    private var players: [Process] = []
    private var engines: [Engine] = []
    /// How strong the tone is in its file: what a tap should read as its loudest sample.
    private let level: Float = 0.1

    private func note(_ words: String) {
        print("note " + words)
        fflush(stdout)
    }

    private func check(_ ok: Bool, _ what: String) {
        results.append((ok, what))
        note((ok ? "passed: " : "FAILED: ") + what)
    }

    private func near(_ value: Float, _ wanted: Float, within part: Float = 0.12) -> Bool {
        abs(value - wanted) <= wanted * part
    }

    private func milliseconds(_ body: () -> Void) -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        body()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    }

    private func wait(_ seconds: Double) { usleep(useconds_t(seconds * 1_000_000)) }

    /// The loudest sample a line takes in over a stretch of time.
    private func peak(_ line: Line, over seconds: Double) -> Float {
        _ = line.takePeak()
        wait(seconds)
        return line.takePeak()
    }

    // MARK: A player of its own

    private func writeTone(_ name: String, hertz: Double, seconds: Double) -> URL {
        let rate = 48_000
        let frames = Int(seconds * Double(rate))
        var sound = Data(capacity: frames * 4)
        for frame in 0..<frames {
            // In and out over a fiftieth of a second, so it does not click.
            let fade = min(1, Double(frame) / 960, Double(frames - frame) / 960)
            let sample = Int16((sin(2 * Double.pi * hertz * Double(frame) / Double(rate)) * Double(level) * fade * 32767).rounded())
            withUnsafeBytes(of: sample.littleEndian) { bytes in
                sound.append(contentsOf: bytes)
                sound.append(contentsOf: bytes)
            }
        }
        var file = Data()
        func put(_ text: String) { file.append(text.data(using: .ascii)!) }
        func put32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { file.append(contentsOf: $0) } }
        func put16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { file.append(contentsOf: $0) } }
        put("RIFF"); put32(36 + sound.count); put("WAVE")
        put("fmt "); put32(16); put16(1); put16(2); put32(rate); put32(rate * 4); put16(4); put16(16)
        put("data"); put32(sound.count)
        file.append(sound)
        let url = home.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? file.write(to: url)
        return url
    }

    /// Starts a player on a file and waits until the audio system says it has sound going out.
    private func startPlayer(_ file: URL) -> (process: Process, object: AudioObjectID)? {
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [file.path]
        do { try player.run() } catch { return nil }
        players.append(player)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, player.isRunning {
            if let object = ProcessList.object(for: player.processIdentifier) {
                let playing: UInt32 = HAL.value(object, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
                if playing != 0 { return (player, object) }
            }
            wait(0.02)
        }
        return nil
    }

    private func stop(_ player: Process) {
        if player.isRunning { player.terminate() }
        player.waitUntilExit()
    }

    // MARK: Engines

    private func engine(_ key: String, _ kind: Engine.Kind, _ processes: [AudioObjectID], output: String, run: Bool = true) -> Engine {
        let engine = Engine(key: key, plan: Engine.Plan(kind: kind, processes: processes, outputUID: output, run: run), line: Line())
        engines.append(engine)
        return engine
    }

    /// Builds an engine, waiting while macOS has its question on the screen.
    private func buildWaiting(_ engine: Engine) -> Bool {
        let deadline = Date().addingTimeInterval(180)
        var told = false
        while true {
            if engine.build() { return true }
            engine.tearDown()
            guard Permission.state == .unknown, Date() < deadline else { return false }
            if !told {
                note("waiting for macOS's question about Dotmix to be answered (\(engine.failure ?? "no reason given"))")
                told = true
            }
            wait(2)
        }
    }

    /// The lines of the power report that are about sound.
    private func soundAssertions() -> [String] {
        let report = Process()
        report.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        report.arguments = ["-g", "assertions"]
        let pipe = Pipe()
        report.standardOutput = pipe
        report.standardError = FileHandle.nullDevice
        do { try report.run() } catch { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        report.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            .filter { $0.localizedCaseInsensitiveContains("audio") && $0.contains("pid") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    func cleanUp() {
        engines.forEach { $0.tearDown() }
        engines.removeAll()
        players.forEach(stop)
        players.removeAll()
    }

    // MARK: The run

    func run() {
        note("allowed to take in sound: \(Permission.state.rawValue)")
        guard Permission.state != .denied else {
            check(false, "Dotmix is switched off under Screen & System Audio Recording, so nothing can be tried")
            return
        }
        guard let output = Devices.outputs().first(where: { $0.id == Devices.defaultOutput() }) else {
            check(false, "the Mac has an output to play through")
            return
        }
        note("playing through: \(output.name)")
        let quiet = soundAssertions()

        let tone = writeTone("tone.wav", hertz: 330, seconds: 40)
        let second = writeTone("second.wav", hertz: 495, seconds: 40)
        guard let player = startPlayer(tone) else {
            check(false, "the check's own player starts and the audio system sees it")
            return
        }
        check(true, "the check's own player starts and the audio system sees it")

        // 1. Watching only: the tone stays as it is.
        let meter = engine("check-meter", .meter, [player.object], output: output.uid)
        var built = false
        let buildTime = milliseconds { built = self.buildWaiting(meter) }
        check(built, "a watching engine starts (\(Int(buildTime)) ms\(meter.failure.map { ", " + $0 } ?? ""))")
        guard built else { return }
        if let facts = meter.deviceFacts { note("the engine handles \(facts.frames) frames at a time at \(Int(facts.rate)) Hz") }
        let framesBefore = meter.line.frames
        let watched = peak(meter.line, over: 1.2)
        check(meter.line.frames > framesBefore, "its sound thread is running")
        check(near(watched, level), "it reads the tone at the strength it was made (\(watched) for \(level))")
        meter.tearDown()

        // 2. Played back at half, at double and at nothing, measured on what Dotmix itself sends out.
        let play = engine("check-play", .play, [player.object], output: output.uid)
        play.line.gain = 0.5
        var played = false
        let playTime = milliseconds { played = play.build() }
        check(played, "a playing engine starts (\(Int(playTime)) ms\(play.failure.map { ", " + $0 } ?? ""))")
        guard played else { return }
        wait(0.3)
        guard let me = ProcessList.object(for: getpid()) else {
            check(false, "the audio system knows Dotmix once it plays")
            return
        }
        let own = engine("check-own", .meter, [me], output: output.uid)
        check(own.build(), "Dotmix's own output can be watched\(own.failure.map { " (" + $0 + ")" } ?? "")")
        wait(0.3)
        let taken = peak(play.line, over: 0.2)
        check(near(taken, level), "the silenced tone is still taken in whole (\(taken))")
        let half = peak(own.line, over: 1.0)
        check(near(half, level * 0.5), "at half strength Dotmix sends out half (\(half) for \(level * 0.5))")
        play.line.gain = 2
        wait(0.2)
        let double = peak(own.line, over: 1.0)
        check(near(double, level * 2), "at double, double (\(double) for \(level * 2))")
        play.line.gain = 0
        wait(0.2)
        let nothing = peak(own.line, over: 1.0)
        check(nothing < 0.0005, "at nothing, nothing (\(nothing))")

        // 3. Another process joins the same app without the engine being made again.
        play.line.gain = 0.5
        if let extra = startPlayer(second) {
            wait(0.6)
            let joined = play.setProcesses([player.object, extra.object])
            check(joined, "a second process is added to a running engine")
            if joined {
                let both = peak(play.line, over: 1.2)
                check(both > level * 1.5, "and both are then taken in together (\(both))")
            }
            stop(extra.process)
            wait(0.2)
            let back = play.setProcesses([player.object])
            check(back, "and taken out again when it is gone")
        } else {
            check(false, "a second player starts")
        }
        own.tearDown()
        play.tearDown()

        // 4. Silenced with nothing played back: no device is made, no work is done.
        let mute = engine("check-mute", .mute, [player.object], output: output.uid)
        check(mute.build() && mute.deviceFacts == nil && !mute.started, "a muting engine needs no device and does no work")
        note("listen: silence now for a second and a half")
        wait(1.5)
        mute.tearDown()
        note("listen: the tone is back at its own volume")
        wait(1.0)

        // 5. Ready but not reading, then started: how much of a sound's start goes missing.
        let ready = engine("check-ready", .play, [player.object], output: output.uid, run: false)
        ready.line.gain = 0.5
        check(ready.build() && !ready.started, "an engine can be made ready without reading")
        wait(0.5)
        check(ready.line.frames == 0, "ready, it does no work")
        var first = 0.0
        let startTime = milliseconds {
            ready.setRunning(true)
            let begun = DispatchTime.now().uptimeNanoseconds
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                if ready.line.frames > 0, ready.line.takePeak() > 0.01 { break }
                usleep(500)
            }
            first = Double(DispatchTime.now().uptimeNanoseconds - begun) / 1_000_000
        }
        check(ready.started && first < 2_900, "started, sound comes through (\(Int(startTime)) ms from the word to the first sound)")
        wait(1.0)
        ready.tearDown()
        stop(player.process)
        players.removeAll()
        wait(0.8)

        // 6. What keeps the Mac awake. Dotmix watching itself: there is nothing else left to watch.
        let before = soundAssertions()
        let idle = engine("check-idle", .meter, [me], output: output.uid, run: false)
        if idle.build() {
            wait(1.0)
            let armed = soundAssertions()
            check(armed.count <= before.count, "an engine that is ready but not reading keeps the Mac from nothing (\(before.count) before, \(armed.count) ready)")
            idle.setRunning(true)
            wait(1.5)
            let reading = soundAssertions()
            note("power report lines about sound: \(quiet.count) at the start, \(before.count) with nothing playing, \(armed.count) ready, \(reading.count) reading")
            reading.filter { !before.contains($0) }.forEach { note("  while reading: \($0)") }
        } else {
            check(false, "an idle engine can be made (\(idle.failure ?? ""))")
        }
        idle.tearDown()

        // 7. Nothing left behind.
        wait(0.3)
        let left = HAL.objects(HAL.system, kAudioHardwarePropertyDevices).compactMap { HAL.string($0, kAudioObjectPropertyName) }.filter { $0.hasPrefix(Engine.devicePrefix) }
        check(left.isEmpty, "every device made here is gone again\(left.isEmpty ? "" : " (" + left.joined(separator: ", ") + ")")")
        let now = Devices.outputs().first(where: { $0.id == Devices.defaultOutput() })
        check(now?.uid == output.uid, "the Mac still plays through \(output.name)\(now?.uid == output.uid ? "" : " (it is on \(now?.name ?? "nothing") now; this check never sets it, so something else did, such as headphones connecting)")")
    }
}
