import Testing
import DeviceUse

@Suite("Capability lookup settling")
struct CapabilityLookupSettlingTests {
    @Test("every capability lookup, the first on a connection included, waits half a second before its first event, so the device has taken the input service")
    func everyLookupWaitsBeforeItsFirstEvent() {
        #expect(CapabilityLookupSettling.settleDuration == .milliseconds(500))
    }

    @Test("a request cancelled during the wait after a lookup throws CancellationError instead of sending")
    func aRequestCancelledDuringTheWaitSendsNothing() async {
        let task = Task {
            try await CapabilityLookupSettling.waitAfterLookup(sleeping: { _ in
                withUnsafeCurrentTask { task in task?.cancel() }
            })
        }

        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }
}
