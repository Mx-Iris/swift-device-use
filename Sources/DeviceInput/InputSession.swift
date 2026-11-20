import Foundation
import os.log
import FoundationToolbox

/// Sends touch, keyboard and hardware-button input to one connected iPhone or iPad.
///
/// ```swift
/// let session = try await InputSession(device: "JH's iPhone")
/// try await session.tap(at: .pixels(x: 509, y: 818))
/// try await session.swipe(from: .normalized(x: 0.85, y: 0.5), to: .normalized(x: 0.15, y: 0.5))
/// ```
///
/// Input goes through CoreDevice's remote HID capabilities, the channel Xcode's Device Hub uses. The device
/// must be connected by cable, unlocked and in Developer Mode, with the developer disk image mounted.
///
/// Every method returns once the device has the input: it ends with a barrier and waits
/// ``Configuration/settleDuration``, so a short-lived process can exit right after a call without losing
/// events. Calls on one session run one after another.
@Loggable(subsystem: loggingSubsystem)
public actor InputSession {
    public struct Configuration: Sendable {
        /// How long each method waits after its final barrier, so the device consumes every event before
        /// the call returns.
        public var settleDuration: Duration = .milliseconds(100)
        /// How often a moving finger reports its position.
        public var frameInterval: Duration = .milliseconds(16)

        public init() {}
    }

    /// The device this session drives.
    public nonisolated let device: DeviceDescription
    /// The size of the device's primary screen when the session started.
    public nonisolated let screen: ScreenGeometry

    private let transport: any InputTransport
    private let devicectl: DevicectlClient
    private let configuration: Configuration
    private let clock: any Clock<Duration>

    /// Starts a session with a connected physical device.
    ///
    /// - Parameter identifier: A CoreDevice identifier, UDID, ECID, serial number or device name, matched
    ///   like `devicectl --device`. `nil` chooses the only connected physical device.
    public init(device identifier: String? = nil, configuration: Configuration = Configuration()) async throws {
        let devicectl = DevicectlClient.live
        let resolvedDevice = try DeviceResolver.resolve(identifier, among: try await devicectl.listDevices())
        guard let description = DeviceDescription(resolvedDevice) else {
            throw DeviceInputError(.devicectlFailed, "devicectl reported a device identifier that is not a UUID: \(resolvedDevice.identifier).")
        }
        guard description.offersRemoteInput else {
            throw DeviceInputError(
                .inputUnavailable,
                "\(description.name) does not offer remote input. Unlock it, turn on Developer Mode and let Xcode mount the developer disk image.")
        }
        let screen = try await devicectl.primaryDisplayGeometry(ofDevice: resolvedDevice.identifier)
        let transport = try await CoreDeviceInputTransport(coreDeviceIdentifier: description.coreDeviceIdentifier)
        self.init(
            device: description,
            screen: screen,
            transport: transport,
            devicectl: devicectl,
            configuration: configuration,
            clock: ContinuousClock())
        #log(.info, "Input session started with \(description.name, privacy: .public), screen \(screen.pixelWidth) × \(screen.pixelHeight) px")
    }

    package init(
        device: DeviceDescription,
        screen: ScreenGeometry,
        transport: any InputTransport,
        devicectl: DevicectlClient,
        configuration: Configuration = Configuration(),
        clock: any Clock<Duration>
    ) {
        self.device = device
        self.screen = screen
        self.transport = transport
        self.devicectl = devicectl
        self.configuration = configuration
        self.clock = clock
    }

    /// Every physical iPhone and iPad CoreDevice knows, connected or not.
    public static func availableDevices() async throws -> [DeviceDescription] {
        try await DevicectlClient.live.listDevices()
            .filter(\.isPhysical)
            .compactMap(DeviceDescription.init)
    }

    // MARK: - Touch

    /// Touches the screen briefly at `location`.
    public func tap(at location: ScreenLocation) async throws {
        let point = try screen.normalizedPoint(for: location)
        try await perform(GesturePlanner.tap(at: point))
        #log(.info, "Tapped at \(location.description, privacy: .public)")
    }

    /// Touches the screen at `location` and holds for `duration`, as a long press.
    public func press(at location: ScreenLocation, forDuration duration: Duration) async throws {
        precondition(duration > .zero, "A press must last longer than zero.")
        let point = try screen.normalizedPoint(for: location)
        try await perform(GesturePlanner.press(at: point, duration: duration))
        #log(.info, "Pressed at \(location.description, privacy: .public) for \(duration.description, privacy: .public)")
    }

    /// Moves one finger from `start` to `end` in a straight line over `duration`.
    public func swipe(from start: ScreenLocation, to end: ScreenLocation, duration: Duration = .milliseconds(300)) async throws {
        precondition(duration > .zero, "A swipe must last longer than zero.")
        let origin = try screen.normalizedPoint(for: start)
        let destination = try screen.normalizedPoint(for: end)
        try await perform(GesturePlanner.swipe(
            from: origin, to: destination, duration: duration, frameInterval: configuration.frameInterval))
        #log(.info, "Swiped from \(start.description, privacy: .public) to \(end.description, privacy: .public)")
    }

    // MARK: - Delivery

    private func perform(_ touches: [TimedTouch]) async throws {
        var elapsed = Duration.zero
        var lastSentTouch: TimedTouch?
        do {
            for touch in touches {
                if touch.offset > elapsed {
                    try await clock.sleep(for: touch.offset - elapsed)
                    elapsed = touch.offset
                }
                try await transport.sendTouch(touch.contacts, phase: touch.phase)
                lastSentTouch = touch
            }
        } catch {
            // Never leave a finger on the screen: a touch that started must end, even when the gesture failed.
            if let lastSentTouch, lastSentTouch.phase != .end {
                try? await transport.sendTouch(lastSentTouch.contacts, phase: .end)
            }
            await settle()
            throw error
        }
        await settle()
    }

    /// Makes sure the device has everything sent so far before the caller continues.
    private func settle() async {
        await transport.sendBarrier()
        try? await clock.sleep(for: configuration.settleDuration)
    }
}
