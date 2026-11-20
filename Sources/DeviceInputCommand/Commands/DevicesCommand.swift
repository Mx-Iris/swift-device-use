import ArgumentParser
import DeviceInput
import Foundation

struct DevicesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "devices",
        abstract: "List physical iPhones and iPads and whether they accept input now.")

    @Flag(help: "Print the result as a JSON object.")
    var json = false

    func run() async throws {
        do {
            let devices = try await InputSession.availableDevices()
            print(CommandOutput.render(success: devices, humanReadable: Self.table(devices), json: json))
        } catch {
            let output = CommandOutput.render(failure: error, json: json)
            if json {
                print(output)
            } else {
                FileHandle.standardError.write(Data((output + "\n").utf8))
            }
            throw ExitCode.failure
        }
    }

    /// One line per device: whether it accepts input, its name, model, system version and UDID. CoreDevice
    /// closes idle connections, so a plugged-in device often shows "not connected"; an input command
    /// reconnects it. "last via cable" or "network" is how CoreDevice last reached it, not whether a cable is
    /// attached now.
    static func table(_ devices: [DeviceDescription]) -> String {
        guard !devices.isEmpty else {
            return "No physical devices are known to CoreDevice."
        }
        return devices.map { device in
            let state = if device.offersRemoteInput {
                "ready"
            } else if device.isConnected {
                "connected, no remote input"
            } else if device.wasLastConnectedByCable {
                "not connected (last via cable)"
            } else {
                "not connected (last via network)"
            }
            let model = [device.model, device.osVersion].compactMap(\.self).joined(separator: ", ")
            return "\(state.padding(toLength: 34, withPad: " ", startingAt: 0))\(device.name) (\(model)) \(device.udid ?? device.coreDeviceIdentifier.uuidString)"
        }.joined(separator: "\n")
    }
}
