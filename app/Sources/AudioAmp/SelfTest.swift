import CAudioAmpCore
import CoreAudio
import Foundation

/// Plays a quiet tone in another process and checks what the real graph does to it.
enum SelfTest {
    static func run(reportPath: String) {
        var lines: [String] = []
        func log(_ line: String) {
            lines.append(line)
            try? lines.joined(separator: "\n").write(toFile: reportPath, atomically: true, encoding: .utf8)
        }
        do {
            log("RUNNING")
            try measure(log)
            log("PASS")
        } catch {
            log("FAIL: \(error.localizedDescription)")
            exit(1)
        }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private static let amplitude: Float = 0.02

    private static func measure(_ log: (String) -> Void) throws {
        guard let device = OutputDevice.current() else { throw Failure("no output device") }
        log("device: \(device.name), \(device.object.read(OutputDevice.sampleRateAddress, initial: Float64(0)) ?? 0) Hz")
        guard !device.isMuted else { throw Failure("the output is muted; unmute it and run again") }
        let tone = FileManager.default.temporaryDirectory.appendingPathComponent("AudioAmp-\(UUID().uuidString).wav")
        try toneFile(seconds: 60).write(to: tone)
        defer { try? FileManager.default.removeItem(at: tone) }
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [tone.path]
        try player.run()
        defer { player.terminate() }
        Thread.sleep(forTimeInterval: 1)

        guard let process = AudioObject.system
            .readObjects(AudioObject.address(kAudioHardwarePropertyProcessObjectList))
            .first(where: { $0.read(AudioObject.address(kAudioProcessPropertyPID), initial: pid_t(0)) == player.processIdentifier })
        else { throw Failure("Core Audio does not list the tone player") }

        var plan = MixPlan(
            deviceUID: device.uid, device: device.object.id,
            sources: [.init(id: "tone", processes: [process.id], gain: 1)],
            includesOthers: false, master: 1, maximum: 2, isProbe: true)

        var heard = false
        for _ in 0..<10 where !heard {
            let probe = try MixGraph(plan)
            try probe.start()
            Thread.sleep(forTimeInterval: 2)
            guard let meters = probe.takeMeters() else { throw Failure("no meters") }
            log("probe: \(meters.callbacks) callbacks, \(meters.audibleCallbacks) with audio")
            heard = meters.audibleCallbacks > 0
        }
        guard heard else { throw Failure("only silence arrived; check System Audio Recording permission") }

        plan.isProbe = false
        let graph = try MixGraph(plan)
        try graph.start()
        for gain: Float in [1, 2, 0.5, 0] {
            plan.sources[0].gain = gain
            try graph.update(plan)
            Thread.sleep(forTimeInterval: 0.5)
            _ = graph.takeMeters()
            Thread.sleep(forTimeInterval: 0.5)
            guard let meters = graph.takeMeters() else { throw Failure("no meters") }
            log("gain \(gain): in \(meters.inputPeak), out \(meters.outputPeak), callbacks \(meters.callbacks)")
            guard abs(meters.inputPeak - amplitude) < amplitude * 0.05 else { throw Failure("input level is wrong") }
            guard abs(meters.outputPeak - meters.inputPeak * gain) < amplitude * 0.02 else {
                throw Failure("output level is wrong")
            }
        }

        plan.sources[0].gain = 1
        plan.sources[0].processes = []
        try graph.update(plan)
        Thread.sleep(forTimeInterval: 0.5)
        _ = graph.takeMeters()
        Thread.sleep(forTimeInterval: 0.3)
        log("live process removal: in \(graph.takeMeters()?.inputPeak ?? -1)")

        plan.sources = []
        plan.includesOthers = true
        plan.master = 0.9
        let start = Date()
        let everything = try MixGraph(plan)
        try everything.start()
        graph.pause()
        log(String(format: "rebuild: %.0f ms", Date().timeIntervalSince(start) * 1000))
        Thread.sleep(forTimeInterval: 1)
        _ = everything.takeMeters()
        Thread.sleep(forTimeInterval: 1)
        guard let meters = everything.takeMeters() else { throw Failure("no meters") }
        log("master 0.9, all apps: in \(meters.inputPeak), out \(meters.outputPeak)")
        guard meters.inputPeak > amplitude * 0.9 else { throw Failure("master route heard nothing") }
        guard abs(meters.outputPeak / meters.inputPeak - 0.9) < 0.05 else { throw Failure("master level is wrong") }
        everything.pause()

        plan.includesOthers = false
        plan.master = 1
        plan.sources = [.init(id: "tone", processes: [process.id], gain: 0.5)]
        try checkRunner(plan, log)
    }

    /// Covers what the app does on first use: listen unmuted, then take over once audio arrives.
    private static func checkRunner(_ plan: MixPlan, _ log: (String) -> Void) throws {
        var statuses: [MixRunner.Status] = []
        let runner = MainActor.assumeIsolated { MixRunner { statuses.append($0) } }
        runner.apply(plan, isPlaying: true)
        let start = Date()
        while statuses.last != .active, Date().timeIntervalSince(start) < 6 { RunLoop.main.run(until: .now + 0.02) }
        log(String(format: "app takeover: %.0f ms, %@", Date().timeIntervalSince(start) * 1000, "\(statuses)"))
        runner.stop()
        guard statuses.last == .active else { throw Failure("the app never took over the audio") }
    }

    private static func toneFile(seconds: Int) -> Data {
        let rate = 48_000
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = rate * seconds * 4
        data.append(contentsOf: "RIFF".utf8); append(UInt32(36 + bytes)); data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16)); append(UInt16(1)); append(UInt16(2)); append(UInt32(rate)); append(UInt32(rate * 4))
        append(UInt16(4)); append(UInt16(16)); data.append(contentsOf: "data".utf8); append(UInt32(bytes))
        for frame in 0..<rate * seconds {
            let sample = Int16(Double(amplitude) * 32767 * sin(2 * .pi * 440 * Double(frame) / Double(rate)))
            append(sample); append(sample)
        }
        return data
    }
}
