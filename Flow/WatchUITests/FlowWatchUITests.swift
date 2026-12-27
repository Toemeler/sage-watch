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
}
