import CoreAudio
import AudioToolbox
import Foundation

/// One app's sound, taken from it by macOS and, when asked, played back at another volume.
///
/// macOS can hand an app a copy of what chosen processes are playing (a "tap") and can silence the original
/// while it does. A tap can only be read through a device, so each engine makes a private device of its own:
/// the tap as its input, the real output as its output. A small function then copies input to output, times
/// the gain. No driver is installed and nothing about the Mac's sound setup is changed.
///
/// An engine belongs to the audio queue: make it, change it and take it down only there.
final class Engine {
    /// The start of the names of the devices made here, so they can be told apart from real ones.
    static let devicePrefix = "Dotmix line "

    enum Kind: Equatable {
        /// The app is left playing as it is; its sound is only read, for the meter.
        case meter
        /// The app is silenced and nothing is played back. Needs no device and does no work.
        case mute
        /// The app is silenced and its sound is played back at the line's gain.
        case play
    }

    struct Plan: Equatable {
        var kind: Kind
        /// The audio system's objects for every process of the app.
        var processes: [AudioObjectID]
        /// The output to play through.
        var outputUID: String
        /// Whether the app has sound going out, so that its sound should be read now.
        var run: Bool
    }

    /// How many frames are handled at a time. Shorter means less delay: 256 frames is about 5 ms at 48 kHz,
    /// and the copy comes out some 13 ms after the original would have.
    static var cycleFrames: UInt32 = 256
    /// Debug: DOTMIX_PLAY_MUTE=whenTapped silences the original only while its sound is being read, so the
    /// start of a sound is heard at full volume rather than lost while the engine starts.
    static var playMute: CATapMuteBehavior = App.environment["DOTMIX_PLAY_MUTE"] == "whenTapped" ? .mutedWhenTapped : .muted

    let key: String
    private(set) var plan: Plan
    let line: Line
    private(set) var failure: String?

    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var tapUID = ""
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private(set) var started = false

    init(key: String, plan: Plan, line: Line) {
        self.key = key
        self.plan = plan
        self.line = line
    }

    deinit { tearDown() }

    private var muteBehaviour: CATapMuteBehavior {
        switch plan.kind {
        case .meter: return .unmuted
        case .mute: return .muted
        case .play: return Self.playMute
        }
    }

    /// Makes the tap and, when the plan plays or meters, the device and its function. Returns whether it worked;
    /// `failure` says what did not.
    @discardableResult
    func build() -> Bool {
        failure = nil
        guard !plan.processes.isEmpty else { failure = "nothing to listen to"; return false }
        let description = CATapDescription(stereoMixdownOfProcesses: plan.processes)
        description.name = "Dotmix \(key)"
        description.isPrivate = true
        description.muteBehavior = muteBehaviour
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else {
            tap = AudioObjectID(kAudioObjectUnknown)
            failure = "macOS would not hand over this app's sound (\(fourLetters(status)))"
            return false
        }
        tapUID = description.uuid.uuidString
        guard plan.kind != .mute else { return true }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: Self.devicePrefix + key,
            kAudioAggregateDeviceUIDKey: "dotmix-" + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: plan.outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: plan.outputUID]],
            // Without drift compensation the tapped sound itself comes through damaged.
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true] as [String: Any]],
        ]
        status = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device)
        guard status == noErr, device != kAudioObjectUnknown else {
            device = AudioObjectID(kAudioObjectUnknown)
            failure = "could not reach the output (\(fourLetters(status)))"
            tearDown()
            return false
        }
        HAL.set(device, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, Self.cycleFrames)

        let raw = line.raw
        status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, nil) { _, input, _, output, _ in
            let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
            DSP.render(ins: ins, outs: UnsafeMutableAudioBufferListPointer(output), line: raw)
        }
        guard status == noErr, proc != nil else {
            failure = "could not set up the sound (\(fourLetters(status)))"
            tearDown()
            return false
        }
        return plan.run ? start() : true
    }

    /// Begins reading the app's sound. This can wait a long time the first time ever, while macOS asks the
    /// user whether the app may.
    @discardableResult
    func start() -> Bool {
        guard !started, device != kAudioObjectUnknown, let proc else { return started }
        line.silent = plan.kind == .meter
        line.settle()
        let status = AudioDeviceStart(device, proc)
        guard status == noErr else {
            failure = "macOS would not start the sound (\(fourLetters(status)))"
            return false
        }
        started = true
        return true
    }

    func stop() {
        guard started, device != kAudioObjectUnknown, let proc else { return }
        AudioDeviceStop(device, proc)
        started = false
    }

    /// Follows the app as it starts and stops making sound.
    func setRunning(_ run: Bool) {
        plan.run = run
        guard plan.kind != .mute, failure == nil else { return }
        if run { start() } else { stop() }
    }

    /// Changes which processes are listened to without a break in the sound. False when macOS refuses, in which
    /// case the engine has to be made again.
    func setProcesses(_ processes: [AudioObjectID]) -> Bool {
        guard tap != kAudioObjectUnknown, !processes.isEmpty else { return false }
        var a = HAL.address(kAudioTapPropertyDescription)
        var size = UInt32(MemoryLayout<Unmanaged<CATapDescription>?>.size)
        var found: Unmanaged<CATapDescription>?
        let got = withUnsafeMutablePointer(to: &found) { AudioObjectGetPropertyData(tap, &a, 0, nil, &size, $0) }
        guard got == noErr, let found else { return false }
        let description = found.takeRetainedValue()
        description.processes = processes
        var reference: CATapDescription = description
        let status = withUnsafePointer(to: &reference) { AudioObjectSetPropertyData(tap, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0) }
        guard status == noErr else { return false }
        plan.processes = processes
        return true
    }

    func tearDown() {
        if device != kAudioObjectUnknown {
            if let proc {
                if started { AudioDeviceStop(device, proc) }
                AudioDeviceDestroyIOProcID(device, proc)
            }
            AudioHardwareDestroyAggregateDevice(device)
        }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        started = false
        proc = nil
        device = AudioObjectID(kAudioObjectUnknown)
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    /// What a check may want to know about the device made here.
    var deviceFacts: (frames: UInt32, rate: Double)? {
        guard device != kAudioObjectUnknown else { return nil }
        let frames: UInt32 = HAL.value(device, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
        let rate: Float64 = HAL.value(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, Float64(0)) ?? 0
        return (frames, rate)
    }
}
