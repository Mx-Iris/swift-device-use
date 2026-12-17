import DeviceUse
import Foundation
import FoundationToolbox
import Synchronization

/// What became of a request that used the pool.
enum PooledCommandOutcome<Result>: Sendable where Result: Sendable {
    /// The command ran. `connectionLost` when it failed in a way that leaves the device connection
    /// untrustworthy, so the background process must restart.
    case ran(Result, connectionLost: Bool)
    /// The command did not run, because the device's connection in this process went stale; the reason
    /// says why. The background process must restart.
    case connectionStale(reason: String)
    /// The command did not run, because its request was cancelled while it waited for the device.
    case cancelledBeforeRunning
}

/// The background process's sessions: one queue per device, whose requests run one at a time on a session
/// kept between requests (one per session configuration), so the device's remote HID service does not get
/// a new session per command.
///
/// A connection that goes bad is never replaced here: CoreDevice caches each capability's implementation
/// in the process for good, so a new `InputSession` in the same process would get the same dead connection
/// back (seen on a device: after `dtuhidd` restarted, a new session in the process logged "Returning cached
/// implementation" and its touches were dropped). Instead the slot is marked stale and the process
/// restarts, see ``DaemonRunResult``.
@Loggable(subsystem: loggingSubsystem)
actor DeviceSessionPool {
    /// Finds the device a `--device` argument names (`nil`: the only connected one), as
    /// `InputSession(device:)` does.
    typealias DeviceResolution = @Sendable (_ deviceArgument: String?) async throws -> DeviceDescription
    /// Starts a session with a device already found.
    typealias SessionStart = @Sendable (_ device: DeviceDescription, _ configuration: InputSession.Configuration) async throws -> InputSession

    /// The failures after which a device connection cannot be trusted any more.
    static let connectionLossCodes: Set<DeviceUseError.Code> = [.coreDeviceFailed, .deviceNotConnected, .inputUnavailable]

    private let resolveDevice: DeviceResolution
    private let startSession: SessionStart
    private let inputServiceCheck: InputServiceCheck?
    private var devicesByArgument: [String: DeviceDescription] = [:]
    private var slots: [UUID: DeviceSessionSlot] = [:]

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

    /// Runs `body` with a way to get the session for `deviceArgument`, which the command calls when it
    /// starts, so a failure to connect is reported like any other.
    ///
    /// The request waits until the requests before it on the same device are done, whatever their session
    /// configuration. A request cancelled meanwhile returns ``PooledCommandOutcome/cancelledBeforeRunning``
    /// without running `body`. Then, for a command that `sendsInput`, the device's connection is checked
    /// first (see ``InputServiceCheck``); a stale one returns
    /// ``PooledCommandOutcome/connectionStale(reason:)`` without running `body`. A device that cannot be
    /// found is left to the command to report: getting the session throws that error.
    nonisolated func withSession<Result: Sendable>(
        device deviceArgument: String?,
        configuration: InputSession.Configuration,
        sendsInput: Bool,
        failureRecorder: CommandFailureRecorder,
        _ body: (_ startSession: @escaping @Sendable () async throws -> InputSession) async throws -> Result
    ) async throws -> PooledCommandOutcome<Result> {
        let device: DeviceDescription
        do {
            device = try await self.device(named: deviceArgument)
        } catch {
            let resolutionError = error
            return .ran(try await body { throw resolutionError }, connectionLost: false)
        }
        let slot = await self.slot(for: device)
        await slot.waitForTurn()
        if Task.isCancelled {
            await slot.endTurn()
            return .cancelledBeforeRunning
        }
        if let reason = await slot.staleReason(checking: sendsInput ? inputServiceCheck : nil) {
            await slot.endTurn()
            return .connectionStale(reason: reason)
        }
        if Task.isCancelled {
            await slot.endTurn()
            return .cancelledBeforeRunning
        }
        let check = sendsInput ? inputServiceCheck : nil
        let provideSession: @Sendable () async throws -> InputSession = {
            try await slot.session(for: configuration, recordingInputServiceWith: check) {
                try await self.startSession(device, configuration)
            }
        }
        let result: Result
        do {
            result = try await body(provideSession)
        } catch {
            await finish(slot, failureRecorder: failureRecorder, inputServiceCheck: check)
            throw error
        }
        let connectionLost = await finish(slot, failureRecorder: failureRecorder, inputServiceCheck: check)
        return .ran(result, connectionLost: connectionLost)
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

    private func slot(for device: DeviceDescription) -> DeviceSessionSlot {
        if let slot = slots[device.coreDeviceIdentifier] {
            return slot
        }
        let slot = DeviceSessionSlot(device: device)
        slots[device.coreDeviceIdentifier] = slot
        return slot
    }

    /// Frees the device for the next request, after marking it stale when the command lost the connection,
    /// and, for a request that sent input while `dtuhidd`'s process was not known, reading it now (see
    /// ``DeviceSessionSlot/recordInputServiceAfterInput(checking:)``). Returns whether the connection was lost.
    @discardableResult
    private func finish(
        _ slot: DeviceSessionSlot, failureRecorder: CommandFailureRecorder, inputServiceCheck: InputServiceCheck?
    ) async -> Bool {
        let connectionLost = failureRecorder.codes.contains(where: Self.connectionLossCodes.contains)
        if connectionLost {
            #log(.info, "The connection to \(slot.device.name, privacy: .public) was lost; this process will restart")
            await slot.markStale(reason: "The connection to \(slot.device.name) was lost; device-use starts a new background process.")
        } else if let inputServiceCheck {
            await slot.recordInputServiceAfterInput(checking: inputServiceCheck)
        }
        await slot.endTurn()
        return connectionLost
    }
}

/// How the pool tells that the device's remote HID service, `dtuhidd`, restarted under an open session.
///
/// CoreDevice does not report it: a session whose `dtuhidd` exited goes on accepting input and every touch
/// is dropped without an error. So the pool reads `dtuhidd`'s process identifier when a session starts and,
/// before a command that sends input, again once ``recheckInterval`` has passed since the last reading; a
/// different one, or a reading that fails, marks the connection stale.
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

/// One device's sessions, one per session configuration, and the queue of requests waiting to use them.
///
/// The sessions share one connection to the device, because CoreDevice hands every session in a process
/// the same capability; so they share the queue, the staleness and the `dtuhidd` reading too.
@Loggable(subsystem: loggingSubsystem)
actor DeviceSessionSlot {
    private struct ConfigurationKey: Hashable {
        var settleDuration: Duration
        var frameInterval: Duration

        init(_ configuration: InputSession.Configuration) {
            settleDuration = configuration.settleDuration
            frameInterval = configuration.frameInterval
        }
    }

    nonisolated let device: DeviceDescription
    private var sessions: [ConfigurationKey: InputSession] = [:]
    /// Why the session's connection cannot be used any more; `nil` while it can.
    private var stale: String?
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
        sessions.values.first?.device.name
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

    /// Why the open session's connection cannot be used, after checking `dtuhidd` with
    /// `inputServiceCheck` when a reading is due; `nil` when it can, or when there is no session yet.
    func staleReason(checking inputServiceCheck: InputServiceCheck?) async -> String? {
        if let stale {
            return stale
        }
        guard !sessions.isEmpty, let inputServiceCheck, isCheckDue(inputServiceCheck) else {
            return nil
        }
        lastInputServiceCheck = .now
        do {
            let current = try await inputServiceCheck.processIdentifier(device.coreDeviceIdentifier.uuidString)
            if let known = inputServiceProcessIdentifier, current != known {
                markStale(reason: "The remote input service on \(device.name) restarted (dtuhidd \(known) → \(current.map(String.init) ?? "not running")); device-use starts a new background process.")
                return stale
            }
            inputServiceProcessIdentifier = current
            return nil
        } catch {
            markStale(reason: "Could not check the remote input service on \(device.name); device-use starts a new background process.")
            return stale
        }
    }

    /// The open session for `configuration`, or a new one from `start`. The device's first session records
    /// `dtuhidd`'s process identifier with `inputServiceCheck` as the one the connection is good for; later
    /// ones, with other configurations, share that connection and keep the reading.
    func session(
        for configuration: InputSession.Configuration,
        recordingInputServiceWith inputServiceCheck: InputServiceCheck?,
        startingWith start: @Sendable () async throws -> InputSession
    ) async throws -> InputSession {
        let key = ConfigurationKey(configuration)
        if let session = sessions[key] {
            return session
        }
        let isFirstSession = sessions.isEmpty
        let started = try await start()
        sessions[key] = started
        if isFirstSession, let inputServiceCheck {
            lastInputServiceCheck = .now
            inputServiceProcessIdentifier = try? await inputServiceCheck.processIdentifier(device.coreDeviceIdentifier.uuidString)
        }
        return started
    }

    /// After a request that sent input, reads `dtuhidd`'s process identifier when it is not known yet: it
    /// was not running when the session started (the first input started it, and the connection is bound to
    /// that one), or that reading failed. Taken later, at a check, a reading could already be a restarted
    /// `dtuhidd`'s, and the restart would never be noticed. A reading that fails marks the connection stale.
    func recordInputServiceAfterInput(checking inputServiceCheck: InputServiceCheck) async {
        guard stale == nil, !sessions.isEmpty, inputServiceProcessIdentifier == nil else {
            return
        }
        lastInputServiceCheck = .now
        do {
            inputServiceProcessIdentifier = try await inputServiceCheck.processIdentifier(device.coreDeviceIdentifier.uuidString)
        } catch {
            markStale(reason: "Could not check the remote input service on \(device.name); device-use starts a new background process.")
        }
    }

    func markStale(reason: String) {
        guard stale == nil else {
            return
        }
        #log(.info, "\(reason, privacy: .public)")
        stale = reason
    }

    private func isCheckDue(_ inputServiceCheck: InputServiceCheck) -> Bool {
        guard let lastInputServiceCheck else {
            return true
        }
        return ContinuousClock.now - lastInputServiceCheck >= inputServiceCheck.recheckInterval
    }
}
