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
    /// Whether CoreDevice has a connection to the device right now. CoreDevice opens it on demand and closes
    /// it when the device is idle, so a device that is plugged in is often not connected; starting an input
    /// session connects it.
    public var isConnected: Bool
    /// Whether CoreDevice's last connection to the device went over a cable rather than the local network.
    /// This is a hint, not a cable sensor: CoreDevice may connect over the network to a device that is
    /// plugged in, and keeps the value after the device is unplugged.
    public var wasLastConnectedByCable: Bool
    /// Whether CoreDevice currently reports remote touch, keyboard and hardware-button input for the device.
    /// CoreDevice reports this only while connected, with Developer Mode on and the developer disk image
    /// services available.
    public var offersRemoteInput: Bool

    public init(
        name: String,
        coreDeviceIdentifier: UUID,
        udid: String? = nil,
        model: String? = nil,
        osVersion: String? = nil,
        isConnected: Bool,
        wasLastConnectedByCable: Bool = false,
        offersRemoteInput: Bool
    ) {
        self.name = name
        self.coreDeviceIdentifier = coreDeviceIdentifier
        self.udid = udid
        self.model = model
        self.osVersion = osVersion
        self.isConnected = isConnected
        self.wasLastConnectedByCable = wasLastConnectedByCable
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
            wasLastConnectedByCable: device.wasLastConnectedByCable,
            offersRemoteInput: device.offersRemoteInput)
    }
}
