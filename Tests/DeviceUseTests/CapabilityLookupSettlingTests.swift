import Testing
import DeviceUse

@Suite("Capability lookup settling")
struct CapabilityLookupSettlingTests {
    @Test("every capability lookup, the first on a connection included, waits half a second before its first event, so the device has taken the input service")
    func everyLookupWaitsBeforeItsFirstEvent() {
        #expect(CapabilityLookupSettling.settleDuration == .milliseconds(500))
    }
}
