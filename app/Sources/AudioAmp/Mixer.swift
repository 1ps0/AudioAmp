import AppKit
import CAudioAmpCore
import CoreAudio
import ServiceManagement
import VolumeLogic

struct AppRow: Identifiable {
    let id: String
    let name: String
    let icon: NSImage
    let isPlaying: Bool
    let gain: Float
    let isMuted: Bool
}

/// All user-facing state. Views and the volume keys go through this.
@MainActor
final class Mixer: ObservableObject {
    @Published private(set) var rows: [AppRow] = []
    @Published private(set) var deviceName = "No output device"
    @Published private(set) var level: Float = 1
    @Published private(set) var isMuted = false
    @Published private(set) var status: MixRunner.Status = .idle
    @Published private(set) var maximum: Float
    @Published private(set) var keysEnabled: Bool
    @Published private(set) var keysNeedPermission = false
    @Published private(set) var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @Published private(set) var settingsError: String?

    private let store: UserDefaults
    private var device: OutputDevice?
    private var masterGain: Float = 1
    private var masterMuted = false
    private var appGains: [String: Float]
    private var mutedApps: Set<String>
    private var seen: Set<String> = []
    private var retained: [String: Task<Void, Never>] = [:]
    private var catalog: AudioAppCatalog!
    private var runner: MixRunner!
    private var defaultListener: PropertyListener?
    private var deviceListeners: [PropertyListener] = []
    private var wakeObserver: NSObjectProtocol?
    private var keys: VolumeKeys?
    private var icons: [String: NSImage] = [:]
    private lazy var overlay = BoostOverlay()

    private static let masterID = "master"

    init(store: UserDefaults = .standard) {
        self.store = store
        maximum = BoostLimit.clamp(store.object(forKey: "maximum") as? Float ?? BoostLimit.standard)
        keysEnabled = store.bool(forKey: "keysEnabled")
        appGains = store.dictionary(forKey: "appGains") as? [String: Float] ?? [:]
        mutedApps = Set(store.stringArray(forKey: "mutedApps") ?? [])
        runner = MixRunner { [weak self] in self?.status = $0 }
        catalog = AudioAppCatalog { [weak self] in self?.refresh() }
        defaultListener = PropertyListener(.system, OutputDevice.defaultAddress) { [weak self] in self?.deviceChanged() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh(rebuild: true) } }
        deviceChanged()
        if keysEnabled { startKeys(prompt: false) }
    }

    func shutDown() {
        keys = nil
        runner.stop()
    }

    // MARK: Master

    var ladder: VolumeLadder {
        VolumeLadder(
            systemVolume: device?.volume, systemMuted: device?.isMuted ?? false, gain: masterGain, maximum: maximum)
    }

    func setLevel(_ value: Float) {
        guard let device else { return }
        let value = min(max(value, 0), maximum)
        if device.hasVolume {
            if device.isMuted { device.setMuted(false) }
            device.setVolume(min(value, 1))
            setMasterGain(max(value, 1))
        } else {
            masterMuted = false
            setMasterGain(value)
        }
    }

    func toggleMute() {
        guard let device else { return }
        if device.hasVolume {
            device.setMuted(!device.isMuted)
        } else {
            masterMuted.toggle()
            if !masterMuted { retain(Self.masterID) }
        }
        refresh()
    }

    private func setMasterGain(_ gain: Float) {
        if gain != masterGain {
            masterGain = gain
            var saved = store.dictionary(forKey: "deviceGains") ?? [:]
            saved[device?.uid ?? ""] = gain == 1 ? nil : gain
            store.set(saved, forKey: "deviceGains")
            if gain == 1 { retain(Self.masterID) }
        }
        refresh()
    }

    private func systemVolumeChanged() {
        // Turning the volume down anywhere else must actually make things quieter.
        if masterGain > 1, let volume = device?.volume, !VolumeLadder.isFull(volume) {
            setMasterGain(1)
        } else {
            refresh()
        }
    }

    private func deviceChanged() {
        device = OutputDevice.current()
        deviceName = device?.name ?? "No output device"
        masterMuted = false
        deviceListeners = []
        if let device {
            let saved = (store.dictionary(forKey: "deviceGains")?[device.uid] as? Float) ?? 1
            masterGain = min(saved, maximum)
            if let volume = device.volume {
                masterGain = VolumeLadder.isFull(volume) ? max(masterGain, 1) : 1
            }
            deviceListeners = [
                PropertyListener(device.object, OutputDevice.volumeAddress) { [weak self] in self?.systemVolumeChanged() },
                PropertyListener(device.object, OutputDevice.muteAddress) { [weak self] in self?.refresh() },
                PropertyListener(device.object, OutputDevice.sampleRateAddress) { [weak self] in
                    self?.refresh(rebuild: true)
                },
            ]
        }
        refresh()
    }

    // MARK: Apps

    func setGain(_ gain: Float, for id: String) {
        let gain = min(max(gain, 0), maximum)
        appGains[id] = gain == 1 ? nil : gain
        mutedApps.remove(id)
        appSettingsChanged(id)
    }

    func toggleMute(_ id: String) {
        if mutedApps.remove(id) == nil { mutedApps.insert(id) }
        appSettingsChanged(id)
    }

    private func appSettingsChanged(_ id: String) {
        store.set(appGains, forKey: "appGains")
        store.set(Array(mutedApps), forKey: "mutedApps")
        if !isCustomized(id) { retain(id) }
        refresh()
    }

    private func isCustomized(_ id: String) -> Bool { appGains[id] != nil || mutedApps.contains(id) }

    /// Keeps a route briefly after it returns to 100%, so dragging across 100% does not rebuild audio.
    private func retain(_ id: String) {
        retained[id]?.cancel()
        retained[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.retained[id] = nil
            self?.refresh()
        }
    }

    // MARK: Settings

    func setMaximum(_ value: Float) {
        maximum = BoostLimit.clamp(value)
        store.set(maximum, forKey: "maximum")
        for (id, gain) in appGains where gain > maximum { appGains[id] = maximum == 1 ? nil : maximum }
        store.set(appGains, forKey: "appGains")
        setMasterGain(min(masterGain, maximum))
    }

    func setKeysEnabled(_ enabled: Bool) {
        keysEnabled = enabled
        store.set(enabled, forKey: "keysEnabled")
        if enabled { startKeys(prompt: true) } else { keys = nil; keysNeedPermission = false }
    }

    func panelOpened() {
        if keysEnabled, keys == nil { startKeys(prompt: false) }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
        refresh()
    }

    private func startKeys(prompt: Bool) {
        keys = VolumeKeys(prompt: prompt) { [weak self] key, fine in self?.handle(key, fine: fine) ?? false }
        keysNeedPermission = keys == nil
    }

    func setLaunchesAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            settingsError = nil
        } catch {
            settingsError = "Launch at login: \(error.localizedDescription)"
        }
        launchesAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// Returns true when the key was handled here and macOS should not see it.
    private func handle(_ key: VolumeKey, fine: Bool) -> Bool {
        switch ladder.press(key, fine: fine) {
        case .passThrough: return false
        case .setMaster(let gain):
            masterMuted = false
            setMasterGain(gain)
        case .toggleMute: toggleMute()
        }
        overlay.show(level: level, maximum: maximum, isMuted: isMuted)
        return true
    }

    // MARK: State -> audio

    private func refresh(rebuild: Bool = false) {
        let ladder = ladder
        level = min(ladder.level, maximum)
        isMuted = device?.hasVolume == true ? ladder.systemMuted : masterMuted

        let apps = catalog.apps
        seen.formUnion(apps.filter(\.isPlaying).map(\.id))
        rows = apps.filter { seen.contains($0.id) || isCustomized($0.id) }.map { app in
            AppRow(
                id: app.id, name: app.name, icon: icon(for: app), isPlaying: app.isPlaying,
                gain: appGains[app.id] ?? 1, isMuted: mutedApps.contains(app.id))
        }

        guard let device else { return runner.apply(nil, isPlaying: false) }
        let routed = apps.filter { isCustomized($0.id) || retained[$0.id] != nil }.prefix(Int(AMP_MAX_SLOTS) - 1)
        let includesOthers = masterGain != 1 || masterMuted || retained[Self.masterID] != nil
        guard includesOthers || !routed.isEmpty else { return runner.apply(nil, isPlaying: false) }
        let plan = MixPlan(
            deviceUID: device.uid,
            device: device.object.id,
            sources: routed.map { app in
                MixPlan.Source(
                    id: app.id, processes: app.processes.map(\.id),
                    gain: mutedApps.contains(app.id) ? 0 : appGains[app.id] ?? 1)
            },
            includesOthers: includesOthers,
            master: masterMuted ? 0 : masterGain,
            maximum: maximum,
            isProbe: false)
        // A muted output delivers silence to taps, which would look like missing permission.
        let isPlaying = !ladder.systemMuted && (includesOthers ? apps.contains(where: \.isPlaying) : routed.contains(where: \.isPlaying))
        runner.apply(plan, isPlaying: isPlaying, rebuild: rebuild)
    }

    private func icon(for app: AudioApp) -> NSImage {
        if let icon = icons[app.id] { return icon }
        let icon = app.path.map { NSWorkspace.shared.icon(forFile: $0) }
            ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: nil) ?? NSImage()
        icons[app.id] = icon
        return icon
    }
}
