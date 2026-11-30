import XCTest
@testable import Sage

final class MorningTodoTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return c
    }()

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    func testWeekdayWindow() {
        // Monday 30 Nov 2026
        XCTAssertFalse(MorningTodo.isActive(date(2026, 11, 30, 7, 39), calendar: cal))
        XCTAssertTrue(MorningTodo.isActive(date(2026, 11, 30, 7, 40), calendar: cal))
        XCTAssertTrue(MorningTodo.isActive(date(2026, 11, 30, 10, 29), calendar: cal))
        XCTAssertFalse(MorningTodo.isActive(date(2026, 11, 30, 10, 30), calendar: cal))
        // Friday 4 Dec 2026
        XCTAssertTrue(MorningTodo.isActive(date(2026, 12, 4, 9, 0), calendar: cal))
    }

    func testWeekendOff() {
        XCTAssertFalse(MorningTodo.isActive(date(2026, 12, 5, 9, 0), calendar: cal))   // Saturday
        XCTAssertFalse(MorningTodo.isActive(date(2026, 12, 6, 9, 0), calendar: cal))   // Sunday
    }

    func testRooms() {
        XCTAssertEqual(MorningTodo.items.count, 20)
        XCTAssertEqual(MorningTodo.items.first, "Zimmer 201")
        XCTAssertEqual(MorningTodo.items.last, "Zimmer 220")
    }

    func testEveryRoomHasAName() {
        for item in MorningTodo.items {
            XCTAssertNotNil(MorningTodo.defaultNames[MorningTodo.room(item)], item)
        }
    }

    func testRoomNumber() {
        XCTAssertEqual(MorningTodo.room("Zimmer 214"), "214")
    }

    func testDayKey() {
        XCTAssertEqual(MorningTodo.dayKey(date(2026, 11, 30, 8, 0), calendar: cal), "morningTodo.2026-11-30")
    }
}
