import Foundation

/// One touch event and when to send it, measured from the start of the gesture.
package struct TimedTouch: Hashable, Sendable {
    package var offset: Duration
    package var contacts: TouchContacts
    package var phase: TouchPhase

    package init(offset: Duration, contacts: TouchContacts, phase: TouchPhase) {
        self.offset = offset
        self.contacts = contacts
        self.phase = phase
    }
}

/// Turns gestures into timed touch events. Pure: it decides what to send and when, nothing else.
package enum GesturePlanner {
    /// How long a tap keeps the finger down; long enough for every control to see a touch, short enough
    /// not to count as a long press.
    package static let tapHoldDuration = Duration.milliseconds(80)

    package static func tap(at point: NormalizedPoint) -> [TimedTouch] {
        press(at: point, duration: tapHoldDuration)
    }

    package static func press(at point: NormalizedPoint, duration: Duration) -> [TimedTouch] {
        let contacts = TouchContacts(primary: point)
        return [
            TimedTouch(offset: .zero, contacts: contacts, phase: .start),
            TimedTouch(offset: duration, contacts: contacts, phase: .end),
        ]
    }

    /// Moves one finger in a straight line, reporting its position once per `frameInterval`, and lifts it
    /// at the destination when `duration` has passed.
    package static func swipe(
        from origin: NormalizedPoint,
        to destination: NormalizedPoint,
        duration: Duration,
        frameInterval: Duration
    ) -> [TimedTouch] {
        movement(duration: duration, frameInterval: frameInterval) { fraction in
            TouchContacts(primary: origin.interpolated(towards: destination, fraction: fraction))
        }
    }

    /// The largest distance from the center to either finger at the start or end of a pinch, as a fraction of
    /// the screen width.
    package static let pinchOuterRadius = 0.3
    /// The distance from the center to each finger during a rotation, as a fraction of the screen width.
    package static let rotationRadius = 0.2
    /// Two-finger gestures closer to the screen edge than this, as a fraction of the screen width, have no
    /// room for the fingers.
    package static let minimumTwoFingerRadius = 0.02

    /// Places two fingers on a horizontal line through `center` and moves them apart (`scale` above 1) or
    /// together (`scale` below 1) until their distance has changed by `scale`.
    package static func pinch(
        around center: NormalizedPoint,
        scale: Double,
        duration: Duration,
        frameInterval: Duration
    ) throws -> [TimedTouch] {
        let roomToEdge = min(center.horizontal, 1 - center.horizontal)
        let outerRadius = min(pinchOuterRadius, roomToEdge)
        let startRadius = scale >= 1 ? outerRadius / scale : outerRadius
        let endRadius = startRadius * scale
        guard min(startRadius, endRadius) >= minimumTwoFingerRadius else {
            throw DeviceInputError(
                .locationOutOfBounds,
                "A pinch by \(scale) around (\(center.horizontal), \(center.vertical)) leaves no room between the fingers or to the screen edge.")
        }
        return movement(duration: duration, frameInterval: frameInterval) { fraction in
            let radius = startRadius + (endRadius - startRadius) * fraction
            return TouchContacts(
                primary: NormalizedPoint(horizontal: center.horizontal - radius, vertical: center.vertical),
                secondary: NormalizedPoint(horizontal: center.horizontal + radius, vertical: center.vertical))
        }
    }

    /// Places two fingers on opposite sides of `center` and turns them around it by `radians`, clockwise on
    /// screen for positive angles.
    ///
    /// - Parameter widthToHeightRatio: The screen's pixel width divided by its pixel height, so the fingers
    ///   follow a circle in pixels rather than an ellipse in fractions of the screen.
    package static func rotate(
        around center: NormalizedPoint,
        by radians: Double,
        widthToHeightRatio: Double,
        duration: Duration,
        frameInterval: Duration
    ) throws -> [TimedTouch] {
        let verticalRoom = min(center.vertical, 1 - center.vertical) / widthToHeightRatio
        let radius = min(rotationRadius, center.horizontal, 1 - center.horizontal, verticalRoom)
        guard radius >= minimumTwoFingerRadius else {
            throw DeviceInputError(
                .locationOutOfBounds,
                "A rotation around (\(center.horizontal), \(center.vertical)) is too close to the screen edge.")
        }
        return movement(duration: duration, frameInterval: frameInterval) { fraction in
            let angle = radians * fraction
            let horizontalOffset = radius * cos(angle)
            let verticalOffset = radius * sin(angle) * widthToHeightRatio
            return TouchContacts(
                primary: NormalizedPoint(
                    horizontal: center.horizontal - horizontalOffset, vertical: center.vertical - verticalOffset),
                secondary: NormalizedPoint(
                    horizontal: center.horizontal + horizontalOffset, vertical: center.vertical + verticalOffset))
        }
    }

    /// Touches down at `contactsAt(0)`, reports `contactsAt(fraction)` once per `frameInterval` until
    /// `duration` has passed, and lifts at `contactsAt(1)`.
    private static func movement(
        duration: Duration,
        frameInterval: Duration,
        contactsAt: (_ fraction: Double) -> TouchContacts
    ) -> [TimedTouch] {
        let stepCount = max(1, Int((duration / frameInterval).rounded()))
        var touches = [TimedTouch(offset: .zero, contacts: contactsAt(0), phase: .start)]
        for stepIndex in 1...stepCount {
            let fraction = Double(stepIndex) / Double(stepCount)
            touches.append(TimedTouch(offset: duration * fraction, contacts: contactsAt(fraction), phase: .move))
        }
        touches.append(TimedTouch(offset: duration, contacts: contactsAt(1), phase: .end))
        return touches
    }
}

extension NormalizedPoint {
    package func interpolated(towards destination: NormalizedPoint, fraction: Double) -> NormalizedPoint {
        NormalizedPoint(
            horizontal: horizontal + (destination.horizontal - horizontal) * fraction,
            vertical: vertical + (destination.vertical - vertical) * fraction)
    }
}
