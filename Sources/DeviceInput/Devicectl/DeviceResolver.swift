/// Picks the device an input session should drive.
///
/// An identifier matches a physical device by its CoreDevice identifier, UDID, ECID (decimal or `0x`
/// hexadecimal), serial number or name, the same identifiers `devicectl --device` accepts. Simulators and
/// virtual machines never match.
package enum DeviceResolver {
    package static func resolve(_ identifier: String?, among devices: [DevicectlDevice]) throws -> DevicectlDevice {
        let physicalDevices = devices.filter(\.isPhysical)

        guard let identifier else {
            let connectedDevices = physicalDevices.filter(\.isConnected)
            switch connectedDevices.count {
            case 1:
                return connectedDevices[0]
            case 0:
                throw DeviceInputError(.deviceNotFound, "No physical device is connected. Connect an iPhone or iPad with a cable and unlock it.")
            default:
                throw DeviceInputError(
                    .multipleDevicesMatched,
                    "Several physical devices are connected: \(describe(connectedDevices)). Choose one by name, UDID or CoreDevice identifier.")
            }
        }

        let matchingDevices = physicalDevices.filter { matches(identifier, $0) }
        switch matchingDevices.count {
        case 0:
            throw DeviceInputError(.deviceNotFound, "No physical device matches \"\(identifier)\".")
        case 1:
            let device = matchingDevices[0]
            guard device.isConnected else {
                throw DeviceInputError(
                    .deviceNotConnected,
                    "\(device.name ?? identifier) is paired but not connected. Connect it with a cable and unlock it.")
            }
            return device
        default:
            throw DeviceInputError(
                .multipleDevicesMatched,
                "\"\(identifier)\" matches several devices: \(describe(matchingDevices)). Use a UDID or CoreDevice identifier instead.")
        }
    }

    private static func matches(_ identifier: String, _ device: DevicectlDevice) -> Bool {
        let hardware = device.properties?.hardware
        if device.identifier.caseInsensitiveCompare(identifier) == .orderedSame { return true }
        if let udid = hardware?.udid, udid.caseInsensitiveCompare(identifier) == .orderedSame { return true }
        if let serialNumber = hardware?.serialNumber, serialNumber.caseInsensitiveCompare(identifier) == .orderedSame { return true }
        if let ecid = hardware?.ecid, ecidValue(identifier) == ecid { return true }
        return device.name == identifier
    }

    private static func ecidValue(_ text: String) -> UInt64? {
        let lowercased = text.lowercased()
        if lowercased.hasPrefix("0x") {
            return UInt64(lowercased.dropFirst(2), radix: 16)
        }
        return UInt64(text)
    }

    private static func describe(_ devices: [DevicectlDevice]) -> String {
        devices
            .map { "\($0.name ?? "unnamed device") (\($0.properties?.hardware?.udid ?? $0.identifier))" }
            .joined(separator: ", ")
    }
}
