/// A point on the screen as fractions of its width and height, measured from the top-left corner of the
/// device's native portrait orientation. This is the coordinate space CoreDevice's digitizer expects.
package struct NormalizedPoint: Hashable, Sendable {
    package var horizontal: Double
    package var vertical: Double

    package init(horizontal: Double, vertical: Double) {
        self.horizontal = horizontal
        self.vertical = vertical
    }
}

/// The fingers on the screen at one moment: one for ordinary touches, two for pinch and rotate.
package struct TouchContacts: Hashable, Sendable {
    package var primary: NormalizedPoint
    package var secondary: NormalizedPoint?

    package init(primary: NormalizedPoint, secondary: NormalizedPoint? = nil) {
        self.primary = primary
        self.secondary = secondary
    }
}

/// Where a touch is in its lifetime.
package enum TouchPhase: Hashable, Sendable {
    case start
    case move
    case end
}

/// Delivers raw input events to one device.
///
/// `InputSession` turns gestures, keys and buttons into these events and owns all timing; a transport only
/// forwards each event. The live implementation is `CoreDeviceInputTransport`; tests use a recording fake.
package protocol InputTransport: Sendable {
    /// Sends the position of every finger on the screen in the given phase.
    func sendTouch(_ contacts: TouchContacts, phase: TouchPhase) async throws
    /// Sends a USB HID Keyboard/Keypad page (0x07) usage going down or up.
    func sendKey(usage: UInt16, isDown: Bool) async throws
    /// Sends a HID Consumer page (0x0C) usage going down or up.
    func sendButton(consumerUsage: Int, isDown: Bool) async throws
    /// Asks the device to process everything sent so far before anything sent later.
    func sendBarrier() async
}
