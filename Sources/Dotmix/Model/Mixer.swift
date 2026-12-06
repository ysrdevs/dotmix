import AppKit
import CoreAudio

extension Notification.Name {
    /// The rows, the output or the permission changed.
    static let mixChanged = Notification.Name("DotmixMixChanged")
    /// The accent changed.
    static let lookChanged = Notification.Name("DotmixLookChanged")
}

/// One line of the window: an app, what the user chose for it, and how it is doing.
struct MixRow: Equatable, Identifiable {
    let id: String
    var name: String
    /// The app's bundle, for its icon.
    var path: String?
    var playing: Bool
    var setting: AppSetting
    /// The output chosen for this app when it is there to be used, else nil.
    var device: OutputDevice?
    /// The chosen output is not connected just now, so the app plays through the Mac's own.
    var deviceMissing = false
    var problem: String?
}

/// The one place that decides what every app's sound should be doing.
///
/// It listens to the Mac (which apps make sound, which outputs exist), joins that with what the user chose, and
/// tells the backend which engines should exist. Windows never talk to the audio system; they ask here.
@MainActor
final class Mixer {
    static let shared = Mixer(backend: Mixer.makeBackend())

    let backend: Backend
    private(set) var snapshot = Snapshot()
    private(set) var rows: [MixRow] = []
    private(set) var permission = Permission.State.unknown
    /// Apps shown because they made sound since the app started, by key.
    private var heard = Set<String>()
    private var lines: [String: Line] = [:]
    private var dragging = Set<String>()
    private var asking = false
    private let preferences = Preferences.shared

    /// The window is open, so apps that are playing get a meter.
    var panelOpen = false {
        didSet { if panelOpen != oldValue { reconcile() } }
    }

    init(backend: Backend) {
        self.backend = backend
    }

    /// Debug: a scratch home shows the made-up apps of DOTMIX_DEMO; `--real-sound` (for the sound check) keeps
    /// the Mac's own.
    private static func makeBackend() -> Backend {
        if App.scratchHome != nil, !CommandLine.arguments.contains("--real-sound") {
            let scene = Demo.scene(App.environment["DOTMIX_DEMO"] ?? "mix")
            Demo.install(scene)
            return DemoBackend(scene: scene)
        }
        return SystemBackend()
    }

    func start() {
        backend.changed = { [weak self] snapshot in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.snapshot = snapshot
                self.reconcile()
            }
        }
        backend.start()
    }

    // MARK: What the window asks

    var playingCount: Int { rows.filter(\.playing).count }

    var output: OutputDevice? { snapshot.devices.first { $0.uid == snapshot.defaultUID } }

    func row(_ key: String) -> MixRow? { rows.first { $0.id == key } }

    /// How far an app's meter reaches right now, from 0 to 1.
    func level(for key: String) -> Double {
        if let made = backend.level(for: key) { return DSP.meter(made) }
        guard let line = lines[key] else { return 0 }
        return DSP.meter(line.takePeak())
    }

    // MARK: What the user does

    func setVolume(_ volume: Double, for key: String) {
        var setting = preferences.setting(for: key)
        setting.volume = min(max(volume, 0), Volume.most)
        // Moving the slider of a muted app is asking to hear it.
        if volume > 0 { setting.muted = false }
        change(setting, for: key)
    }

    func setMuted(_ muted: Bool, for key: String) {
        var setting = preferences.setting(for: key)
        setting.muted = muted
        if !muted, setting.volume == 0 { setting.volume = 1 }
        change(setting, for: key)
    }

    /// Sends an app to an output of its own, or back to the Mac's (nil).
    func setDevice(_ uid: String?, for key: String) {
        var setting = preferences.setting(for: key)
        setting.device = uid
        change(setting, for: key)
    }

    func reset(_ key: String) {
        change(AppSetting(), for: key)
    }

    /// A slider is held: the app's engine is kept as it is until it is let go, so that passing through 100% or
    /// silence on the way does not take it down and put it up again.
    func beginDrag(_ key: String) {
        dragging.insert(key)
        reconcile()
    }

    func endDrag(_ key: String) {
        dragging.remove(key)
        reconcile()
    }

    private func change(_ setting: AppSetting, for key: String) {
        preferences.set(setting, for: key)
        if permission == .unknown, !setting.isPlain { askPermission() }
        reconcile()
    }

    func setMasterVolume(_ volume: Double) {
        backend.setVolume(Float(volume))
        if snapshot.muted, volume > 0 { backend.setMuted(false) }
    }

    func setMasterMuted(_ muted: Bool) {
        backend.setMuted(muted)
    }

    func chooseOutput(_ uid: String) {
        backend.setDefaultOutput(uid: uid)
    }

    /// Has macOS ask whether Dotmix may take in other apps' sound.
    func askPermission() {
        guard !asking else { return }
        asking = true
        Permission.request { [weak self] _ in
            MainActor.assumeIsolated {
                self?.asking = false
                self?.reconcile()
            }
        }
    }

    // MARK: Deciding

    /// What each listed app's sound should be doing, from the Mac's state and the user's choices.
    static func plans(rows: [MixRow], apps: [SoundApp], defaultUID: String?, panelOpen: Bool, dragging: Set<String>) -> [String: Engine.Plan] {
        var plans: [String: Engine.Plan] = [:]
        guard let defaultUID else { return plans }
        let byKey = Dictionary(apps.map { ($0.identity.key, $0) }, uniquingKeysWith: { first, _ in first })
        for row in rows {
            guard let app = byKey[row.id], !app.processes.isEmpty else { continue }
            let setting = row.setting
            let held = dragging.contains(row.id)
            let routed = row.device != nil && row.device?.uid != defaultUID
            let kind: Engine.Kind
            if (setting.muted || setting.volume == 0) && !held {
                kind = .mute
            } else if setting.volume != 1 || setting.muted || routed || held {
                kind = .play
            } else if panelOpen && app.playing {
                kind = .meter
            } else {
                continue
            }
            plans[row.id] = Engine.Plan(kind: kind, processes: app.processes, outputUID: row.device?.uid ?? defaultUID, run: app.playing)
        }
        return plans
    }

    /// Which apps get a line in the window: those that made sound since the app started and those with a
    /// setting of their own, while they are running. In the order of their names.
    static func listed(apps: [SoundApp], heard: Set<String>, setting: (String) -> AppSetting, devices: [OutputDevice], failures: [String: String]) -> [MixRow] {
        apps.filter { heard.contains($0.identity.key) || !setting($0.identity.key).isPlain }
            .map { app -> MixRow in
                let chosen = setting(app.identity.key)
                let device = chosen.device.flatMap { uid in devices.first { $0.uid == uid } }
                return MixRow(id: app.identity.key, name: app.identity.name, path: app.identity.path, playing: app.playing, setting: chosen,
                              device: device, deviceMissing: chosen.device != nil && device == nil, problem: failures[app.identity.key])
            }
            .sorted { a, b in
                let order = a.name.localizedCaseInsensitiveCompare(b.name)
                return order == .orderedSame ? a.id < b.id : order == .orderedAscending
            }
    }

    func reconcile() {
        permission = Permission.state
        let present = Set(snapshot.apps.map(\.identity.key))
        for app in snapshot.apps where app.playing { heard.insert(app.identity.key) }
        heard.formIntersection(present)
        dragging.formIntersection(present)
        rows = Self.listed(apps: snapshot.apps, heard: heard, setting: preferences.setting(for:), devices: snapshot.devices, failures: snapshot.failures)

        var plans: [String: Engine.Plan] = [:]
        if permission == .granted || permission == .unavailable {
            plans = Self.plans(rows: rows, apps: snapshot.apps, defaultUID: snapshot.defaultUID, panelOpen: panelOpen, dragging: dragging)
        }
        for row in rows {
            let line = lines[row.id] ?? Line()
            lines[row.id] = line
            line.gain = row.setting.muted ? 0 : Volume.gain(row.setting.volume)
        }
        backend.apply(plans, lines: lines)
        NotificationCenter.default.post(name: .mixChanged, object: nil)
    }

    /// For checks: the line made for an app.
    func line(for key: String) -> Line? { lines[key] }
}
