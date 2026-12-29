import Foundation

public enum VolumeKey { case up, down, mute }

public enum KeyOutcome: Equatable {
    case passThrough
    case setMaster(Float)
    case toggleMute
}

/// One scale for the whole range: 0...1 is normal volume, above 1 is boost.
public struct VolumeLadder {
    /// Nil when the output device has no volume control of its own.
    public var systemVolume: Float?
    public var systemMuted: Bool
    public var gain: Float
    public var maximum: Float

    public init(systemVolume: Float?, systemMuted: Bool = false, gain: Float, maximum: Float) {
        self.systemVolume = systemVolume
        self.systemMuted = systemMuted
        self.gain = gain
        self.maximum = maximum
    }

    public static func isFull(_ volume: Float) -> Bool { volume >= 0.995 }

    public var level: Float {
        guard let systemVolume else { return gain }
        return gain > 1 ? gain : systemVolume
    }

    public func press(_ key: VolumeKey, fine: Bool) -> KeyOutcome {
        let step: Float = fine ? 1.0 / 64 : 1.0 / 16
        guard let systemVolume else {
            switch key {
            case .up: return .setMaster(min(gain + step, maximum))
            case .down: return .setMaster(max(gain - step, 0))
            case .mute: return .toggleMute
            }
        }
        switch key {
        case .up where !systemMuted && Self.isFull(systemVolume) && maximum > 1:
            return .setMaster(min(max(gain, 1) + step, maximum))
        case .down where !systemMuted && gain > 1:
            return .setMaster(max(gain - step, 1))
        default:
            return .passThrough
        }
    }
}

public enum BoostLimit {
    public static let range: ClosedRange<Float> = 1...4
    public static let standard: Float = 2

    public static func clamp(_ value: Float) -> Float {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : standard
    }
}

public enum AppPath {
    /// Helpers live inside their app's bundle, so the outermost ".app" names the app the user knows.
    public static func outermostBundle(_ path: String) -> String? {
        guard let end = path.range(of: ".app/") else { return nil }
        return String(path[..<path.index(before: end.upperBound)])
    }
}
