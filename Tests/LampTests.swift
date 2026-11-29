import XCTest
@testable import Sage

final class LampTests: XCTestCase {
    func testFirstWinsAtOnce() {
        let f = First<Int>(count: 3, fallback: -1)
        var fired = 0
        f.whenDone = { fired += 1 }
        f.lose("a")
        XCTAssertEqual(fired, 0)
        f.win(7)
        XCTAssertEqual(fired, 1)
        XCTAssertEqual(f.value, 7)
        f.win(9)                                        // later ones change nothing
        XCTAssertEqual(f.value, 7)
        XCTAssertEqual(fired, 1)
    }

    func testFirstAllLoseGivesFallback() {
        let f = First<Int>(count: 2, fallback: -1)
        var fired = 0
        f.whenDone = { fired += 1 }
        f.lose("no answer")
        f.lose("other")
        XCTAssertEqual(fired, 1)
        XCTAssertEqual(f.value, -1)
        XCTAssertEqual(f.why, "no answer")
    }

    func testFirstWithNothingFiresWhenSet() {
        let f = First<Int>(count: 0, fallback: 0)
        var fired = false
        f.whenDone = { fired = true }
        XCTAssertTrue(fired)
    }

    func testToggleWithoutBulbsFailsFast() async {
        let r = await Lamp.toggle([])
        XCTAssertEqual(r[LampLink.okKey] as? Bool, false)
        XCTAssertNotNil(r[LampLink.errorKey])
    }
}
