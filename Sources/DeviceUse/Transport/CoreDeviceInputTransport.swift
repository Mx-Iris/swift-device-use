// The only file in the package that talks to the private CoreDevice framework. Its declarations come from
// the hand-written interface in Frameworks/CoreDevice.xcframework; the real framework is installed by Xcode.
@preconcurrency internal import CoreDevice
import Foundation
import os.log
import FoundationToolbox

/// Delivers input through CoreDevice's remote HID capabilities, the channel Xcode's Device Hub uses for
/// mouse and keyboard input on a physical device.
///
/// The capability implementations (`IndigoHIDDigitizer`, `UniversalHIDKeyboard`, `IndigoHIDButton` on
/// iOS 27) are looked up the first time each kind of input is sent and kept for the life of the transport.
/// Every lookup waits before its first event; see ``CapabilityLookupSettling``.
@Loggable(subsystem: loggingSubsystem)
actor CoreDeviceInputTransport: InputTransport {
    private let remoteDevice: RemoteDevice
    private var digitizer: (any HIDDigitizer)?
    private var keyboard: (any HIDKeyboard)?
    private var buttons: (any HIDButton)?

    /// Finds the device CoreDevice knows under `coreDeviceIdentifier`.
    init(coreDeviceIdentifier: UUID) async throws {
        let deviceManager = DeviceManager.shared
        await deviceManager.awaitFullInitialization()
        guard let remoteDevice = deviceManager.devices[coreDeviceIdentifier] else {
            throw DeviceUseError(
                .deviceNotConnected,
                "CoreDevice has no device with identifier \(coreDeviceIdentifier). Connect the device with a cable and unlock it.")
        }
        // CoreDevice closes the tunnel to an idle device; open it now so the first event does not wait or fail.
        do {
            try await remoteDevice.connect()
        } catch {
            throw DeviceUseError(
                .deviceNotConnected,
                "CoreDevice could not connect to the device (\(error)). Connect it with a cable, unlock it and trust this Mac.")
        }
        self.remoteDevice = remoteDevice
        #log(.info, "Connected to CoreDevice device \(coreDeviceIdentifier.uuidString, privacy: .public)")
    }

    func sendTouch(_ contacts: TouchContacts, phase: TouchPhase) async throws {
        let digitizer = try await digitizerImplementation()
        let eventType: DigitizerEventType = switch phase {
        case .start: .start
        case .move: .position
        case .end: .end
        }
        try forwardingCoreDeviceErrors("send a touch") {
            try digitizer.send(
                pointOne: DigitizerPoint(contacts.primary),
                pointTwo: contacts.secondary.map(DigitizerPoint.init),
                eventType: eventType,
                edge: .none,
                target: .mainScreen)
        }
    }

    func sendKey(usage: UInt16, isDown: Bool) async throws {
        let keyboard = try await keyboardImplementation()
        try forwardingCoreDeviceErrors("send a key") {
            try keyboard.send(key: HIDKeyboardUsageCode(rawValue: usage), state: isDown ? .down : .up)
        }
    }

    func sendButton(consumerUsage: Int, isDown: Bool) async throws {
        let buttons = try await buttonImplementation()
        try forwardingCoreDeviceErrors("press a button") {
            try buttons.sendCustomButton(usagePage: 0x0C, usageCode: consumerUsage, state: isDown ? .down : .up)
        }
    }

    func sendBarrier() async {
        digitizer?.sendBarrier()
        keyboard?.sendBarrier()
        buttons?.sendBarrier()
    }

    // MARK: - Capability lookup

    private func digitizerImplementation() async throws -> any HIDDigitizer {
        if let digitizer {
            return digitizer
        }
        let implementation = try await lookUpImplementation(named: "touch") {
            try await $0.implementation(for: CapabilityStaticMember<DigitizerHIDCapability>())
        }
        digitizer = implementation
        return implementation
    }

    private func keyboardImplementation() async throws -> any HIDKeyboard {
        if let keyboard {
            return keyboard
        }
        let implementation = try await lookUpImplementation(named: "keyboard") {
            try await $0.implementation(for: CapabilityStaticMember<KeyboardHIDCapability>())
        }
        keyboard = implementation
        return implementation
    }

    private func buttonImplementation() async throws -> any HIDButton {
        if let buttons {
            return buttons
        }
        let implementation = try await lookUpImplementation(named: "hardware button") {
            try await $0.implementation(for: CapabilityStaticMember<ButtonHIDCapability>())
        }
        buttons = implementation
        return implementation
    }

    // Each caller names its capability type concretely: CoreDevice's conformances are nonisolated, which the
    // compiler can only see for a concrete type, not for a generic parameter.
    private func lookUpImplementation<Implementation>(
        named inputKind: String,
        _ lookUp: (RemoteDevice) async throws -> Implementation
    ) async throws -> Implementation {
        let implementation: Implementation
        do {
            implementation = try await lookUp(remoteDevice)
        } catch is CancellationError {
            // Not a sign the device lacks the input: the connection is fine, the request went away.
            throw CancellationError()
        } catch {
            throw DeviceUseError(
                .inputUnavailable,
                "The device does not offer remote \(inputKind) input (\(error)). Turn on Developer Mode and let Xcode mount the developer disk image.")
        }
        #log(.info, "Using \(String(describing: type(of: implementation)), privacy: .public) for \(inputKind, privacy: .public) input")
        // Throws when the request was cancelled during the wait; the caller then does not keep the
        // capability, so the next request waits again before its first event.
        try await CapabilityLookupSettling.waitAfterLookup()
        return implementation
    }

    private func forwardingCoreDeviceErrors(_ action: String, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            throw DeviceUseError(.coreDeviceFailed, "CoreDevice could not \(action): \(error)")
        }
    }
}

extension DigitizerPoint {
    fileprivate init(_ point: NormalizedPoint) {
        self.init(x: point.horizontal, y: point.vertical)
    }
}
