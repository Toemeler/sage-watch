import XCTest

/// Only for the measurements (Perf/simulator.sh): opens "Bearbeiten" and leaves it open for a while.
final class PerfUITests: XCTestCase {
    func testHoldEditorOpen() throws {
        guard ProcessInfo.processInfo.environment["FLOW_HOLD"] != nil else { throw XCTSkip("only for measurements") }
        let app = XCUIApplication()
        app.launchArguments = ["-flow.noWorkout", "YES"]
        app.launch()
        sleep(3)
        app.press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        XCTAssertTrue(app.staticTexts["SCHRIFTART"].waitForExistence(timeout: 10))
        print("FLOW editor open")
        sleep(100)
    }
}
