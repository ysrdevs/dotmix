import AppKit
import CoreAudio
import AudioToolbox

/// An app as the audio system has it: every process of it that touches sound.
struct SoundApp: Equatable {
    var identity: AppIdentity
    var processes: [AudioObjectID]
    var playing: Bool
}

/// Everything the window shows that comes from the Mac and not from the user's settings.
struct Snapshot: Equatable {
    var apps: [SoundApp] = []
    var devices: [OutputDevice] = []
    /// The output the Mac plays through.
    var defaultUID: String?
    /// That output's own volume, or nil when it has none that can be set.
    var volume: Float?
    var muted = false
    var canMute = false
    /// What went wrong for an app, in words, by the app's key.
    var failures: [String: String] = [:]
}

/// Where the mixer gets the Mac's sound from: the Mac itself, or made-up apps for pictures and checks.
protocol Backend: AnyObject {
    /// Hears every new snapshot, on the main thread.
    var changed: ((Snapshot) -> Void)? { get set }
    func start()
    /// Brings the engines to what is wanted: one per key, none for keys left out.
    func apply(_ plans: [String: Engine.Plan], lines: [String: Line])
    func setVolume(_ volume: Float)
    func setMuted(_ muted: Bool)
    func setDefaultOutput(uid: String)
    /// A made-up peak for an app, or nil when the real one in its line is to be used.
    func level(for key: String) -> Float?
    /// Takes every engine down and makes them again: after the Mac wakes, when devices may have changed under them.
    func rebuild()
    func shutDown()
}

/// The Mac's own sound.
final class SystemBackend: Backend {
    var changed: ((Snapshot) -> Void)?

    /// Everything that talks to the audio system happens here, one thing at a time, off the main thread:
    /// starting an engine can take a moment.
    let queue = DispatchQueue(label: "com.ysr.dotmix.audio", qos: .userInitiated)

    private var engines: [String: Engine] = [:]
    private var failures: [String: String] = [:]
    private var fixed: [HAL.Listener] = []
    private var processListeners: [AudioObjectID: HAL.Listener] = [:]
    private var identities: [AudioObjectID: AppIdentity] = [:]
    private var deviceListeners: [HAL.Listener] = []
    private var listenedDevice = AudioObjectID(kAudioObjectUnknown)
    private var pending = false

    func start() {
        queue.async { [self] in
            for selector in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
                fixed.append(HAL.Listener(HAL.system, selector, on: queue) { [weak self] in self?.schedule() })
            }
            refresh()
        }
    }

    /// Several things usually change at once (a device arrives, the default moves, processes restart), so a
    /// change is answered a moment later with one reading of everything.
    private func schedule() {
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.pending = false
            self?.refresh()
        }
    }

    private func refresh() {
        let processes = ProcessList.read()
        let present = Set(processes.map(\.object))
        for process in processes where processListeners[process.object] == nil {
            processListeners[process.object] = HAL.Listener(process.object, kAudioProcessPropertyIsRunningOutput, on: queue) { [weak self] in self?.schedule() }
        }
        for object in processListeners.keys where !present.contains(object) {
            processListeners[object]?.stop()
            processListeners[object] = nil
            identities[object] = nil
        }

        var order: [String] = []
        var apps: [String: SoundApp] = [:]
        let me = getpid()
        for process in processes where process.pid != me {
            let identity = identities[process.object] ?? SystemFacts.identity(of: process)
            identities[process.object] = identity
            guard identity.key != App.bundleID else { continue }
            if apps[identity.key] == nil {
                order.append(identity.key)
                apps[identity.key] = SoundApp(identity: identity, processes: [], playing: false)
            }
            apps[identity.key]!.processes.append(process.object)
            if process.playing { apps[identity.key]!.playing = true }
        }

        var snapshot = Snapshot()
        snapshot.apps = order.compactMap { apps[$0] }.map { app in
            var app = app
            app.processes.sort()
            return app
        }
        snapshot.devices = Devices.outputs()
        let output = Devices.defaultOutput()
        if let output {
            snapshot.defaultUID = HAL.string(output, kAudioDevicePropertyDeviceUID)
            snapshot.volume = Devices.volume(of: output)
            snapshot.muted = Devices.muted(output)
            snapshot.canMute = Devices.canMute(output)
        }
        if output != listenedDevice {
            deviceListeners.forEach { $0.stop() }
            deviceListeners = []
            listenedDevice = output ?? AudioObjectID(kAudioObjectUnknown)
            if let output {
                for selector in [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyMute] {
                    deviceListeners.append(HAL.Listener(output, selector, kAudioObjectPropertyScopeOutput, on: queue) { [weak self] in self?.schedule() })
                }
            }
        }
        snapshot.failures = failures
        DispatchQueue.main.async { [weak self] in self?.changed?(snapshot) }
    }

    func apply(_ plans: [String: Engine.Plan], lines: [String: Line]) {
        queue.async { [self] in
            let before = failures
            for (key, engine) in engines where plans[key] == nil {
                engine.tearDown()
                engines[key] = nil
                failures[key] = nil
            }
            for (key, plan) in plans {
                if let engine = engines[key] {
                    let old = engine.plan
                    if old == plan { continue }
                    if engine.failure == nil, old.kind == plan.kind, old.outputUID == plan.outputUID,
                       old.processes == plan.processes || engine.setProcesses(plan.processes) {
                        if engine.plan.run != plan.run { engine.setRunning(plan.run) }
                        if engine.failure == nil { continue }
                    }
                    engine.tearDown()
                }
                guard let line = lines[key] else { continue }
                let engine = Engine(key: key, plan: plan, line: line)
                // An engine that could not be made is taken down again, so the app is never left silenced with
                // nothing playing in its place. It is kept as a note that this plan was tried.
                if !engine.build() { engine.tearDown() }
                engines[key] = engine
                failures[key] = engine.failure
            }
            if failures != before { schedule() }
        }
    }

    func setVolume(_ volume: Float) {
        queue.async { if let output = Devices.defaultOutput() { Devices.setVolume(volume, of: output) } }
    }

    func setMuted(_ muted: Bool) {
        queue.async { if let output = Devices.defaultOutput() { Devices.setMuted(muted, of: output) } }
    }

    func setDefaultOutput(uid: String) {
        queue.async {
            if let device = Devices.outputs().first(where: { $0.uid == uid }) { Devices.setDefaultOutput(device.id) }
        }
    }

    func level(for key: String) -> Float? { nil }

    func rebuild() {
        queue.async { [self] in
            engines.values.forEach { $0.tearDown() }
            engines = [:]
            failures = [:]
            schedule()
        }
    }

    func shutDown() {
        queue.sync {
            engines.values.forEach { $0.tearDown() }
            engines = [:]
        }
    }

    /// For checks: what an engine made for a key is doing.
    func engineState(_ key: String) -> (started: Bool, failure: String?, frames: UInt32)? {
        queue.sync {
            guard let engine = engines[key] else { return nil }
            return (engine.started, engine.failure, engine.deviceFacts?.frames ?? 0)
        }
    }
}

/// Made-up apps and outputs: what pictures and checks see in place of the Mac's sound. Nothing here touches
/// the audio system.
final class DemoBackend: Backend {
    var changed: ((Snapshot) -> Void)?
    private(set) var snapshot = Snapshot()
    private var levels: [String: Float] = [:]
    /// What was last asked for, so a check can read it back.
    private(set) var plans: [String: Engine.Plan] = [:]
    private(set) var chosenOutputs: [String] = []

    init(scene: Demo.Scene) {
        snapshot = scene.snapshot
        levels = scene.levels
    }

    func start() { changed?(snapshot) }

    func apply(_ plans: [String: Engine.Plan], lines: [String: Line]) { self.plans = plans }

    func setVolume(_ volume: Float) {
        guard snapshot.volume != nil else { return }
        snapshot.volume = min(max(volume, 0), 1)
        changed?(snapshot)
    }

    func setMuted(_ muted: Bool) {
        snapshot.muted = muted
        changed?(snapshot)
    }

    func setDefaultOutput(uid: String) {
        guard snapshot.devices.contains(where: { $0.uid == uid }) else { return }
        chosenOutputs.append(uid)
        snapshot.defaultUID = uid
        changed?(snapshot)
    }

    func level(for key: String) -> Float? { levels[key] ?? 0 }

    func rebuild() { changed?(snapshot) }
    func shutDown() {}

    /// For checks: the made-up Mac changes under the mixer.
    func change(_ body: (inout Snapshot) -> Void) {
        body(&snapshot)
        changed?(snapshot)
    }
}
