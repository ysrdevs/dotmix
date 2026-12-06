import AppKit

/// Where the app keeps what it must remember, and what it is called.
enum App {
    static let name = "Dotmix"
    static let bundleID = "com.ysr.dotmix"
    /// Where the app's code and releases are, as owner/name on GitHub.
    static let repository = "ysrdevs/dotmix"

    static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    static let environment = ProcessInfo.processInfo.environment

    /// Debug: DOTMIX_HOME=<folder> keeps a run's settings in that folder, away from the real ones, shows made-up
    /// apps in place of the Mac's own sound, and keeps every window far off screen. Every automated run sets it.
    static let scratchHome: URL? = environment["DOTMIX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }

    /// A folder of the app's own, for files it must keep: the scratch home in a test run.
    static let home: URL = {
        let folder = scratchHome ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()
}

/// Settings as keys and values: the user's defaults, or a file in the scratch folder for a test run.
final class SettingsStore {
    private let defaults: UserDefaults?
    private let file: URL?
    private var values: [String: Any] = [:]

    init() {
        if let scratch = App.scratchHome {
            defaults = nil
            try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            file = scratch.appendingPathComponent("settings.plist")
            if let data = try? Data(contentsOf: file!), let read = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                values = read
            }
        } else {
            defaults = .standard
            file = nil
        }
    }

    func object(_ key: String) -> Any? {
        defaults?.object(forKey: key) ?? values[key]
    }

    func set(_ value: Any?, for key: String) {
        if let defaults {
            defaults.set(value, forKey: key)
            return
        }
        values[key] = value
        if let file, let data = try? PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0) {
            try? data.write(to: file, options: .atomic)
        }
    }
}

/// What the user chose for one app.
struct AppSetting: Equatable {
    /// Where the slider stands: 0 is silent, 1 is the app's own volume, 2 is the most it can be raised.
    var volume: Double = 1
    var muted = false
    /// The output this app plays through, by the device's lasting name, or nil for the Mac's own choice.
    var device: String?

    var isPlain: Bool { volume == 1 && !muted && device == nil }

    init(volume: Double = 1, muted: Bool = false, device: String? = nil) {
        self.volume = min(max(volume, 0), Volume.most)
        self.muted = muted
        self.device = device
    }

    init(stored: [String: Any]) {
        self.init(volume: stored["volume"] as? Double ?? 1, muted: stored["muted"] as? Bool ?? false, device: stored["device"] as? String)
    }

    var stored: [String: Any] {
        var values: [String: Any] = ["volume": volume, "muted": muted]
        if let device { values["device"] = device }
        return values
    }
}

/// Everything the user can choose. A change is kept at once.
///
/// Debug: DOTMIX_SET="key=value,key=value" sets choices for one run without keeping them.
final class Preferences {
    static let shared = Preferences()

    private let store = SettingsStore()
    private var overrides: [String: String] = [:]
    private var apps: [String: AppSetting] = [:]

    private init() {
        for pair in (App.environment["DOTMIX_SET"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { overrides[parts[0]] = parts[1] }
        }
        if let stored = store.object("apps") as? [String: [String: Any]] {
            apps = stored.mapValues(AppSetting.init(stored:))
        }
    }

    var accent: Accent {
        get { Accent(rawValue: overrides["accent"] ?? store.object("accent") as? String ?? "") ?? .pink }
        set { store.set(newValue.rawValue, for: "accent") }
    }

    /// Whether the card that explains macOS's question has been put away for good.
    var welcomed: Bool {
        get { overrides["welcomed"].map { $0 == "true" } ?? (store.object("welcomed") as? Bool ?? false) }
        set { store.set(newValue, for: "welcomed") }
    }

    /// Whether the app asks GitHub once a day which version is the newest.
    var checksForUpdates: Bool {
        get { overrides["checksForUpdates"].map { $0 == "true" } ?? (store.object("checksForUpdates") as? Bool ?? true) }
        set { store.set(newValue, for: "checksForUpdates") }
    }

    /// Things the app notes for itself, such as when it last looked for a new version.
    func note(_ key: String) -> Any? { store.object(key) }
    func setNote(_ value: Any?, for key: String) { store.set(value, for: key) }

    func setting(for key: String) -> AppSetting {
        apps[key] ?? AppSetting()
    }

    /// Keeps what was chosen for an app. A plain setting is simply forgotten.
    func set(_ setting: AppSetting, for key: String) {
        if setting.isPlain { apps[key] = nil } else { apps[key] = setting }
        store.set(apps.mapValues(\.stored), for: "apps")
    }

    var rememberedApps: [String] { apps.keys.sorted() }
}

/// How a slider's place becomes loudness.
enum Volume {
    /// The top of a slider: twice the app's own volume in slider terms, four times in strength.
    static let most: Double = 2

    /// The strength a sound is multiplied by. Squared, so half way down sounds about half as loud and not
    /// merely a little quieter.
    static func gain(_ volume: Double) -> Float {
        let v = min(max(volume, 0), most)
        return Float(v * v)
    }

    static func percent(_ volume: Double) -> Int {
        Int((min(max(volume, 0), most) * 100).rounded())
    }

    /// The words for a volume on a small display.
    static func words(_ setting: AppSetting) -> String {
        setting.muted ? "MUTE" : "\(percent(setting.volume))%"
    }
}

/// Where along a slider a volume sits. The first three quarters run from silence to the app's own volume;
/// the last quarter raises it.
struct SliderScale: Equatable {
    /// Whether the slider goes past 100%.
    var boost = true

    static let knee = 0.75

    func volume(at place: Double) -> Double {
        let t = min(max(place, 0), 1)
        guard boost else { return t }
        return t <= Self.knee ? t / Self.knee : 1 + (t - Self.knee) / (1 - Self.knee) * (Volume.most - 1)
    }

    func place(of volume: Double) -> Double {
        guard boost else { return min(max(volume, 0), 1) }
        let v = min(max(volume, 0), Volume.most)
        return v <= 1 ? v * Self.knee : Self.knee + (v - 1) / (Volume.most - 1) * (1 - Self.knee)
    }

    /// The volume for a place the pointer is at: pulled to exactly 100% when close to it, and to whole percents.
    func snapped(at place: Double) -> Double {
        let v = volume(at: place)
        if boost, abs(place - Self.knee) < 0.022 { return 1 }
        return (v * 100).rounded() / 100
    }

    /// How many of `columns` dots are lit for a volume: none only at silence, all only at the top.
    func lit(_ volume: Double, columns: Int) -> Int {
        let p = place(of: volume)
        if p <= 0 { return 0 }
        return min(max(Int((p * Double(columns)).rounded()), 1), columns)
    }

    /// The column that stands for 100%, or nil when the slider ends there.
    func mark(columns: Int) -> Int? {
        boost ? Int((Self.knee * Double(columns)).rounded()) : nil
    }
}
