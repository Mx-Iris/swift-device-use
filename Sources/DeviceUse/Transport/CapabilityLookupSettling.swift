/// How long to wait after looking up a remote HID capability before sending input through it.
///
/// Every lookup opens a session with `dtuhidd`, the device's remote HID service. The session creates five
/// virtual HID services one after another and queues the events sent to each until `backboardd` has taken
/// it; when the connection closes first, the queued events are dropped and every call still succeeds.
///
/// Two things make the wait necessary:
///
/// - A capability looked up after another one on the same connection lost its first events even on a
///   freshly started device: on iOS 27.2.1 (iPhone 11) a swipe right after a Home press or a key press never
///   arrived, and neither did a Home press right after the touch capability had been looked up.
/// - `dtuhidd` never releases an administrative connection it opens to `backboardd` for each session, so
///   each later session's services are taken a little more slowly: on the same iPhone the virtual touch
///   screen was taken 36 ms after a session started when `dtuhidd` was new and 152 ms after about 110
///   sessions, longer than a tap command stays connected. From then on every tap was dropped.
///
/// Half a second covers both until roughly 450 sessions since `dtuhidd` started; restarting `dtuhidd` (or
/// the device) clears the leak. See `Documentations/Internal/CoreDeviceBinding.md`.
package enum CapabilityLookupSettling {
    /// The wait after every lookup, the first on a connection included.
    package static let settleDuration = Duration.milliseconds(500)

    /// Waits ``settleDuration`` with `sleep` after a lookup, then throws `CancellationError` when the task was
    /// cancelled meanwhile: the caller must not send through the capability then, or the first event of a
    /// gesture would go out after all and only be lifted again in its cleanup.
    package static func waitAfterLookup(
        sleeping sleep: (Duration) async throws -> Void = { duration in try await Task.sleep(for: duration) }
    ) async throws {
        try? await sleep(settleDuration)
        try Task.checkCancellation()
    }
}
