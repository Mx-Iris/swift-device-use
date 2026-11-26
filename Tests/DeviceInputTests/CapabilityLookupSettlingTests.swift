import Testing
import DeviceInput

@Suite("Capability lookup settling")
struct CapabilityLookupSettlingTests {
    @Test("the first capability looked up on a connection sends at once")
    func firstLookupNeedsNoWait() {
        var settling = CapabilityLookupSettling()

        #expect(settling.recordLookup() == .zero)
    }

    @Test("every later lookup waits half a second before its first event, so the device does not drop it")
    func laterLookupsWaitBeforeTheirFirstEvent() {
        var settling = CapabilityLookupSettling()
        _ = settling.recordLookup()

        #expect(settling.recordLookup() == .milliseconds(500))
        #expect(settling.recordLookup() == .milliseconds(500))
    }
}
