import DeviceUse
import Synchronization
import Testing

/// An input transport that records every event with the time it was sent, as the device would receive it.
///
/// A test must take the recorded events with ``takeEvents()``; events still recorded when the transport is
/// released fail the test, so no input goes unchecked.
package final class RecordingInputTransport: InputTransport {
    package enum Event: Hashable, Sendable {
        case touch(TouchContacts, TouchPhase, at: Duration)
        case key(usage: UInt16, isDown: Bool, at: Duration)
        case button(consumerUsage: Int, isDown: Bool, at: Duration)
        case barrier(at: Duration)
    }

    private let clock: ImmediateClock
    private let failingTouchPhase: TouchPhase?
    private let failingKeyUsage: UInt16?
    private let recordedEvents = Mutex<[Event]>([])

    /// - Parameters:
    ///   - failingTouchPhase: Touches in this phase throw instead of being recorded, to test how a session
    ///     recovers from a failed delivery.
    ///   - failingKeyUsage: Key events with this usage throw instead of being recorded, likewise.
    package init(clock: ImmediateClock, failingTouchPhase: TouchPhase? = nil, failingKeyUsage: UInt16? = nil) {
        self.clock = clock
        self.failingTouchPhase = failingTouchPhase
        self.failingKeyUsage = failingKeyUsage
    }

    deinit {
        let leftoverEvents = recordedEvents.withLock { $0 }
        if !leftoverEvents.isEmpty {
            Issue.record("RecordingInputTransport was released with events nobody checked: \(leftoverEvents)")
        }
    }

    /// How many events are recorded and not yet taken, without taking them; for checking what had been sent
    /// at the moment some other dependency was called.
    package var pendingEventCount: Int {
        recordedEvents.withLock { $0.count }
    }

    /// Returns the events recorded so far and forgets them.
    package func takeEvents() -> [Event] {
        recordedEvents.withLock { events in
            defer { events.removeAll() }
            return events
        }
    }

    package func sendTouch(_ contacts: TouchContacts, phase: TouchPhase) async throws {
        if phase == failingTouchPhase {
            throw DeviceUseError(.coreDeviceFailed, "RecordingInputTransport was told to fail \(phase) touches.")
        }
        record(.touch(contacts, phase, at: clock.elapsed))
    }

    package func sendKey(usage: UInt16, isDown: Bool) async throws {
        if usage == failingKeyUsage {
            throw DeviceUseError(.coreDeviceFailed, "RecordingInputTransport was told to fail key usage \(usage).")
        }
        record(.key(usage: usage, isDown: isDown, at: clock.elapsed))
    }

    package func sendButton(consumerUsage: Int, isDown: Bool) async throws {
        record(.button(consumerUsage: consumerUsage, isDown: isDown, at: clock.elapsed))
    }

    package func sendBarrier() async {
        record(.barrier(at: clock.elapsed))
    }

    private func record(_ event: Event) {
        recordedEvents.withLock { $0.append(event) }
    }
}
