import Synchronization

/// A clock whose `sleep` returns at once after moving its own time forward, so timed input sequences run
/// instantly in tests and the test can still read how much time the code under test waited.
package final class ImmediateClock: Clock {
    package struct Instant: InstantProtocol {
        package var offset: Duration

        package init(offset: Duration) {
            self.offset = offset
        }

        package func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        package func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        package static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    private let currentOffset = Mutex(Duration.zero)

    package init() {}

    package var now: Instant {
        Instant(offset: currentOffset.withLock { $0 })
    }

    package var minimumResolution: Duration {
        .zero
    }

    /// Time elapsed since the clock was created.
    package var elapsed: Duration {
        currentOffset.withLock { $0 }
    }

    /// Moves the clock's time forward by `duration`, as if work outside a sleep took that long, such as a
    /// screenshot on a device.
    package func advance(by duration: Duration) {
        currentOffset.withLock { offset in
            offset += duration
        }
    }

    package func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()
        currentOffset.withLock { offset in
            offset = max(offset, deadline.offset)
        }
    }
}
