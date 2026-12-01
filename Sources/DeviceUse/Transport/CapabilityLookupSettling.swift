/// How long to wait after looking up a remote HID capability before sending input through it.
///
/// The device drops the first events a capability sends right after it is looked up, unless it was the first
/// capability looked up on the connection. On iOS 27.2.1 (iPhone 11) a swipe right after a Home press or a
/// key press never arrived, and neither did a Home press right after the touch capability had been looked
/// up, although every call succeeded. Half a second between the lookup and the first event was enough. The
/// first lookup needs no wait, so a command that sends one kind of input pays nothing.
package struct CapabilityLookupSettling: Sendable {
    /// The wait after every lookup but the first.
    package static let settleDuration = Duration.milliseconds(500)

    private var lookedUpCapabilityCount = 0

    package init() {}

    /// Records one capability lookup and returns how long to wait before sending through that capability.
    package mutating func recordLookup() -> Duration {
        defer { lookedUpCapabilityCount += 1 }
        return lookedUpCapabilityCount == 0 ? .zero : Self.settleDuration
    }
}
