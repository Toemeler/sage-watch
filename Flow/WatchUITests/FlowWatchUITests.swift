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
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.3)
        sleep(1)
        shot("04-style-turned")
        XCTAssertTrue(text("II"), "the crown changes the style")

        app.swipeLeft()
        sleep(1)
        shot("05-background")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.3)
        sleep(1)
        shot("06-background-turned")
        XCTAssertTrue(text("AUS"), "the crown switches the background off")
        XCUIDevice.shared.rotateDigitalCrown(delta: -0.3)
        sleep(1)
        XCTAssertTrue(text("EIN"))

        app.swipeLeft()
        sleep(1)
        shot("07-color")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.3)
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

    /// how far the crown has to turn from one colour to the next
    func testCrownTravel() {
        app.launchArguments = ["-flow.noWorkout", "YES"]
        app.launch()
        sleep(2)
        app.press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()
        XCTAssertTrue(text("SCHRIFTART"))
        app.swipeLeft()
        sleep(1)
        app.swipeLeft()
        sleep(1)
        var seen: [String] = []
        for step in [0.05, 0.1, 0.2, 0.3, 0.5, 1.0] {
            XCUIDevice.shared.rotateDigitalCrown(delta: step)
            sleep(1)
            seen.append("\(step): " + app.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "|"))
        }
        let note = XCTAttachment(string: seen.joined(separator: "\n"))
        note.name = "crown"
        note.lifetime = .keepAlways
        add(note)
        print("FLOW crown " + seen.joined(separator: " ; "))
        shot("12-far-down")
        XCTAssertFalse(app.staticTexts["DIAMANTSCHWARZ"].exists)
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
    }
}
