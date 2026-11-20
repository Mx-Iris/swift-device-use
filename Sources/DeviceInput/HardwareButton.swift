/// A physical button on the device, identified by its HID Consumer page (0x0C) usage.
///
/// ```swift
/// try await session.press(.home)
/// try await session.press(.lock, forDuration: .seconds(3))
/// ```
public struct HardwareButton: Hashable, Sendable {
    /// The HID Consumer page usage the device receives.
    public let consumerUsage: Int

    /// A button not covered by the named ones, by its HID Consumer page (0x0C) usage.
    public init(consumerUsage: Int) {
        self.consumerUsage = consumerUsage
    }

    /// The Home button, or the home gesture on devices without one (Consumer usage Menu, 0x40).
    public static let home = HardwareButton(consumerUsage: 0x40)
    /// The side or top button that locks the device (Consumer usage Power, 0x30).
    public static let lock = HardwareButton(consumerUsage: 0x30)
    /// Siri (Consumer usage Voice Command, 0xCF).
    public static let siri = HardwareButton(consumerUsage: 0xCF)
    /// Play/Pause (Consumer usage 0xCD).
    public static let playPause = HardwareButton(consumerUsage: 0xCD)
    /// Volume up (Consumer usage Volume Increment, 0xE9).
    public static let volumeUp = HardwareButton(consumerUsage: 0xE9)
    /// Volume down (Consumer usage Volume Decrement, 0xEA).
    public static let volumeDown = HardwareButton(consumerUsage: 0xEA)
}

extension HardwareButton: CustomStringConvertible {
    public var description: String {
        switch self {
        case .home: "home"
        case .lock: "lock"
        case .siri: "siri"
        case .playPause: "play-pause"
        case .volumeUp: "volume-up"
        case .volumeDown: "volume-down"
        default: "consumer usage 0x\(String(consumerUsage, radix: 16, uppercase: true))"
        }
    }
}
