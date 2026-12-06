import AppKit
import CoreAudio
import Darwin

/// One process the audio system knows about.
struct AudioProcess: Equatable {
    let object: AudioObjectID
    let pid: pid_t
    let bundleID: String
    /// Whether it has sound going out right now.
    var playing: Bool
}

enum ProcessList {
    static func read() -> [AudioProcess] {
        HAL.objects(HAL.system, kAudioHardwarePropertyProcessObjectList).compactMap { object in
            guard let pid: pid_t = HAL.value(object, kAudioProcessPropertyPID, kAudioObjectPropertyScopeGlobal, pid_t(0)), pid > 0 else { return nil }
            let playing: UInt32 = HAL.value(object, kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
            return AudioProcess(object: object, pid: pid, bundleID: HAL.string(object, kAudioProcessPropertyBundleID) ?? "", playing: playing != 0)
        }
    }

    /// The audio system's object for a process, or nil when it has none (the process has never touched sound).
    static func object(for pid: pid_t) -> AudioObjectID? {
        var a = HAL.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(HAL.system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}

/// What is known about a process, for deciding whose sound it makes.
struct ProcessFacts: Equatable {
    var name: String
    /// The program's own file.
    var path: String
    /// The process macOS holds answerable for this one: Safari for the helper that plays its sound.
    var responsible: pid_t?
    var parent: pid_t?
}

/// The app a sound belongs to, as the user knows it.
struct AppIdentity: Hashable {
    /// What settings are kept under: the app's identifier, or the program's name where there is no app.
    let key: String
    let name: String
    /// The app's bundle, for its icon.
    let path: String?
}

/// Finding the app behind a process that makes sound.
///
/// Browsers and many other apps play through helper programs. A helper inside an app's bundle belongs to that
/// app. One that lives elsewhere (the shared one that plays for Safari and for every web view) belongs to
/// whichever app macOS holds answerable for it. A bare program started from a terminal belongs to the terminal.
enum Owner {
    /// The outermost app bundle a file sits in: `/Applications/A.app` for `/Applications/A.app/Contents/Frameworks/B.app/Contents/MacOS/B`.
    static func outermostApp(in path: String) -> String? {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            parts.append(part)
            if part.hasSuffix(".app"), parts.count > 0 { return "/" + parts.joined(separator: "/") }
        }
        return nil
    }

    /// Names for programs that are not apps but that people know by another name.
    static let knownPrograms: [String: String] = [
        "systemsoundserverd": "System Sounds",
        "com.apple.systemsoundserverd": "System Sounds",
        "com.apple.WebKit.GPU": "Web Content",
    ]

    /// `running` is the last thing asked: what macOS itself calls the process, for an app whose program does
    /// not sit in a folder ending in .app.
    static func identity(pid: pid_t, bundleID: String, facts: (pid_t) -> ProcessFacts?, app: (String) -> AppIdentity?, running: (pid_t) -> AppIdentity? = { _ in nil }) -> AppIdentity {
        var seen = Set<pid_t>()
        var current: pid_t? = pid
        var steps = 0
        while let now = current, now > 1, steps < 12, seen.insert(now).inserted, let fact = facts(now) {
            if let bundle = outermostApp(in: fact.path), let found = app(bundle) { return found }
            if let responsible = fact.responsible, responsible != now, responsible > 1 {
                current = responsible
            } else {
                current = fact.parent
            }
            steps += 1
        }
        let own = facts(pid)
        let name = own?.name ?? ""
        if let known = knownPrograms[name] ?? knownPrograms[bundleID] {
            return AppIdentity(key: bundleID.isEmpty ? "program:" + name : bundleID, name: known, path: nil)
        }
        if let found = running(pid) { return found }
        if !name.isEmpty { return AppIdentity(key: bundleID.isEmpty ? "program:" + name : bundleID, name: name, path: nil) }
        return AppIdentity(key: bundleID.isEmpty ? "process:\(pid)" : bundleID, name: bundleID.isEmpty ? "Process \(pid)" : bundleID, path: nil)
    }
}

/// The real answers about processes and app bundles on this Mac.
enum SystemFacts {
    private typealias ResponsibleFunction = @convention(c) (pid_t) -> pid_t
    private static let responsibleFunction: ResponsibleFunction? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        return unsafeBitCast(symbol, to: ResponsibleFunction.self)
    }()

    static func facts(_ pid: pid_t) -> ProcessFacts? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        let path = String(cString: buffer)
        var info = proc_bsdinfo()
        let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        let parent: pid_t? = got > 0 ? pid_t(info.pbi_ppid) : nil
        let responsible = responsibleFunction.map { $0(pid) }.flatMap { $0 > 0 ? $0 : nil }
        return ProcessFacts(name: (path as NSString).lastPathComponent, path: path, responsible: responsible, parent: parent)
    }

    private static var known: [String: AppIdentity?] = [:]
    private static let lock = NSLock()

    /// The app at a bundle path, by its own name and identifier.
    static func app(_ bundlePath: String) -> AppIdentity? {
        lock.lock()
        defer { lock.unlock() }
        if let found = known[bundlePath] { return found }
        var identity: AppIdentity?
        if let bundle = Bundle(path: bundlePath) {
            let info = bundle.infoDictionary ?? [:]
            let localized = bundle.localizedInfoDictionary ?? [:]
            let name = localized["CFBundleDisplayName"] as? String ?? info["CFBundleDisplayName"] as? String
                ?? localized["CFBundleName"] as? String ?? info["CFBundleName"] as? String
                ?? ((bundlePath as NSString).lastPathComponent as NSString).deletingPathExtension
            identity = AppIdentity(key: bundle.bundleIdentifier ?? bundlePath, name: name, path: bundlePath)
        }
        known[bundlePath] = identity
        return identity
    }

    static func identity(of process: AudioProcess) -> AppIdentity {
        Owner.identity(pid: process.pid, bundleID: process.bundleID, facts: facts, app: app, running: running)
    }

    /// An app macOS shows in the Dock or the menu bar under a name, whatever its folder is called.
    static func running(_ pid: pid_t) -> AppIdentity? {
        guard let found = NSRunningApplication(processIdentifier: pid), found.activationPolicy != .prohibited,
              let name = found.localizedName, !name.isEmpty else { return nil }
        return AppIdentity(key: found.bundleIdentifier ?? "program:" + name, name: name, path: found.bundleURL?.path)
    }
}
