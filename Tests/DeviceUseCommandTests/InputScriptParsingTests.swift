import Testing
import DeviceUse
@testable import DeviceUseCommand

@Suite("Script parsing")
struct InputScriptParsingTests {
    private func syntaxError(_ script: String) -> ScriptSyntaxError? {
        do {
            _ = try InputScript(parsing: script)
            return nil
        } catch {
            return error
        }
    }

    private func inputStep(_ step: InputScript.Step) -> (any InputStep)? {
        if case .input(let inputStep) = step.action {
            return inputStep
        }
        return nil
    }

    @Test("blank lines and comment lines are skipped; steps keep their line numbers")
    func blankAndCommentLinesAreSkipped() throws {
        let script = try InputScript(parsing: "\n# open the search field\n   \ntap 414 120\n\nkey return\n")

        #expect(script.steps.map(\.lineNumber) == [4, 6])
        #expect(script.steps.map { inputStep($0).map { type(of: $0).actionName } } == ["tap", "key"])
    }

    @Test("Windows line endings split lines like Unix ones")
    func windowsLineEndingsSplitLines() throws {
        let script = try InputScript(parsing: "tap 1 2\r\nkey return\r\n")

        #expect(script.steps.map(\.lineNumber) == [1, 2])
        let key = try #require(script.steps.last.flatMap(inputStep) as? KeyCommand)
        #expect(key.key.key == .return)
    }

    @Test("every input command parses as a step, with the same arguments as on the command line")
    func everyInputCommandParsesAsAStep() throws {
        let script = try InputScript(parsing: """
            tap 509 818
            long-press 100 200 --duration 1.5
            swipe 700 900 100 900 --space points
            pinch 0.5 0.5 --scale 2 --space normalized
            rotate 414 896 --radians 1.57
            button volume-up
            type "San Francisco"
            key v --modifiers command
            paste -- "-starts with a hyphen"
            wait 1.5
            """)

        let actionNames = script.steps.map { step in
            switch step.action {
            case .input(let inputStep): type(of: inputStep).actionName
            case .wait: "wait"
            }
        }
        #expect(actionNames == ["tap", "long-press", "swipe", "pinch", "rotate", "button", "type", "key", "paste", "wait"])

        let tap = try #require(inputStep(script.steps[0]) as? TapCommand)
        #expect(tap.target.location(in: .portrait) == .pixels(x: 509, y: 818))
        let longPress = try #require(inputStep(script.steps[1]) as? LongPressCommand)
        #expect(longPress.duration == 1.5)
        let swipe = try #require(inputStep(script.steps[2]) as? SwipeCommand)
        #expect(swipe.coordinateFrame.space == .points)
        let typeStep = try #require(inputStep(script.steps[6]) as? TypeCommand)
        #expect(typeStep.text == "San Francisco")
        let key = try #require(inputStep(script.steps[7]) as? KeyCommand)
        #expect(key.modifiers?.flags == [.command])
        let paste = try #require(inputStep(script.steps[8]) as? PasteCommand)
        #expect(paste.text == "-starts with a hyphen")
    }

    @Test("double-tap, drag and touch run as script steps with their command-line arguments")
    func newGesturesRunAsScriptSteps() throws {
        let script = try InputScript(parsing: """
            double-tap 414 896
            drag 414 1500 414 400 --hold 0.6
            touch 300,900+528,900 0.5 380,900+448,900 0.2
            """)

        let doubleTap = try #require(inputStep(script.steps[0]) as? DoubleTapCommand)
        #expect(doubleTap.target.location(in: .portrait) == .pixels(x: 414, y: 896))
        let drag = try #require(inputStep(script.steps[1]) as? DragCommand)
        #expect(drag.hold == 0.6)
        #expect(drag.duration == 1)
        let touch = try #require(inputStep(script.steps[2]) as? TouchCommand)
        #expect(touch.keyframesAndDurations == ["300,900+528,900", "0.5", "380,900+448,900", "0.2"])

        #expect(syntaxError("touch 300,900")?.lineNumber == 1)
        #expect(syntaxError("tap 1 2\ntouch 300,900+528,900 0.5 380,900 0")?.lineNumber == 2)
    }

    @Test("a coordinate step takes --orientation like the command, and a flat orientation is a syntax error on its line")
    func scriptLineAcceptsOrientation() throws {
        let script = try InputScript(parsing: """
            tap 900 400 --orientation landscape-left
            swipe 0.9 0.5 0.1 0.5 --space normalized --orientation landscape-right
            touch 300,900+528,900 0.5 --orientation portrait-upside-down
            tap 509 818
            """)

        let tap = try #require(inputStep(script.steps[0]) as? TapCommand)
        let tapOrientation = try tap.target.coordinateFrame.screenOrientation(interfaceOrientation: .portrait)
        #expect(tap.target.location(in: tapOrientation) == .pixels(x: 900, y: 400, orientation: .landscapeLeft))
        let swipe = try #require(inputStep(script.steps[1]) as? SwipeCommand)
        let swipeOrientation = try swipe.coordinateFrame.screenOrientation(interfaceOrientation: .portrait)
        #expect(swipe.startLocation(in: swipeOrientation) == .normalized(x: 0.9, y: 0.5, orientation: .landscapeRight))
        #expect(swipe.endLocation(in: swipeOrientation) == .normalized(x: 0.1, y: 0.5, orientation: .landscapeRight))
        let touch = try #require(inputStep(script.steps[2]) as? TouchCommand)
        let touchOrientation = try touch.coordinateFrame.screenOrientation(interfaceOrientation: .portrait)
        #expect(try touch.keyframes(in: touchOrientation).flatMap(\.locations) == [
            .pixels(x: 300, y: 900, orientation: .portraitUpsideDown), .pixels(x: 528, y: 900, orientation: .portraitUpsideDown),
        ])
        let portraitTap = try #require(inputStep(script.steps[3]) as? TapCommand)
        #expect(try portraitTap.target.coordinateFrame.screenOrientationOption.coordinateOrientation == .automatic)
        #expect(portraitTap.target.location(in: .portrait) == .pixels(x: 509, y: 818))

        let flatError = try #require(syntaxError("tap 1 2\ntap 900 400 --orientation face-up"))
        #expect(flatError.lineNumber == 2)
        #expect(flatError.message.contains("--orientation face-up does not say which way the screen is turned"))
    }

    @Test("screenshot runs as a script step and checks its folder before anything is sent")
    func screenshotRunsAsAScriptStep() throws {
        let script = try InputScript(parsing: "tap 1 2\nscreenshot /tmp/after.png")
        let screenshot = try #require(inputStep(script.steps[1]) as? ScreenshotCommand)
        #expect(screenshot.path == "/tmp/after.png")

        #expect(syntaxError("tap 1 2\nscreenshot /no-such-folder-for-device-use/after.png")?.lineNumber == 2)
    }

    @Test("launch, terminate and install run as script steps, with the app's arguments after --")
    func applicationCommandsRunAsScriptSteps() throws {
        let script = try InputScript(parsing: """
            launch com.example.MyApp --terminate-existing --environment "GREETING=hello there" -- --reset-state
            terminate com.example.MyApp
            """)
        let launch = try #require(inputStep(script.steps[0]) as? LaunchCommand)
        #expect(launch.terminateExisting)
        #expect(try launch.environment() == ["GREETING": "hello there"])
        #expect(launch.applicationArguments == ["--reset-state"])
        let terminate = try #require(inputStep(script.steps[1]) as? TerminateCommand)
        #expect(terminate.bundleIdentifier == "com.example.MyApp")

        #expect(syntaxError("install /no-such-folder-for-device-use/MyApp.app")?.lineNumber == 1)
    }

    @Test("open-url and uninstall run as script steps, and a URL without a scheme is a syntax error on its line")
    func openURLAndUninstallAreScriptSteps() throws {
        let script = try InputScript(parsing: """
            uninstall com.example.MyApp
            open-url "myapp://orders/42?highlight=true"
            """)
        let uninstall = try #require(inputStep(script.steps[0]) as? UninstallCommand)
        #expect(uninstall.bundleIdentifier == "com.example.MyApp")
        let openURL = try #require(inputStep(script.steps[1]) as? OpenURLCommand)
        #expect(openURL.url == "myapp://orders/42?highlight=true")

        #expect(syntaxError("tap 1 2\nopen-url apple.com")?.lineNumber == 2)
    }

    @Test("orientation runs as a script step")
    func orientationRunsAsAScriptStep() throws {
        let script = try InputScript(parsing: "orientation landscape-right\norientation")
        #expect((inputStep(script.steps[0]) as? OrientationCommand)?.orientationName == .landscapeRight)
        #expect((inputStep(script.steps[1]) as? OrientationCommand)?.orientationName == nil)
        #expect(syntaxError("orientation upside-down")?.lineNumber == 1)
    }

    @Test("wait takes a positive number of seconds")
    func waitTakesPositiveSeconds() throws {
        let script = try InputScript(parsing: "wait 1.5")
        guard case .wait(let duration) = try #require(script.steps.first).action else {
            Issue.record("Expected a wait step.")
            return
        }
        #expect(duration == .milliseconds(1500))

        #expect(syntaxError("wait 0")?.lineNumber == 1)
        #expect(syntaxError("wait")?.lineNumber == 1)
        #expect(syntaxError("wait soon")?.lineNumber == 1)
    }

    @Test("a wait longer than a day is a syntax error, not a crash")
    func waitLongerThanADayIsASyntaxError() {
        #expect(syntaxError("wait 1e21")?.lineNumber == 1)
        #expect(syntaxError("wait 86400.5")?.lineNumber == 1)
    }

    @Test("a line that starts with anything but a step names the available steps", arguments: ["devices", "run", "help", "--help", "Tap"])
    func unknownStepNamesTheAvailableSteps(firstWord: String) throws {
        let error = try #require(syntaxError("\(firstWord) 1 2"))

        #expect(error.message == #"unknown step "\#(firstWord)"; steps are tap, double-tap, long-press, swipe, drag, pinch, rotate, touch, button, type, key, paste, screenshot, find-text, wait-for-text, wait-for-stable-screen, install, launch, terminate, uninstall, open-url, orientation, wait"#)
    }

    @Test("--device, --json and --settle-duration belong to the whole script, not a step", arguments: [
        "tap 1 2 --device Lab",
        "tap 1 2 --json",
        "button home --settle-duration 0",
    ])
    func sessionOptionsInsideAStepAreRejected(line: String) throws {
        let error = try #require(syntaxError(line))

        #expect(error.message == "--device, --json and --settle-duration apply to the whole script; give them to device-use run")
    }

    @Test("--stdin is not available inside a script")
    func stdinInsideAStepIsRejected() throws {
        #expect(syntaxError("type --stdin")?.message == "--stdin is not available inside a script; write the text on the line")
        #expect(syntaxError("paste --stdin")?.message == "--stdin is not available inside a script; write the text on the line")
    }

    @Test("asking for help inside a script is an error that points at device-use help")
    func helpInsideAStepIsRejected() throws {
        #expect(syntaxError("tap --help")?.message == "help is not available inside a script; run device-use help tap")
        #expect(syntaxError("wait -h")?.message == "help is not available inside a script; run device-use help wait")
    }

    @Test("a syntax error names the first bad line and the reason")
    func syntaxErrorsCarryTheLineNumber() throws {
        let error = try #require(syntaxError("tap 1 2\nkey return\ntap 1\nbutton power"))

        #expect(error.lineNumber == 3)
        #expect(error.message.contains("<y>"))
        #expect(error.description == "line 3: \(error.message)")

        #expect(syntaxError("tap 1 2\ntype \"unfinished")?.description == "line 2: unterminated double quote")
        #expect(syntaxError("button power")?.lineNumber == 1)
        #expect(syntaxError("swipe 0 0 1 1 --duration -1")?.lineNumber == 1)
    }

    @Test("a script without steps parses to no steps")
    func aScriptWithOnlyCommentsHasNoSteps() throws {
        #expect(try InputScript(parsing: "# nothing yet\n\n").steps.isEmpty)
        #expect(try InputScript(parsing: "").steps.isEmpty)
    }
}
