import CoreAudio
import AudioToolbox

/// Somewhere sound can come out.
struct OutputDevice: Equatable, Identifiable {
    let id: AudioObjectID
    /// The name macOS keeps for it across restarts and replugging.
    let uid: String
    let name: String
    let transport: UInt32

    /// A symbol for the kind of thing it is.
    var symbol: String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods pro") { return "airpodspro" }
        if lower.contains("airpods") { return "airpods" }
        if lower.contains("homepod") { return "homepod.fill" }
        switch transport {
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeThunderbolt: return "display"
        case kAudioDeviceTransportTypeAirPlay: return "airplayaudio"
        case kAudioDeviceTransportTypeUSB: return lower.contains("headphone") || lower.contains("headset") ? "headphones" : "hifispeaker.fill"
        case kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate: return "square.stack.3d.up.fill"
        default: return lower.contains("headphone") ? "headphones" : "speaker.wave.2.fill"
        }
    }
}

enum Devices {
    /// Every device sound can be sent to, in the order macOS lists them.
    static func outputs() -> [OutputDevice] {
        HAL.objects(HAL.system, kAudioHardwarePropertyDevices).compactMap { id in
            guard HAL.channels(id, kAudioObjectPropertyScopeOutput) > 0,
                  let uid = HAL.string(id, kAudioDevicePropertyDeviceUID) else { return nil }
            let name = HAL.string(id, kAudioObjectPropertyName) ?? uid
            let transport: UInt32 = HAL.value(id, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
            // The devices this app makes for itself are private and are not listed, but be sure.
            guard !name.hasPrefix(Engine.devicePrefix) else { return nil }
            return OutputDevice(id: id, uid: uid, name: name, transport: transport)
        }
    }

    static func defaultOutput() -> AudioObjectID? {
        let id: AudioObjectID? = HAL.value(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, AudioObjectID(kAudioObjectUnknown))
        return id == kAudioObjectUnknown ? nil : id
    }

    /// Makes a device the one the Mac plays through. This is the user's own setting: only ever called for a click.
    @discardableResult
    static func setDefaultOutput(_ id: AudioObjectID) -> Bool {
        HAL.set(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, id) == noErr
    }

    /// The device's own volume from 0 to 1, or nil when it has none to set (many screens and digital outputs).
    static func volume(of id: AudioObjectID) -> Float? {
        guard HAL.settable(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput) else { return nil }
        return HAL.value(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, Float32(0))
    }

    static func setVolume(_ volume: Float, of id: AudioObjectID) {
        HAL.set(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyScopeOutput, Float32(min(max(volume, 0), 1)))
    }

    static func muted(_ id: AudioObjectID) -> Bool {
        (HAL.value(id, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, UInt32(0)) ?? 0) != 0
    }

    static func canMute(_ id: AudioObjectID) -> Bool {
        HAL.settable(id, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput)
    }

    static func setMuted(_ muted: Bool, of id: AudioObjectID) {
        HAL.set(id, kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, UInt32(muted ? 1 : 0))
    }
}
