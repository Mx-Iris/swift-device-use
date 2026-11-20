import Testing
import TestingSupport

@Suite("ImmediateClock")
struct ImmediateClockTests {
    @Test("sleeping moves the clock forward by the requested duration")
    func sleepingAdvancesTime() async throws {
        let clock = ImmediateClock()
        try await clock.sleep(for: .milliseconds(80))
        try await clock.sleep(for: .milliseconds(20))
        #expect(clock.elapsed == .milliseconds(100))
    }

    @Test("sleeping until a past instant leaves the clock where it is")
    func sleepingIntoThePastKeepsTime() async throws {
        let clock = ImmediateClock()
        try await clock.sleep(for: .seconds(1))
        try await clock.sleep(until: ImmediateClock.Instant(offset: .milliseconds(10)), tolerance: nil)
        #expect(clock.elapsed == .seconds(1))
    }
}
