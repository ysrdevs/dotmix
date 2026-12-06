import AppKit
import CoreAudio

/// Made-up apps and outputs for pictures and checks. Nobody's real Mac is in them: the apps are ones that
/// come with every Mac, so their icons are there to show.
enum Demo {
    struct Scene {
        var snapshot = Snapshot()
        /// How loud each app is at the moment of the picture, as a peak from 0 to 1.
        var levels: [String: Float] = [:]
        var settings: [String: AppSetting] = [:]
    }

    static let speakers = OutputDevice(id: 101, uid: "demo-speakers", name: "Studio Speakers", transport: kAudioDeviceTransportTypeBuiltIn)
    static let headphones = OutputDevice(id: 102, uid: "demo-headphones", name: "Headphones", transport: kAudioDeviceTransportTypeBluetooth)
    static let display = OutputDevice(id: 103, uid: "demo-display", name: "Studio Display", transport: kAudioDeviceTransportTypeDisplayPort)

    private static let catalogue: [(name: String, key: String, path: String)] = [
        ("Music", "com.apple.Music", "/System/Applications/Music.app"),
        ("Safari", "com.apple.Safari", "/Applications/Safari.app"),
        ("FaceTime", "com.apple.FaceTime", "/System/Applications/FaceTime.app"),
        ("Podcasts", "com.apple.podcasts", "/System/Applications/Podcasts.app"),
        ("TV", "com.apple.TV", "/System/Applications/TV.app"),
        ("QuickTime Player", "com.apple.QuickTimePlayerX", "/System/Applications/QuickTime Player.app"),
        ("Voice Memos", "com.apple.VoiceMemos", "/System/Applications/VoiceMemos.app"),
        ("News", "com.apple.news", "/System/Applications/News.app"),
        ("Books", "com.apple.iBooksX", "/System/Applications/Books.app"),
        ("System Sounds", "com.apple.systemsoundserverd", ""),
    ]

    static func app(_ name: String, playing: Bool = true) -> SoundApp {
        let index = catalogue.firstIndex { $0.name == name } ?? 0
        let entry = catalogue[index]
        return SoundApp(identity: AppIdentity(key: entry.key, name: entry.name, path: entry.path.isEmpty ? nil : entry.path), processes: [AudioObjectID(1000 + index)], playing: playing)
    }

    static func key(_ name: String) -> String {
        catalogue.first { $0.name == name }?.key ?? name
    }

    /// The made-up Mac of a picture. Debug: DOTMIX_DEMO=mix, one, empty, many or fixed chooses it.
    static func scene(_ name: String) -> Scene {
        var scene = Scene()
        scene.snapshot.devices = [speakers, headphones, display]
        scene.snapshot.defaultUID = speakers.uid
        scene.snapshot.volume = 0.62
        scene.snapshot.canMute = true
        switch name {
        case "empty":
            break
        case "one":
            scene.snapshot.apps = [app("Music")]
            scene.levels = [key("Music"): 0.5]
        case "many":
            scene.snapshot.apps = catalogue.enumerated().map { index, entry in app(entry.name, playing: index % 3 != 2) }
            for (index, entry) in catalogue.enumerated() where index % 3 != 2 { scene.levels[entry.key] = Float(0.08 + 0.09 * Double(index % 5)) }
            // The quiet ones are listed for what was chosen for them.
            scene.settings = [
                key("Safari"): AppSetting(volume: 0.4), key("TV"): AppSetting(volume: 1.5), key("Podcasts"): AppSetting(muted: true),
                key("FaceTime"): AppSetting(volume: 0.8), key("QuickTime Player"): AppSetting(volume: 0.6), key("Books"): AppSetting(volume: 1.2),
            ]
        case "fixed":
            scene.snapshot.defaultUID = display.uid
            scene.snapshot.volume = nil
            scene.snapshot.canMute = false
            scene.snapshot.apps = [app("Music"), app("Safari")]
            scene.levels = [key("Music"): 0.4, key("Safari"): 0.2]
        default:
            scene.snapshot.apps = [app("Music"), app("Safari"), app("FaceTime"), app("Podcasts", playing: false)]
            scene.levels = [key("Music"): 0.55, key("Safari"): 0.16, key("FaceTime"): 0.3]
            scene.settings = [
                key("Safari"): AppSetting(volume: 0.45),
                key("FaceTime"): AppSetting(volume: 1.4, device: headphones.uid),
                key("Podcasts"): AppSetting(volume: 0.7, muted: true),
            ]
        }
        // Debug: DOTMIX_DEMO_SET="Music=0.6,Safari=mute" moves sliders in the picture, by app name.
        for pair in (App.environment["DOTMIX_DEMO_SET"] ?? "").split(separator: ",") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            var setting = scene.settings[key(parts[0])] ?? AppSetting()
            if parts[1] == "mute" {
                setting.muted = true
            } else if let volume = Double(parts[1]) {
                setting = AppSetting(volume: volume, muted: false, device: setting.device)
            }
            scene.settings[key(parts[0])] = setting
        }
        // Debug: DOTMIX_PHASE=0…1 picks a moment of the meters' rise and fall; 0 and 1 are the same moment, so
        // pictures taken at even steps make a film that loops.
        if let phase = Double(App.environment["DOTMIX_PHASE"] ?? "") {
            for (index, key) in scene.levels.keys.sorted().enumerated() {
                let swing = 0.5 - 0.5 * sin(2 * Double.pi * (phase * Double(1 + index % 2) + Double(index) * 0.37))
                scene.levels[key] = (scene.levels[key] ?? 0) * Float(pow(10, -1.2 * swing))
            }
        }
        return scene
    }

    /// Puts a scene's choices where the mixer reads them. Only ever in a scratch home.
    static func install(_ scene: Scene) {
        guard App.scratchHome != nil else { return }
        for (key, setting) in scene.settings where Preferences.shared.setting(for: key).isPlain {
            Preferences.shared.set(setting, for: key)
        }
    }
}
