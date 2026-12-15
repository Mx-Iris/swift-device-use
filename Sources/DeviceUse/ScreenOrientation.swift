/// The orientation a screenshot was taken in, which is the frame coordinates read off it are measured in.
///
/// The names follow ``DeviceOrientation`` (UIKit's `UIDeviceOrientation`): `landscapeLeft` is the device
/// turned so its top edge is on the left. UIKit's `UIInterfaceOrientation` names the same pose
/// `landscapeRight`.
///
/// Unlike ``DeviceOrientation`` there is no face-up or face-down value: a device lying flat does not say
/// which way its screen is turned.
public enum ScreenOrientation: String, Hashable, Sendable, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight

    /// The screen orientation of a device held in `deviceOrientation`; `nil` for `faceUp` and `faceDown`,
    /// which do not say which way the screen is turned.
    public init?(_ deviceOrientation: DeviceOrientation) {
        switch deviceOrientation {
        case .portrait: self = .portrait
        case .portraitUpsideDown: self = .portraitUpsideDown
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        case .faceUp, .faceDown: return nil
        }
    }

    /// The orientation of an interface turned `degrees` clockwise from the native one, as a display reports
    /// it: 0 portrait, 90 landscape-right, 180 portrait-upside-down, 270 landscape-left; `nil` otherwise.
    public init?(rotationFromNativeOrientation degrees: Int) {
        switch degrees {
        case 0: self = .portrait
        case 90: self = .landscapeRight
        case 180: self = .portraitUpsideDown
        case 270: self = .landscapeLeft
        default: return nil
        }
    }

    /// Whether the screen is turned a quarter from portrait, so a screenshot's width and height swap.
    var isLandscape: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }
}

extension ScreenOrientation: CustomStringConvertible {
    /// The name the `device-use` command line uses, such as `landscape-left`.
    public var description: String {
        switch self {
        case .portrait: "portrait"
        case .portraitUpsideDown: "portrait-upside-down"
        case .landscapeLeft: "landscape-left"
        case .landscapeRight: "landscape-right"
        }
    }
}
