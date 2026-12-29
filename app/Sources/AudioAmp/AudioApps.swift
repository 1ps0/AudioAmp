import AppKit
import CoreAudio
import VolumeLogic

struct AudioApp: Identifiable {
    let id: String
    let name: String
    let path: String?
    var processes: [AudioObject]
    var isPlaying: Bool
}

/// Groups Core Audio process objects into the apps a user would recognize.
@MainActor
final class AudioAppCatalog {
    private struct Identity { let key: String; let name: String; let path: String? }

    private static let listAddress = AudioObject.address(kAudioHardwarePropertyProcessObjectList)
    private static let playingAddress = AudioObject.address(kAudioProcessPropertyIsRunningOutput)

    private var identities: [AudioObject: Identity?] = [:]
    private var playingListeners: [AudioObject: PropertyListener] = [:]
    private var listListener: PropertyListener?
    private let onChange: @MainActor () -> Void
    private(set) var apps: [AudioApp] = []

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        listListener = PropertyListener(.system, Self.listAddress) { [weak self] in self?.refreshAndNotify() }
        refresh()
    }

    private func refreshAndNotify() {
        refresh()
        onChange()
    }

    private func refresh() {
        let objects = AudioObject.system.readObjects(Self.listAddress)
        let present = Set(objects)
        identities = identities.filter { present.contains($0.key) }
        playingListeners = playingListeners.filter { present.contains($0.key) }

        var grouped: [String: AudioApp] = [:]
        for object in objects {
            if identities[object] == nil {
                identities[object] = .some(Self.identify(object))
                playingListeners[object] = PropertyListener(object, Self.playingAddress) { [weak self] in
                    self?.refreshAndNotify()
                }
            }
            guard case let identity?? = identities[object] else { continue }
            let playing = (object.read(Self.playingAddress, initial: UInt32(0)) ?? 0) != 0
            grouped[identity.key, default: AudioApp(
                id: identity.key, name: identity.name, path: identity.path, processes: [], isPlaying: false
            )].processes.append(object)
            if playing { grouped[identity.key]?.isPlaying = true }
        }
        apps = grouped.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func identify(_ object: AudioObject) -> Identity? {
        guard let pid = object.read(AudioObject.address(kAudioProcessPropertyPID), initial: pid_t(0)),
              pid != getpid() else { return nil }
        let own = executablePath(pid)
        let bundlePath = own.flatMap(AppPath.outermostBundle)
            ?? responsibleProcess(pid).flatMap(executablePath).flatMap(AppPath.outermostBundle)
        if let bundlePath {
            let key = Bundle(path: bundlePath)?.bundleIdentifier ?? bundlePath
            let name = FileManager.default.displayName(atPath: bundlePath).replacingOccurrences(of: ".app", with: "")
            return Identity(key: key, name: name, path: bundlePath)
        }
        let bundleID = object.readString(AudioObject.address(kAudioProcessPropertyBundleID)) ?? ""
        let name = own.map { ($0 as NSString).lastPathComponent } ?? (bundleID.isEmpty ? "Process \(pid)" : bundleID)
        return Identity(key: bundleID.isEmpty ? own ?? name : bundleID, name: name, path: nil)
    }

    private static func executablePath(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    // Private symbol: Safari plays through a WebKit service that nothing public links back to Safari.
    private static let responsibilityFunction: (@convention(c) (pid_t) -> pid_t)? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (pid_t) -> pid_t).self)
    }()

    private static func responsibleProcess(_ pid: pid_t) -> pid_t? {
        guard let owner = responsibilityFunction?(pid), owner > 0, owner != pid, owner != getpid() else { return nil }
        return owner
    }
}
