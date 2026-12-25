import XCTest

/// Only for one test run: which way gives the crown to the options on every page?
final class CrownTrial: XCTestCase {
    private func check(_ way: Int) {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-flow.noWorkout", "YES", "-flow.try", "\(way)", "-flow.style", "0", "-flow.background", "NO", "-flow.color", "jetblack"]
        app.launch()
        sleep(2)
        app.press(forDuration: 1.2)
        let edit = app.buttons["Bearbeiten"]
        _ = edit.waitForExistence(timeout: 5)
        edit.tap()
        _ = app.staticTexts["SCHRIFTART"].waitForExistence(timeout: 5)
        sleep(1)
        var seen: [String] = []
        func look(_ what: String) {
            sleep(1)
            if app.state != .runningForeground { seen.append("\(what): app state \(app.state.rawValue)"); return }
            let middle = ["SCHRIFTART", "HINTERGRUND", "FARBE"].filter { n in
                let t = app.staticTexts[n]
                return t.exists && abs(t.frame.midX - 81) < 12
            }
            let tags = app.staticTexts.allElementsBoundByIndex.map(\.label).filter { !["Flow", "SCHRIFTART", "HINTERGRUND", "FARBE", "Bearbeiten"].contains($0) }
            seen.append("\(what): page \(middle.joined()) options \(tags.joined(separator: "|"))")
        }
        look("open")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5); look("turn")
        XCUIDevice.shared.rotateDigitalCrown(delta: -0.5); look("back")
        app.swipeLeft(); look("swipe")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5); look("turn")
        XCUIDevice.shared.rotateDigitalCrown(delta: -0.5); look("back")
        app.swipeLeft(); look("swipe")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5); look("turn")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5); look("turn")
        app.swipeRight(); look("swipe right")
        XCUIDevice.shared.rotateDigitalCrown(delta: 0.5); look("turn")
        let note = XCTAttachment(string: "WAY \(way)\n" + seen.joined(separator: "\n"))
        note.name = "trial"
        note.lifetime = .keepAlways
        add(note)
        print("FLOWTRY \(way) " + seen.joined(separator: " ; "))
    }

    func test1() { check(1) }
    func test2() { check(2) }
    func test3() { check(3) }
    func test4() { check(4) }
    func test5() { check(5) }
    func test6() { check(6) }
}
