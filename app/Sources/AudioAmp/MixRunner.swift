import CAudioAmpCore
import Foundation

/// Owns the live graph on a background queue, because Core Audio setup calls can block.
final class MixRunner: @unchecked Sendable {
    enum Status: Equatable {
        case idle, waitingForAudio, active
        case failed(String)
    }

    private let queue = DispatchQueue(label: "AudioAmp.mix", qos: .userInitiated)
    private var graph: MixGraph?
    private var wanted: MixPlan?
    private var isPlaying = false
    private var provenAudible = false
    private var probeTimer: DispatchSourceTimer?
    private var probeTicks = 0
    private var pauseWork: DispatchWorkItem?
    private let onStatus: @MainActor (Status) -> Void

    init(onStatus: @escaping @MainActor (Status) -> Void) { self.onStatus = onStatus }

    func apply(_ plan: MixPlan?, isPlaying: Bool, rebuild: Bool = false) {
        queue.async { [self] in
            wanted = plan
            self.isPlaying = isPlaying
            reconcile(rebuild: rebuild)
        }
    }

    /// Waits only briefly: a start blocked on the permission prompt can take two minutes, and exiting frees the taps anyway.
    func stop() {
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            wanted = nil
            reconcile(rebuild: false)
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1)
    }

    private func reconcile(rebuild: Bool) {
        guard var plan = wanted else {
            stopProbing()
            pauseWork?.cancel()
            graph = nil
            return report(.idle)
        }
        plan.isProbe = !provenAudible
        // Core Audio blocks inside start while the permission prompt is open.
        let blockedNotice = DispatchWorkItem { [weak self] in self?.report(.waitingForAudio) }
        if plan.isProbe, isPlaying {
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.5, execute: blockedNotice)
        }
        defer { blockedNotice.cancel() }
        do {
            if !rebuild, let graph, graph.plan.hasSameShape(as: plan), (try? graph.update(plan)) != nil {
                try setRunning(graph)
            } else {
                // The old graph stops only after the new one starts, so apps never play unmuted in between.
                let next = try MixGraph(plan)
                try setRunning(next)
                graph = next
            }
            if plan.isProbe {
                startProbing()
                if probeTicks == 0 { report(.idle) }
            } else {
                stopProbing()
                report(isPlaying ? .active : .idle)
            }
        } catch {
            graph = nil
            stopProbing()
            report(plan.isProbe && isPlaying ? .waitingForAudio : .failed(error.localizedDescription))
        }
    }

    private func setRunning(_ graph: MixGraph) throws {
        pauseWork?.cancel()
        if isPlaying { return try graph.start() }
        guard graph.isRunning else { return }
        let work = DispatchWorkItem { [weak self, weak graph] in
            guard let self, !self.isPlaying else { return }
            graph?.pause()
        }
        pauseWork = work
        queue.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func startProbing() {
        guard probeTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in self?.probe() }
        timer.resume()
        probeTimer = timer
    }

    private func stopProbing() {
        probeTimer?.cancel()
        probeTimer = nil
        probeTicks = 0
    }

    private func probe() {
        guard isPlaying else { return }
        if let meters = graph?.takeMeters(), meters.audibleCallbacks > 0 {
            provenAudible = true
            return reconcile(rebuild: true)
        }
        probeTicks += 1
        // A permission granted mid-run only reaches taps created afterwards.
        if probeTicks % 40 == 0 {
            report(.waitingForAudio)
            reconcile(rebuild: true)
        }
    }

    private func report(_ status: Status) {
        DispatchQueue.main.async { [onStatus] in MainActor.assumeIsolated { onStatus(status) } }
    }
}
