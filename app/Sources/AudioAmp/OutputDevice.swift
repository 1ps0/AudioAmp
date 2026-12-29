import AudioToolbox
import CoreAudio
import VolumeLogic

struct OutputDevice: Equatable {
    static let defaultAddress = AudioObject.address(kAudioHardwarePropertyDefaultOutputDevice)
    static let volumeAddress = AudioObject.address(
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyScopeOutput)
    static let muteAddress = AudioObject.address(kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput)
    static let sampleRateAddress = AudioObject.address(kAudioDevicePropertyNominalSampleRate)

    let object: AudioObject
    let uid: String
    let name: String
    let hasVolume: Bool

    static func current() -> OutputDevice? {
        guard let id = AudioObject.system.read(defaultAddress, initial: AudioObjectID(0)), id != 0 else { return nil }
        let object = AudioObject(id: id)
        guard let uid = object.readString(AudioObject.address(kAudioDevicePropertyDeviceUID)) else { return nil }
        return OutputDevice(
            object: object,
            uid: uid,
            name: object.readString(AudioObject.address(kAudioObjectPropertyName)) ?? "Output",
            hasVolume: object.isSettable(volumeAddress))
    }

    var volume: Float? { hasVolume ? object.read(Self.volumeAddress, initial: Float32(0)) : nil }
    var isMuted: Bool { (object.read(Self.muteAddress, initial: UInt32(0)) ?? 0) != 0 }

    func setVolume(_ value: Float) { object.write(Self.volumeAddress, Float32(value)) }
    func setMuted(_ muted: Bool) { object.write(Self.muteAddress, UInt32(muted ? 1 : 0)) }
}
