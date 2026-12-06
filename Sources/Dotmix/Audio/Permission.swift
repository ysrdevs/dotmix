import AppKit

/// Whether macOS lets this app take in other apps' sound.
///
/// macOS guards that with the same switch it uses for recording the computer's audio, and words its question
/// that way. There is no public way to ask where the switch stands, so this asks the part of macOS that keeps
/// it, and does without an answer if that part is ever not there.
enum Permission {
    enum State: String {
        case granted, denied
        /// The user has not been asked yet.
        case unknown
        /// macOS gave no answer; the only way to find out is to try.
        case unavailable
    }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int32
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW)

    /// Debug: in a scratch home DOTMIX_PERMISSION=granted, denied or unknown stands in for macOS's answer, and
    /// macOS is never asked. Without it a scratch run counts as allowed.
    private static var pretended: State? = App.scratchHome == nil || CommandLine.arguments.contains("--real-sound") ? nil : State(rawValue: App.environment["DOTMIX_PERMISSION"] ?? "granted") ?? .granted

    /// For checks, and only in a scratch home: stands in for macOS's answer from here on.
    static func pretend(_ state: State) {
        guard App.scratchHome != nil else { return }
        pretended = state
    }

    static var state: State {
        if let pretended { return pretended }
        guard let library, let symbol = dlsym(library, "TCCAccessPreflight") else { return .unavailable }
        switch unsafeBitCast(symbol, to: Preflight.self)(service, nil) {
        case 0: return .granted
        case 1: return .denied
        default: return .unknown
        }
    }

    /// Has macOS put its question to the user. `done` hears the answer on the main thread.
    static func request(_ done: @escaping (Bool) -> Void) {
        if pretended != nil {
            pretended = .granted
            DispatchQueue.main.async { done(true) }
            return
        }
        guard let library, let symbol = dlsym(library, "TCCAccessRequest") else {
            DispatchQueue.main.async { done(true) }
            return
        }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { granted in
            DispatchQueue.main.async { done(granted) }
        }
    }

    /// Opens the page of System Settings where the switch is.
    static func openSettings() {
        guard App.scratchHome == nil else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
