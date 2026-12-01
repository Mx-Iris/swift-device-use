/// A physical orientation of the device, named as UIKit's `UIDeviceOrientation` names them.
///
/// The raw values are the names `devicectl device orientation` uses.
public enum DeviceOrientation: String, Hashable, Sendable, CaseIterable {
    case portrait
    case portraitUpsideDown
    case landscapeLeft
    case landscapeRight
    case faceUp
    case faceDown
}
