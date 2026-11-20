import Foundation
import Testing
import DeviceInput
import TestingSupport

@Suite("Choosing a device")
struct DeviceResolverTests {
    private func devices(_ fixtures: [DevicectlDeviceFixture]) async throws -> [DevicectlDevice] {
        let document = DevicectlFixtures.deviceListDocument(fixtures)
        return try await DevicectlClient { _, _ in document }.listDevices()
    }

    @Test(
        "a device is found by its CoreDevice identifier, UDID, ECID, serial number or name",
        arguments: [
            "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10",
            "6a1f0c52-3b7e-4d2a-9c11-0e5b7d2f4a10",
            "00008030-000A1B2C3D4E002E",
            "2844626588139566",
            "0xA1B2C3D4E002E",
            "TESTSERIAL01",
            "Test iPhone",
        ]
    )
    func resolvesDeviceByAnyIdentifier(identifier: String) async throws {
        let devices = try await devices([
            DevicectlDeviceFixture(
                name: "Other iPhone",
                coreDeviceIdentifier: "11111111-2222-3333-4444-555555555555",
                udid: "00008030-0000000000000001",
                ecid: 1,
                serialNumber: "OTHERSERIAL"),
            DevicectlDeviceFixture(),
        ])
        let resolved = try DeviceResolver.resolve(identifier, among: devices)
        #expect(resolved.identifier == "6A1F0C52-3B7E-4D2A-9C11-0E5B7D2F4A10")
    }

    @Test("without an identifier the only connected physical device is chosen")
    func picksTheOnlyConnectedPhysicalDevice() async throws {
        let devices = try await devices([
            DevicectlDeviceFixture(
                name: "Away iPad", coreDeviceIdentifier: "11111111-2222-3333-4444-555555555555",
                connectionState: "disconnected", transportType: "localNetwork"),
            DevicectlDeviceFixture(
                name: "Booted Simulator", coreDeviceIdentifier: "22222222-2222-3333-4444-555555555555",
                fidelity: "simulated"),
            DevicectlDeviceFixture(name: "Desk iPhone"),
        ])
        let resolved = try DeviceResolver.resolve(nil, among: devices)
        #expect(resolved.name == "Desk iPhone")
    }

    // CoreDevice reports a device as connected only while it has a tunnel to it, which it opens on demand
    // and closes when idle; a device plugged in but idle shows `disconnected` with transport `wired`.
    @Test("without an identifier an idle device attached by cable is chosen")
    func picksAnIdleDeviceAttachedByCable() async throws {
        let devices = try await devices([
            DevicectlDeviceFixture(
                name: "Away iPad", coreDeviceIdentifier: "11111111-2222-3333-4444-555555555555",
                connectionState: "disconnected", transportType: "localNetwork"),
            DevicectlDeviceFixture(name: "Desk iPhone", connectionState: "disconnected", transportType: "wired"),
        ])
        let resolved = try DeviceResolver.resolve(nil, among: devices)
        #expect(resolved.name == "Desk iPhone")
    }

    @Test("without an identifier several connected devices are ambiguous")
    func reportsAmbiguityWithoutIdentifier() async throws {
        let devices = try await devices([
            DevicectlDeviceFixture(name: "First iPhone", coreDeviceIdentifier: "11111111-2222-3333-4444-555555555555"),
            DevicectlDeviceFixture(name: "Second iPhone"),
        ])
        #expect {
            try DeviceResolver.resolve(nil, among: devices)
        } throws: { DeviceInputError.Code.multipleDevicesMatched ~= $0 }
    }

    @Test("without an identifier and nothing connected or attached by cable no device is found")
    func reportsNothingConnected() async throws {
        let devices = try await devices([
            DevicectlDeviceFixture(connectionState: "disconnected", transportType: "localNetwork"),
        ])
        #expect {
            try DeviceResolver.resolve(nil, among: devices)
        } throws: { DeviceInputError.Code.deviceNotFound ~= $0 }
    }

    @Test("a name shared by two devices is ambiguous")
    func reportsMultipleDevicesMatchedWhenANameIsShared() async throws {
        let devices = try await devices([
            DevicectlDeviceFixture(
                name: "Lab iPhone", coreDeviceIdentifier: "11111111-2222-3333-4444-555555555555",
                udid: "00008030-0000000000000001"),
            DevicectlDeviceFixture(name: "Lab iPhone"),
        ])
        #expect {
            try DeviceResolver.resolve("Lab iPhone", among: devices)
        } throws: { DeviceInputError.Code.multipleDevicesMatched ~= $0 }
    }

    @Test(
        "a named device is chosen even while CoreDevice has no tunnel to it",
        arguments: ["wired", "localNetwork"]
    )
    func picksANamedDeviceWithoutATunnel(transportType: String) async throws {
        let devices = try await devices([
            DevicectlDeviceFixture(connectionState: "disconnected", transportType: transportType),
        ])
        let resolved = try DeviceResolver.resolve("Test iPhone", among: devices)
        #expect(resolved.name == "Test iPhone")
    }

    @Test("simulators never match, even by name")
    func ignoresSimulators() async throws {
        let devices = try await devices([DevicectlDeviceFixture(fidelity: "simulated")])
        #expect {
            try DeviceResolver.resolve("Test iPhone", among: devices)
        } throws: { DeviceInputError.Code.deviceNotFound ~= $0 }
    }

    @Test("an unknown identifier finds no device")
    func reportsUnknownIdentifier() async throws {
        let devices = try await devices([DevicectlDeviceFixture()])
        #expect {
            try DeviceResolver.resolve("Nobody's iPad", among: devices)
        } throws: { DeviceInputError.Code.deviceNotFound ~= $0 }
    }
}
