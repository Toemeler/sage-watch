import XCTest

/// Uses the watch app the way a hand would: hold, "Bearbeiten", swipe, turn the crown, hold again, tap.
final class FlowWatchUITests: XCTestCase {
    private let app = XCUIApplication()

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func text(_ name: String) -> Bool { app.staticTexts[name].waitForExistence(timeout: 5) }

    func testEditing() {
        continueAfterFailure = true
        app.launchArguments = ["-flow.noWorkout", "YES"]
        app.launch()
        sleep(3)
        shot("01-face")

        app.press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "holding opens the small face")
        sleep(1)
        shot("02-library")

        edit.tap()
        XCTAssertTrue(text("SCHRIFTART"))
        XCTAssertTrue(text("I"))
        sleep(1)
        shot("03-style")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5)
        sleep(1)
        shot("04-style-turned")
        XCTAssertTrue(text("II"), "the crown changes the style")

        app.swipeLeft()
        sleep(1)
        shot("05-background")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5)
        sleep(1)
        shot("06-background-turned")
        XCTAssertTrue(text("AUS"), "the crown switches the background off")
        XCUIDevice.shared.rotateDigitalCrown(delta: -0.5)
        sleep(1)
        XCTAssertTrue(text("EIN"))

        app.swipeLeft()
        sleep(1)
        shot("07-color")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5)
        sleep(1)
        shot("08-color-turned")
        XCTAssertFalse(app.staticTexts["DIAMANTSCHWARZ"].exists, "the crown changes the colour")

        app.press(forDuration: 1.2)
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "holding leaves the editor")
        sleep(1)
        shot("09-library-again")
        app.tap()
        sleep(2)
        shot("10-face-again")
        XCTAssertFalse(edit.exists, "a tap goes back to the face")

    }

    /// everything the editor shows, read at one single moment: the title in the middle and the three options
    private func editor() -> (page: String, options: [String]) {
        guard let all = try? app.snapshot() else { return ("app gone", []) }
        var texts: [(label: String, x: CGFloat)] = []
        func walk(_ e: XCUIElementSnapshot) {
            if e.elementType == .staticText { texts.append((e.label, e.frame.midX)) }
            e.children.forEach(walk)
        }
        walk(all)
        let titles = ["SCHRIFTART", "HINTERGRUND", "FARBE"]
        let page = texts.first { titles.contains($0.label) && abs($0.x - 81) < 12 }?.label ?? "between"
        return (page, texts.map(\.label).filter { !(titles + ["Flow", "Bearbeiten"]).contains($0) })
    }

    /// the crown always moves the options of the page in the middle, never the pages
    func testCrownOnEveryPage() {
        continueAfterFailure = true
        app.launchArguments = ["-flow.noWorkout", "YES", "-flow.style", "0", "-flow.background", "NO", "-flow.color", "jetblack"]
        app.launch()
        sleep(2)
        app.press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(text("SCHRIFTART"))
        sleep(2)
        var seen: [String] = []
        func expect(_ what: String, _ page: String, _ options: [String], line: UInt = #line) {
            sleep(1)
            let now = editor()
            seen.append("\(what): \(now.page) \(now.options.joined(separator: "|"))")
            XCTAssertEqual(now.page, page, what, line: line)
            XCTAssertEqual(now.options, options, what, line: line)
        }
        func turn(_ delta: CGFloat) { XCUIDevice.shared.rotateDigitalCrown(delta: delta) }
        expect("open", "SCHRIFTART", ["I", "EIN", "DIAMANTSCHWARZ"])
        turn(0.5); expect("turn", "SCHRIFTART", ["II", "EIN", "DIAMANTSCHWARZ"])
        turn(-0.5); expect("turn back", "SCHRIFTART", ["I", "EIN", "DIAMANTSCHWARZ"])
        app.swipeLeft(); expect("swipe", "HINTERGRUND", ["I", "EIN", "DIAMANTSCHWARZ"])
        turn(0.5); expect("turn", "HINTERGRUND", ["I", "AUS", "DIAMANTSCHWARZ"])
        turn(-0.5); expect("turn back", "HINTERGRUND", ["I", "EIN", "DIAMANTSCHWARZ"])
        app.swipeLeft(); expect("swipe", "FARBE", ["I", "EIN", "DIAMANTSCHWARZ"])
        turn(0.5); expect("turn", "FARBE", ["I", "EIN", "I"])
        turn(0.5); expect("turn on", "FARBE", ["I", "EIN", "II"])
        shot("12-two-colours-on")
        app.swipeRight(); expect("swipe back", "HINTERGRUND", ["I", "EIN", "II"])
        turn(0.5); expect("turn", "HINTERGRUND", ["I", "AUS", "II"])
        let note = XCTAttachment(string: seen.joined(separator: "\n"))
        note.name = "crown"
        note.lifetime = .keepAlways
        add(note)
        leaveEditor()
    }

    /// In the editor the face breathes without end, and the next test would wait a minute for it to stop.
    private func leaveEditor() {
        app.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Bearbeiten"].waitForExistence(timeout: 5), "holding leaves the editor")
        sleep(1)
        app.tap()
        sleep(1)
        XCTAssertFalse(app.buttons["Bearbeiten"].exists, "a tap goes back to the face")
    }

    /// what was chosen is still there after a restart
    func testRemembersTheLook() {
        app.launchArguments = ["-flow.noWorkout", "YES", "-flow.color", "hero03", "-flow.style", "1"]
        app.launch()
        sleep(3)
        shot("11-saved-look")
        app.press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(text("II"), "the saved style is selected")
        XCTAssertTrue(text("III"), "the saved colour is selected")
        leaveEditor()
    }
}
