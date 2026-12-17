import DeviceUse
import Foundation
import FoundationToolbox
import Synchronization

/// The background process's sessions: one per device and session configuration, used by one request at a
/// time, kept between requests so the device's remote HID service does not get a new session per command.
@Loggable(subsystem: loggingSubsystem)
actor DeviceSessionPool {
    /// Finds the device a `--device` argument names (`nil`: the only connected one), as
    /// `InputSession(device:)` does.
    typealias DeviceResolution = @Sendable (_ deviceArgument: String?) async throws -> DeviceDescription
    /// Starts a session with a device already found.
    typealias SessionStart = @Sendable (_ device: DeviceDescription, _ configuration: InputSession.Configuration) async throws -> InputSession

    /// The failures after which a session's connection cannot be trusted, so it is dropped and the next
    /// request starts a new one.
    static let connectionLossCodes: Set<DeviceUseError.Code> = [.coreDeviceFailed, .deviceNotConnected, .inputUnavailable]

    private struct SlotKey: Hashable {
        var coreDeviceIdentifier: UUID
        var settleDuration: Duration
        var frameInterval: Duration
    }

    private let resolveDevice: DeviceResolution
    private let startSession: SessionStart
    private let inputServiceCheck: InputServiceCheck?
    private var devicesByArgument: [String: DeviceDescription] = [:]
    private var slots: [SlotKey: DeviceSessionSlot] = [:]

    /// - Parameter inputServiceCheck: How a session whose device's remote HID service restarted is told;
    ///   `nil` never checks.
    init(resolveDevice: @escaping DeviceResolution, startSession: @escaping SessionStart, inputServiceCheck: InputServiceCheck? = nil) {
        self.resolveDevice = resolveDevice
        self.startSession = startSession
        self.inputServiceCheck = inputServiceCheck
    }

    /// The pool the background process uses: devices found through devicectl, sessions started with
    /// `InputSession(device:configuration:)`.
    static func live() -> DeviceSessionPool {
        DeviceSessionPool(
            resolveDevice: { deviceArgument in
                let device = try DeviceResolver.resolve(deviceArgument, among: try await DevicectlClient.live.listDevices())
                guard let description = DeviceDescription(device) else {
                    throw DeviceUseError(.devicectlFailed, "devicectl reported a device identifier that is not a UUID: \(device.identifier).")
                }
                return description
            },
            startSession: { device, configuration in
                try await InputSession(device: device.coreDeviceIdentifier.uuidString, configuration: configuration)
            },
            inputServiceCheck: .live)
    }

    /// Runs `body` with a way to get the session for `deviceArgument`, for commands that call it when they
    /// start, so a failure to find the device or to connect is reported like any other.
    ///
    /// Getting the session waits until the requests before it on the same device are done, and starts the
    /// session when there is none. For a command that `sendsInput`, a session whose device's remote HID
    /// service has restarted since is replaced first (see ``InputServiceCheck``). When `body` ends, the
    /// device is free for the next request; a session whose command failed with one of
    /// ``connectionLossCodes`` (recorded in `failureRecorder`) is dropped.
    nonisolated func withSession<Result>(
        device deviceArgument: String?,
        configuration: InputSession.Configuration,
        sendsInput: Bool,
        failureRecorder: CommandFailureRecorder,
        _ body: (_ startSession: @escaping @Sendable () async throws -> InputSession) async throws -> Result
    ) async throws -> Result {
        let turn = SessionTurn()
        let provideSession: @Sendable () async throws -> InputSession = {
            let device = try await self.device(named: deviceArgument)
            let slot = await self.slot(for: device, configuration: configuration)
            await slot.waitForTurn()
            turn.hold(slot)
            return try await slot.session(
                checking: sendsInput ? self.inputServiceCheck : nil,
                startingWith: { try await self.startSession(device, configuration) })
        }
        do {
            let result = try await body(provideSession)
            await finish(turn, failureRecorder: failureRecorder)
            return result
        } catch {
            await finish(turn, failureRecorder: failureRecorder)
            throw error
        }
    }

    /// The names of the devices with a session open now.
    func deviceNames() async -> [String] {
        var names: [String] = []
        for slot in slots.values {
            if let name = await slot.deviceName, !names.contains(name) {
                names.append(name)
            }
        }
        return names.sorted()
    }

    private func device(named deviceArgument: String?) async throws -> DeviceDescription {
        if let deviceArgument, let device = devicesByArgument[deviceArgument] {
            return device
        }
        let device = try await resolveDevice(deviceArgument)
        if let deviceArgument {
            devicesByArgument[deviceArgument] = device
        }
        return device
    }

    private func slot(for device: DeviceDescription, configuration: InputSession.Configuration) -> DeviceSessionSlot {
        let key = SlotKey(
            coreDeviceIdentifier: device.coreDeviceIdentifier,
            settleDuration: configuration.settleDuration,
            frameInterval: configuration.frameInterval)
        if let slot = slots[key] {
            return slot
        }
        let slot = DeviceSessionSlot(device: device)
        slots[key] = slot
        return slot
    }

    private func finish(_ turn: SessionTurn, failureRecorder: CommandFailureRecorder) async {
        guard let slot = turn.release() else {
            return
        }
        if failureRecorder.codes.contains(where: Self.connectionLossCodes.contains) {
            #log(.info, "Dropping the session with \(slot.device.name, privacy: .public) after a connection failure")
            await slot.dropSession()
            let identifier = slot.device.coreDeviceIdentifier
            devicesByArgument = devicesByArgument.filter { _, device in device.coreDeviceIdentifier != identifier }
        }
        await slot.endTurn()
    }
}

/// How the pool tells that the device's remote HID service, `dtuhidd`, restarted under an open session.
///
/// CoreDevice does not report it: a session whose `dtuhidd` exited goes on accepting input and every touch
/// is dropped without an error. So the pool reads `dtuhidd`'s process identifier when a session starts and,
/// before a command that sends input, again once ``recheckInterval`` has passed since the last reading; a
/// different one, or a reading that fails, replaces the session.
struct InputServiceCheck: Sendable {
    /// Reads `dtuhidd`'s process identifier on a device; `nil` when it is not running.
    var processIdentifier: @Sendable (_ coreDeviceIdentifier: String) async throws -> Int32?
    /// How long a reading stays good; a reading takes about 0.4 seconds.
    var recheckInterval: Duration = .seconds(30)

    /// Reads it through devicectl's process list.
    static let live = InputServiceCheck(processIdentifier: { coreDeviceIdentifier in
        try await DevicectlClient.live.processIdentifier(ofExecutableNamed: "dtuhidd", ofDevice: coreDeviceIdentifier)
    })
}

/// One device's session and the queue of requests waiting to use it.
@Loggable(subsystem: loggingSubsystem)
actor DeviceSessionSlot {
    nonisolated let device: DeviceDescription
    private var session: InputSession?
    /// `dtuhidd`'s process identifier when the session was last known good; `nil` when not known yet, as
    /// when it was not running before the session's first input started it.
    private var inputServiceProcessIdentifier: Int32?
    private var lastInputServiceCheck: ContinuousClock.Instant?
    private var isTaken = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(device: DeviceDescription) {
        self.device = device
    }

    /// The device's name while a session is open.
    var deviceName: String? {
        session?.device.name
    }

    /// Returns once the requests that asked before are done; the caller then has the device until
    /// ``endTurn()``.
    func waitForTurn() async {
        guard isTaken else {
            isTaken = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    /// Hands the device to the next waiting request, if any.
    func endTurn() {
        if waiters.isEmpty {
            isTaken = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    /// The open session, or a new one from `start` when there is none or, with `inputServiceCheck`, when the
    /// device's remote HID service has restarted since the session last used it.
    func session(
        checking inputServiceCheck: InputServiceCheck?,
        startingWith start: @Sendable () async throws -> InputSession
    ) async throws -> InputSession {
        if let session, let inputServiceCheck, isCheckDue(inputServiceCheck) {
            lastInputServiceCheck = .now
            do {
                let current = try await inputServiceCheck.processIdentifier(device.coreDeviceIdentifier.uuidString)
                if let known = inputServiceProcessIdentifier, current != known {
                    #log(.info, "dtuhidd on \(self.device.name, privacy: .public) changed from \(known) to \(current.map(String.init) ?? "none", privacy: .public); starting a new session")
                    dropSession()
                    let started = try await startNewSession(with: start)
                    inputServiceProcessIdentifier = current
                    return started
                }
                inputServiceProcessIdentifier = current
                return session
            } catch {
                #log(.info, "Could not read dtuhidd on \(self.device.name, privacy: .public); starting a new session")
                dropSession()
                return try await startNewSession(with: start)
            }
        }
        if let session {
            return session
        }
        let started = try await startNewSession(with: start)
        if let inputServiceCheck {
            lastInputServiceCheck = .now
            inputServiceProcessIdentifier = try? await inputServiceCheck.processIdentifier(device.coreDeviceIdentifier.uuidString)
        }
        return started
    }

    func dropSession() {
        session = nil
        inputServiceProcessIdentifier = nil
        lastInputServiceCheck = nil
    }

    private func startNewSession(with start: @Sendable () async throws -> InputSession) async throws -> InputSession {
        let started = try await start()
        session = started
        return started
    }

    private func isCheckDue(_ inputServiceCheck: InputServiceCheck) -> Bool {
        guard let lastInputServiceCheck else {
            return true
        }
        return ContinuousClock.now - lastInputServiceCheck >= inputServiceCheck.recheckInterval
    }
}

/// The slot a request is holding, if it got that far.
final class SessionTurn: Sendable {
    private let heldSlot = Synchronization.Mutex<DeviceSessionSlot?>(nil)

    func hold(_ slot: DeviceSessionSlot) {
        heldSlot.withLock { $0 = slot }
    }

    /// The held slot, no longer held.
    func release() -> DeviceSessionSlot? {
        heldSlot.withLock { slot in
            defer { slot = nil }
            return slot
        }
    }
}
