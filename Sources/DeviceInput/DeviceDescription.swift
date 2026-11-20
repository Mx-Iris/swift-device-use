import Foundation

/// A physical iPhone or iPad as CoreDevice knows it.
public struct DeviceDescription: Hashable, Sendable, Codable {
    /// The name the device's owner gave it.
    public var name: String
    /// The identifier CoreDevice and `devicectl` use for the device.
    public var coreDeviceIdentifier: UUID
    public var udid: String?
    /// The marketing name of the model, such as "iPhone 11".
    public var model: String?
    public var osVersion: String?
    /// Whether the device is connected right now.
    public var isConnected: Bool
    /// Whether the device currently offers remote touch, keyboard and hardware-button input. This requires a
    /// connection, Developer Mode and the developer disk image services.
    public var offersRemoteInput: Bool

    public init(
        name: String,
        coreDeviceIdentifier: UUID,
        udid: String? = nil,
        model: String? = nil,
        osVersion: String? = nil,
        isConnected: Bool,
        offersRemoteInput: Bool
    ) {
        self.name = name
        self.coreDeviceIdentifier = coreDeviceIdentifier
        self.udid = udid
        self.model = model
        self.osVersion = osVersion
        self.isConnected = isConnected
        self.offersRemoteInput = offersRemoteInput
    }
}

extension DeviceDescription {
    /// Describes a device from `devicectl list devices`; `nil` when its identifier is not a UUID.
    package init?(_ device: DevicectlDevice) {
        guard let coreDeviceIdentifier = UUID(uuidString: device.identifier) else {
            return nil
        }
        self.init(
            name: device.name ?? device.identifier,
            coreDeviceIdentifier: coreDeviceIdentifier,
            udid: device.properties?.hardware?.udid,
            model: device.properties?.hardware?.marketingName,
            osVersion: device.properties?.software?.osVersionNumber?.stringValue,
            isConnected: device.isConnected,
            offersRemoteInput: device.offersRemoteInput)
    }
}
