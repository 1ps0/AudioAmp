import CAudioAmpCore
import CoreAudio
import Foundation

struct MixPlan: Equatable {
    struct Source: Equatable {
        let id: String
        var processes: [AudioObjectID]
        var gain: Float
    }

    var deviceUID: String
    var device: AudioObjectID
    var sources: [Source]
    /// Also route every other app, which is how master gain reaches them.
    var includesOthers: Bool
    var master: Float
    var maximum: Float
    /// Listen without muting or playing anything, until macOS is known to deliver audio.
    var isProbe: Bool

    func hasSameShape(as other: MixPlan) -> Bool {
        deviceUID == other.deviceUID && device == other.device && isProbe == other.isProbe
            && includesOthers == other.includesOthers && sources.map(\.id) == other.sources.map(\.id)
    }
}

/// Process taps -> private aggregate device -> Rust IOProc -> real output device.
/// Not thread safe: use from one serial queue.
final class MixGraph {
    private struct Tap {
        let id: AudioObjectID
        let description: CATapDescription
    }

    private(set) var plan: MixPlan
    private var taps: [Tap] = []
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var engine: OpaquePointer?
    private(set) var isRunning = false

    init(_ plan: MixPlan) throws {
        self.plan = plan
        do {
            try build()
        } catch {
            tearDown()
            throw error
        }
    }

    deinit { tearDown() }

    func start() throws {
        guard !isRunning, let procID, let engine else { return }
        amp_engine_snap_gains(engine)
        try check(AudioDeviceStart(aggregate, procID), "Starting audio")
        isRunning = true
    }

    func pause() {
        guard isRunning, let procID else { return }
        AudioDeviceStop(aggregate, procID)
        isRunning = false
    }

    /// Applies a plan with the same shape without interrupting audio.
    func update(_ next: MixPlan) throws {
        guard next != plan else { return }
        if next.sources.map(\.processes) != plan.sources.map(\.processes) {
            for (tap, processes) in zip(taps, try Self.tapProcesses(next)) where tap.description.processes != processes {
                tap.description.processes = processes
                var address = AudioObject.address(kAudioTapPropertyDescription)
                var description: Unmanaged<CATapDescription> = .passUnretained(tap.description)
                try check(
                    AudioObjectSetPropertyData(
                        tap.id, &address, 0, nil, UInt32(MemoryLayout.size(ofValue: description)), &description),
                    "Updating app audio")
            }
        }
        plan = next
        applyGains()
    }

    func takeMeters() -> AmpMeters? { engine.map { amp_engine_take_meters($0) } }

    private func applyGains() {
        guard let engine else { return }
        amp_engine_set_maximum(engine, plan.maximum)
        amp_engine_set_master(engine, plan.isProbe ? 0 : plan.master)
        for (slot, source) in plan.sources.enumerated() {
            amp_engine_set_gain(engine, UInt32(slot), source.gain)
        }
    }

    private static func ownProcess() -> AudioObjectID? {
        var address = AudioObject.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid()
        var object = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != 0 ? object : nil
    }

    /// Process lists in slot order. The final "others" entry lists exclusions.
    private static func tapProcesses(_ plan: MixPlan) throws -> [[AudioObjectID]] {
        var lists = plan.sources.map(\.processes)
        if plan.includesOthers {
            // Without excluding ourselves, our own output would feed back into the tap.
            guard let own = ownProcess() else {
                throw AudioError(operation: "Finding this app's audio process", status: kAudioHardwareBadObjectError)
            }
            lists.append(plan.sources.flatMap(\.processes) + [own])
        }
        return lists
    }

    private func build() throws {
        let lists = try Self.tapProcesses(plan)
        guard (1...Int(AMP_MAX_SLOTS)).contains(lists.count) else {
            throw AudioError(operation: "Choosing apps", status: kAudio_ParamError)
        }
        for (index, processes) in lists.enumerated() {
            let isOthers = index == plan.sources.count
            let description = isOthers
                ? CATapDescription(stereoGlobalTapButExcludeProcesses: processes)
                : CATapDescription(stereoMixdownOfProcesses: processes)
            description.name = "AudioAmp"
            description.isPrivate = true
            description.muteBehavior = plan.isProbe ? .unmuted : .mutedWhenTapped
            var id = AudioObjectID(kAudioObjectUnknown)
            try check(AudioHardwareCreateProcessTap(description, &id), "Tapping app audio")
            taps.append(Tap(id: id, description: description))

            let format = AudioObject(id: id).read(
                AudioObject.address(kAudioTapPropertyFormat), initial: AudioStreamBasicDescription())
            guard let format, format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32,
                  format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0 || format.mChannelsPerFrame == 1
            else { throw AudioError(operation: "Reading the tap format", status: kAudioDeviceUnsupportedFormatError) }
        }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioAmp",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: plan.deviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: plan.deviceUID]],
            kAudioAggregateDeviceTapListKey: taps.map {
                [kAudioSubTapUIDKey: $0.description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
            },
        ]
        try check(AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate), "Creating the mixer")

        let output = AudioObject(id: plan.device)
        let mixer = AudioObject(id: aggregate)
        let deviceInputs = output.channelCounts(kAudioDevicePropertyScopeInput).count
        try waitUntilReady(mixer, inputs: deviceInputs + taps.count)

        guard let rate = mixer.read(OutputDevice.sampleRateAddress, initial: Float64(0)) else {
            throw AudioError(operation: "Reading the sample rate", status: kAudioHardwareUnspecifiedError)
        }
        let channels = output.channelCounts(kAudioDevicePropertyScopeOutput).reduce(0, +)
        let stereo = output.read(
            AudioObject.address(kAudioDevicePropertyPreferredChannelsForStereo, kAudioDevicePropertyScopeOutput),
            initial: (UInt32(1), UInt32(2))) ?? (1, 2)
        let left = channels > 1 ? max(stereo.0, 1) - 1 : 0
        let right = channels > 1 ? max(stereo.1, 1) - 1 : 0
        engine = amp_engine_create(rate, UInt32(taps.count), UInt32(deviceInputs), left, right)
        guard let engine else {
            throw AudioError(operation: "Creating the audio engine", status: kAudioDeviceUnsupportedFormatError)
        }
        applyGains()
        try check(
            AudioDeviceCreateIOProcID(aggregate, amp_io_proc, UnsafeMutableRawPointer(engine), &procID),
            "Connecting the audio engine")
        if deviceInputs > 0 { try disableDeviceInputs(count: deviceInputs) }
    }

    private func waitUntilReady(_ mixer: AudioObject, inputs: Int) throws {
        for _ in 0..<100 {
            if mixer.channelCounts(kAudioDevicePropertyScopeInput).count == inputs,
               !mixer.channelCounts(kAudioDevicePropertyScopeOutput).isEmpty { return }
            usleep(10_000)
        }
        throw AudioError(operation: "Waiting for the mixer", status: kAudioHardwareNotReadyError)
    }

    // A headset's microphone shares its output device; leaving it on would light the mic indicator.
    private func disableDeviceInputs(count: Int) throws {
        guard let procID else { return }
        let total = count + taps.count
        let offset = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = offset + total * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(size, 16), alignment: 16)
        defer { raw.deallocate() }
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        usage.pointee.mNumberStreams = UInt32(total)
        let flags = (raw + offset).assumingMemoryBound(to: UInt32.self)
        for index in 0..<total { flags[index] = index < count ? 0 : 1 }
        var address = AudioObject.address(kAudioDevicePropertyIOProcStreamUsage, kAudioDevicePropertyScopeInput)
        try check(
            AudioObjectSetPropertyData(aggregate, &address, 0, nil, UInt32(size), raw), "Turning off the microphone")
    }

    private func tearDown() {
        pause()
        if let procID { AudioDeviceDestroyIOProcID(aggregate, procID) }
        procID = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
        taps.forEach { AudioHardwareDestroyProcessTap($0.id) }
        taps = []
        amp_engine_destroy(engine)
        engine = nil
    }
}
