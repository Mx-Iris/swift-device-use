import CoreGraphics
import Foundation
import Testing
import DeviceUse
import TestingSupport

@Suite("Finding and waiting for text")
struct InputSessionTextTests {
    private static let settingsLabel = RecognizedText(
        string: "设置", confidence: 1, frame: CGRect(x: 100, y: 1103, width: 52, height: 28))
    private static let photosLabel = RecognizedText(
        string: "照片", confidence: 1, frame: CGRect(x: 300, y: 600, width: 52, height: 28))
    private static let photosCaption = RecognizedText(
        string: "照片", confidence: 0.9, frame: CGRect(x: 40, y: 1500, width: 52, height: 28))

    private static func session(recognizing textRecognizer: RecordingTextRecognizer, clock: ImmediateClock) -> InputSession {
        InputSession.recording(
            transport: RecordingInputTransport(clock: clock),
            clock: clock,
            devicectl: .capturingScreenshots(),
            textRecognizer: textRecognizer)
    }

    @Test("locating text returns the one line that reads it")
    func locateTextReturnsTheOnlyMatch() async throws {
        let session = Self.session(
            recognizing: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]),
            clock: ImmediateClock())

        let line = try await session.locateText("设置")

        #expect(line == Self.settingsLabel)
    }

    @Test("locating text that no line reads throws textNotFound")
    func locateTextThrowsTextNotFound() async throws {
        let session = Self.session(
            recognizing: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel]),
            clock: ImmediateClock())

        await #expect {
            try await session.locateText("通用")
        } throws: { DeviceUseError.Code.textNotFound ~= $0 }
    }

    @Test("locating text that several lines read throws multipleTextsMatched naming each line and where it is")
    func locateTextThrowsMultipleTextsMatchedListingEachLine() async throws {
        let session = Self.session(
            recognizing: RecordingTextRecognizer(lines: [Self.photosLabel, Self.settingsLabel, Self.photosCaption]),
            clock: ImmediateClock())

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.locateText("照片")
        }

        #expect(error.code == .multipleTextsMatched)
        #expect(error.description.contains("\"照片\" at pixel (326.0, 614.0)"))
        #expect(error.description.contains("\"照片\" at pixel (66.0, 1514.0)"))
        #expect(!error.description.contains("设置"))
    }

    @Test("the languages given are the ones the text is recognized in")
    func locateTextRecognizesInTheGivenLanguages() async throws {
        let textRecognizer = RecordingTextRecognizer(lines: [Self.settingsLabel])
        let session = Self.session(recognizing: textRecognizer, clock: ImmediateClock())
        let english = Locale.Language(identifier: "en-US")

        _ = try await session.locateText("设置", languages: [english])

        #expect(textRecognizer.requestedLanguages == [[english]])
    }

    @Test("waiting for text keeps reading the screen until the text appears")
    func waitForTextRetriesUntilItAppears() async throws {
        let clock = ImmediateClock()
        let session = Self.session(
            recognizing: RecordingTextRecognizer(results: [[], [Self.photosLabel], [Self.photosLabel, Self.settingsLabel]]),
            clock: clock)

        let line = try await session.waitForText("设置", timeout: .seconds(5))

        #expect(line == Self.settingsLabel)
        #expect(clock.elapsed > .zero)
        #expect(clock.elapsed < .seconds(5))
    }

    @Test("waiting for text reads the screen at least once even with no time to wait")
    func waitForTextTriesAtLeastOnceEvenWithZeroTimeout() async throws {
        let session = Self.session(
            recognizing: RecordingTextRecognizer(lines: [Self.settingsLabel]),
            clock: ImmediateClock())

        let line = try await session.waitForText("设置", timeout: .zero)

        #expect(line == Self.settingsLabel)
    }

    @Test("waiting for text that never appears throws textNotFound once the timeout has passed")
    func waitForTextTimesOutWithTextNotFound() async throws {
        let clock = ImmediateClock()
        let session = Self.session(recognizing: RecordingTextRecognizer(lines: [Self.photosLabel]), clock: clock)

        await #expect {
            try await session.waitForText("设置", timeout: .seconds(3))
        } throws: { DeviceUseError.Code.textNotFound ~= $0 }
        #expect(clock.elapsed >= .seconds(3))
    }

    @Test("waiting for text that several lines read throws multipleTextsMatched")
    func waitForTextThrowsMultipleTextsMatched() async throws {
        let session = Self.session(
            recognizing: RecordingTextRecognizer(lines: [Self.photosLabel, Self.photosCaption]),
            clock: ImmediateClock())

        await #expect {
            try await session.waitForText("照片", timeout: .seconds(3))
        } throws: { DeviceUseError.Code.multipleTextsMatched ~= $0 }
    }

    @Test("waiting for text to disappear returns once no line reads it")
    func waitForTextToDisappearReturnsOnceGone() async throws {
        let clock = ImmediateClock()
        let session = Self.session(
            recognizing: RecordingTextRecognizer(results: [
                [Self.photosLabel, Self.settingsLabel, Self.photosCaption],
                [Self.photosCaption],
                [Self.settingsLabel],
            ]),
            clock: clock)

        try await session.waitForTextToDisappear("照片", timeout: .seconds(5))

        #expect(clock.elapsed > .zero)
        #expect(clock.elapsed < .seconds(5))
    }

    @Test("waiting for text to disappear reads the screen at least once even with no time to wait")
    func waitForTextToDisappearTriesAtLeastOnceEvenWithZeroTimeout() async throws {
        let session = Self.session(
            recognizing: RecordingTextRecognizer(lines: [Self.settingsLabel]),
            clock: ImmediateClock())

        try await session.waitForTextToDisappear("照片", timeout: .zero)
    }

    @Test("waiting for text that stays throws textNotFound saying it is still there")
    func waitForTextToDisappearTimesOutWithTextNotFound() async throws {
        let clock = ImmediateClock()
        let session = Self.session(recognizing: RecordingTextRecognizer(lines: [Self.settingsLabel]), clock: clock)

        let error = try await #require(throws: DeviceUseError.self) {
            try await session.waitForTextToDisappear("设置", timeout: .seconds(3))
        }

        #expect(error.code == .textNotFound)
        #expect(error.description.contains("still"))
        #expect(clock.elapsed >= .seconds(3))
    }

    @Test("waiting for text with a negative timeout is a programming error")
    func negativeTimeoutForTextStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)
            _ = try? await session.waitForText("设置", timeout: .seconds(-1))
        }
    }

    @Test("waiting for text to disappear with a negative timeout is a programming error")
    func negativeTimeoutForDisappearingTextStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(transport: RecordingInputTransport(clock: clock), clock: clock)
            try? await session.waitForTextToDisappear("设置", timeout: .seconds(-1))
        }
    }

    @Test("locating empty text is a programming error")
    func locatingEmptyTextStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(
                transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: .capturingScreenshots())
            _ = try? await session.locateText("")
        }
    }

    @Test("waiting for text that is only whitespace is a programming error")
    func waitingForWhitespaceStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(
                transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: .capturingScreenshots())
            _ = try? await session.waitForText(" \n ", timeout: .zero)
        }
    }

    @Test("waiting for empty text to disappear is a programming error, not an instant success")
    func waitingForEmptyTextToDisappearStopsTheProcess() async {
        await #expect(processExitsWith: .failure) {
            let clock = ImmediateClock()
            let session = InputSession.recording(
                transport: RecordingInputTransport(clock: clock), clock: clock, devicectl: .capturingScreenshots())
            try? await session.waitForTextToDisappear("")
        }
    }
}
