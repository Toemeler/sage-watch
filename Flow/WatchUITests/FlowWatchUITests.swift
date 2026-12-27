import XCTest

/// Uses the watch app the way a hand would: hold, "Bearbeiten", turn the crown, hold again, tap.
final class FlowWatchUITests: XCTestCase {
    private let app = XCUIApplication()
    private var edit: XCUIElement { app.buttons["Bearbeiten"] }

    // MARK: hands and eyes

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func note(_ name: String, _ text: String) {
        let a = XCTAttachment(string: text)
        a.name = name
        a.lifetime = .keepAlways
        add(a)
        print("FLOW \(name): \(text)")
    }

    private func launch(_ more: [String] = []) {
        app.launchArguments = ["-flow.noWorkout", "YES"] + more
        app.launch()
        sleep(3)
    }

    private func turn(_ delta: CGFloat) {
        XCUIDevice.shared.rotateDigitalCrown(delta: delta)
        sleep(1)
    }

    private func openLibrary() {
        app.press(forDuration: 1.2)
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "holding opens the small face")
        sleep(1)
    }

    private func openEditor() {
        edit.tap()
        XCTAssertTrue(app.staticTexts["FARBE"].waitForExistence(timeout: 5), "the editor opens on the colours")
        sleep(1)
    }

    /// In the editor the face breathes without end, and the next test would wait a minute for it to stop.
    private func leaveEditor() {
        app.press(forDuration: 1.2)
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "holding leaves the editor")
        sleep(1)
    }

    private func leaveLibrary() {
        app.tap()
        sleep(2)
        XCTAssertFalse(edit.exists, "a tap goes back to the face")
    }

    private func at(_ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0)).withOffset(CGVector(dx: x, dy: y))
    }

    private var lever: XCUIElement { app.buttons["Licht"] }

    /// what VoiceOver says about the switch, as soon as it is that
    private func expect(lamp: String, within seconds: TimeInterval = 8, line: UInt = #line) {
        let said = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@", lamp), object: lever)
        XCTAssertEqual(XCTWaiter.wait(for: [said], timeout: seconds), .completed,
                       "expected \(lamp), it is \(lever.exists ? lever.value as? String ?? "" : "closed")", line: line)
    }

    private func level() -> Int { (lever.value as? String).map { $0.filter(\.isNumber) }.flatMap { Int($0) } ?? -1 }

    private func openLight() {
        at(81, 98).doubleTap()
        XCTAssertTrue(lever.waitForExistence(timeout: 5), "a double tap opens the light mode")
    }

    /// all texts of the editor, read at one single moment: only the title and the name of the colour
    private func editor() -> [String] {
        guard let all = try? app.snapshot() else { return ["app gone"] }
        var texts: [String] = []
        func walk(_ e: XCUIElementSnapshot) {
            if e.elementType == .staticText { texts.append(e.label) }
            e.children.forEach(walk)
        }
        walk(all)
        return texts.filter { !["Flow", "Bearbeiten"].contains($0) }
    }

    // MARK: tests

    func testEditing() {
        continueAfterFailure = true
        launch()
        shot("01-face")
        openLibrary()
        shot("02-library")
        openEditor()
        shot("03-colour")
        let first = editor()
        XCTAssertEqual(first.count, 2, "a title and a colour, nothing else: \(first)")
        XCTAssertEqual(first.first, "FARBE")
        turn(0.5)
        shot("04-colour-turned")
        XCTAssertNotEqual(editor(), first, "the crown changes the colour")
        leaveEditor()
        shot("05-library-again")
        leaveLibrary()
        shot("06-face-again")
    }

    /// only the crown moves the colours: one step, one colour, and it stops at both ends
    func testOnlyTheCrownChangesTheColour() {
        continueAfterFailure = true
        var seen: [String] = []
        func expect(_ what: String, _ colour: String, line: UInt = #line) {
            let now = editor()
            seen.append("\(what): \(now.joined(separator: " | "))")
            XCTAssertEqual(now, ["FARBE", colour], what, line: line)
        }
        launch(["-flow.color", "jetblack"])
        openLibrary()
        openEditor()
        expect("open", "DIAMANTSCHWARZ")
        turn(0.5); expect("turn", "I")
        turn(0.5); expect("turn on", "II")
        app.swipeLeft(); sleep(1); expect("swipe left", "II")
        app.swipeRight(); sleep(1); expect("swipe right", "II")
        app.swipeUp(); sleep(1); expect("swipe up", "II")
        app.swipeDown(); sleep(1); expect("swipe down", "II")
        shot("07-after-swipes")
        turn(-0.5); expect("turn back after the swipes", "I")
        leaveEditor()
        leaveLibrary()

        launch(["-flow.color", "natural"])
        openLibrary()
        openEditor()
        expect("open on the first colour", "GRAU")
        turn(-0.5); expect("turn past the first colour", "GRAU")
        turn(0.5); expect("turn", "SILBER")
        leaveEditor()
        leaveLibrary()

        launch(["-flow.color", "season.mulberry"])
        openLibrary()
        openEditor()
        expect("open on the last colour", "MULBERRY")
        turn(0.5); expect("turn past the last colour", "MULBERRY")
        shot("08-last-colour")
        note("crown", seen.joined(separator: "\n"))
        leaveEditor()
        leaveLibrary()
    }

    /// the chosen colour is still there after a restart; a style and a background saved by an older version no longer count
    func testRemembersTheColour() {
        launch()
        openLibrary()
        openEditor()
        let before = editor()
        turn(0.5)
        var chosen = editor()
        if chosen == before {
            turn(-0.5)
            chosen = editor()
        }
        XCTAssertNotEqual(chosen, before)
        leaveEditor()
        leaveLibrary()
        shot("09-chosen")
        app.terminate()

        launch(["-flow.style", "1", "-flow.background", "NO"])
        shot("10-after-restart")
        openLibrary()
        openEditor()
        XCTAssertEqual(editor(), chosen, "the saved colour is selected")
        shot("11-after-restart-colour")
        leaveEditor()
        leaveLibrary()
    }

    /// measures; the numbers of a simulator say little about the watch, but a real hold-up shows
    func testMovesWithoutHitches() {
        continueAfterFailure = true
        launch(["-flow.color", "jetblack", "-flow.smooth", "YES"])
        openLibrary()
        for (delta, colour) in [(0.5, "I"), (-0.5, "DIAMANTSCHWARZ")] {
            openEditor()
            sleep(2)
            turn(delta)
            sleep(3)
            XCTAssertTrue(editor().contains(colour), "the crown works every time the editor is opened: \(editor())")
            leaveEditor()
        }
        leaveLibrary()
        let text = app.staticTexts["smooth"].label
        note("smooth", text)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.filter { $0.hasPrefix("opening") }.count, 2, text)
        let steps = lines.filter { $0.hasPrefix("turning") }.compactMap { $0.split(separator: " ").compactMap { Int($0) }.last }
        XCTAssertEqual(steps.count, 2, text)
        XCTAssertGreaterThan(steps.min() ?? 0, 3, "the colour glides, it does not jump")
    }

    /// The light mode with a pretended lamp: double tap, switch, colour, crown, and out with a tap on the time.
    func testLightMode() {
        continueAfterFailure = true
        launch(["-flow.lamp", "answers", "-flow.away", "60", "-flow.color", "hero02"])
        app.tap()
        sleep(1)
        XCTAssertFalse(lever.exists, "one tap does nothing")
        openLight()
        expect(lamp: "aus")
        sleep(1)
        shot("20-light-off")
        at(81, 109).tap()
        expect(lamp: "an, 70 %", within: 3)
        sleep(2)
        shot("21-light-on")
        // the fourth of five colours
        at(108.9, 168).tap()
        XCTAssertTrue(app.buttons["Kaltweiß"].waitForExistence(timeout: 3))
        sleep(2)
        XCTAssertTrue(app.buttons["Kaltweiß"].isSelected)
        XCTAssertFalse(app.buttons["Kerzenlicht"].isSelected)
        shot("22-light-colour")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.3)
        shot("23-light-crown")
        sleep(1)
        let up = level()
        XCTAssertGreaterThan(up, 70, "the crown makes it brighter")
        turn(-0.15)
        sleep(1)
        let down = level()
        XCTAssertLessThan(down, up, "and darker")
        note("light-crown", "0.3 turns up: 70 to \(up) %, 0.15 turns down: \(down) %")
        // holding does not open the small face here
        at(20, 40).press(forDuration: 1.2)
        sleep(1)
        XCTAssertFalse(edit.exists)
        XCTAssertTrue(lever.exists)
        // swiped to the other side
        at(110, 109).press(forDuration: 0.05, thenDragTo: at(50, 109))
        expect(lamp: "aus")
        sleep(2)
        shot("24-light-off-again")
        at(140, 25).tap()
        sleep(2)
        XCTAssertFalse(lever.exists, "a tap on the time closes it")
        shot("25-light-closed")
        // the face works as before
        openLibrary()
        leaveLibrary()
    }

    /// it closes by itself, also when nobody touches it, and says when the lamp does not answer
    func testLightModeByItself() {
        continueAfterFailure = true
        launch(["-flow.lamp", "answers", "-flow.smooth", "YES"])
        openLight()
        sleep(12)
        XCTAssertFalse(lever.exists, "closed after a while")
        let text = app.staticTexts["smooth"].label
        note("smooth-light", text)
        XCTAssertTrue(text.contains("light mode"), text)

        launch(["-flow.lamp", "fails", "-flow.away", "60"])
        openLight()
        XCTAssertTrue(app.staticTexts["!"].waitForExistence(timeout: 12), "the lamp does not answer")
        shot("26-light-no-answer")
        expect(lamp: "unbekannt")
    }

    /// how far a turn of the crown goes in the light mode, for the feel of it
    func testCrownInTheLightMode() {
        continueAfterFailure = true
        launch(["-flow.lamp", "answers", "-flow.away", "60", "-flow.smooth", "YES"])
        openLight()
        expect(lamp: "aus")
        at(81, 109).tap()
        expect(lamp: "an, 70 %")
        var said: [String] = []
        for delta in [-0.25, -0.25, -0.5, 1, -1] {
            XCUIDevice.shared.rotateDigitalCrown(delta: delta)
            sleep(2)
            // a quarter of a turn: 7 % when it is calm, 30 % when it is fast
            if said.isEmpty { XCTAssertTrue((35...68).contains(level()), "from 70 % to \(level()) %") }
            said.append("\(delta) turns: \(level()) %")
        }
        note("crown-steps", (said + [app.staticTexts["smooth"].label]).joined(separator: "\n"))
    }

    /// The symbol of the Focus: on the face, not in the library and not in the light mode, darker in always-on. The simulator
    /// has no Focus from an iPhone, so the test says which one is on.
    func testFocusIcon() {
        continueAfterFailure = true
        let badge = app.descendants(matching: .any)["Fokus Arbeiten"]
        launch(["-flow.focus", "work", "-flow.lamp", "answers", "-flow.away", "60"])
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        shot("30-focus-work")
        openLibrary()
        XCTAssertFalse(badge.exists, "not on the small face")
        shot("31-focus-library")
        leaveLibrary()
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        openLight()
        sleep(1)
        XCTAssertFalse(badge.exists, "not in the light mode")
        shot("32-focus-light-mode")
        at(140, 25).tap()
        XCTAssertTrue(badge.waitForExistence(timeout: 5))
        launch(["-flow.focus", "moon", "-flow.alwaysOn", "YES"])
        shot("33-focus-always-on")
        launch()
        shot("34-no-focus")
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Fokus'")).firstMatch.exists, "no Focus, no symbol")
    }
}
