import XCTest
@testable import Sage

final class PlacesTests: XCTestCase {
    private var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich")!
        return c
    }()

    private let home = (lat: 46.8110, lon: 7.4789)
    private let work = (lat: 46.9480, lon: 7.4474)      // ~15 km away

    /// `day` counts from 30 Nov 2026 (a Monday): 29 = Sunday, 31 = Tuesday 1 Dec, 32 = Wednesday 2 Dec
    private func t(_ day: Int, _ h: Int, _ m: Int = 0) -> Double {
        let monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 30))!
        return cal.date(byAdding: DateComponents(day: day - 30, hour: h, minute: m), to: monday)!.timeIntervalSince1970
    }

    /// fixes every 10 s at a point (± a few metres of noise)
    private func stay(_ tr: inout PlaceTracker, _ book: inout PlaceBook, at p: (lat: Double, lon: Double), from: Double, to: Double) -> [PlaceTracker.Event] {
        var ev: [PlaceTracker.Event] = []
        var s = from
        var k = 0.0
        while s < to {
            let jitter = sin(k) * 0.00005
            ev += tr.fix(t: s, lat: p.lat + jitter, lon: p.lon - jitter, accuracy: 10, speed: 0, book: &book, calendar: cal)
            s += 10; k += 1
        }
        return ev
    }

    private func travel(_ tr: inout PlaceTracker, _ book: inout PlaceBook, from a: (lat: Double, lon: Double), to b: (lat: Double, lon: Double), start: Double, minutes: Double) -> [PlaceTracker.Event] {
        var ev: [PlaceTracker.Event] = []
        let n = Int(minutes * 6)
        for i in 0...n {
            let f = Double(i) / Double(n)
            ev += tr.fix(t: start + Double(i) * 10, lat: a.lat + (b.lat - a.lat) * f, lon: a.lon + (b.lon - a.lon) * f,
                         accuracy: 10, speed: 12, book: &book, calendar: cal)
        }
        return ev
    }

    func testDistance() {
        XCTAssertEqual(Geo.distance(46.0, 7.0, 46.001, 7.0), 111.3, accuracy: 1)
        XCTAssertEqual(Geo.text(1234), "1.2 km")
        XCTAssertEqual(Geo.text(320), "300 m")
    }

    func testStayAfterTenMinutesNotBefore() {
        var tr = PlaceTracker(), book = PlaceBook()
        var ev = stay(&tr, &book, at: home, from: t(30, 20), to: t(30, 20, 9))
        XCTAssertTrue(ev.isEmpty)
        ev = stay(&tr, &book, at: home, from: t(30, 20, 9), to: t(30, 20, 15))
        XCTAssertEqual(ev.count, 1)
        XCTAssertEqual(book.places.count, 1)
        if case .staying(let id, let since) = tr.state {
            XCTAssertNotNil(id)
            XCTAssertEqual(since, t(30, 20), accuracy: 1)        // dated back to the first fix
        } else { XCTFail("not staying") }
    }

    func testHomeAndWorkLearnedOverAWeek() {
        var tr = PlaceTracker(), book = PlaceBook()
        // Mon 30 Nov .. Wed 2 Dec: nights at home, 08:30-17:00 at work
        _ = stay(&tr, &book, at: home, from: t(29, 22), to: t(30, 7, 50))
        for d in [30, 31, 32] {      // Mon, Tue, Wed
            _ = travel(&tr, &book, from: home, to: work, start: t(d, 7, 50), minutes: 30)
            _ = stay(&tr, &book, at: work, from: t(d, 8, 20), to: t(d, 17))
            _ = travel(&tr, &book, from: work, to: home, start: t(d, 17), minutes: 30)
            _ = stay(&tr, &book, at: home, from: t(d, 17, 30), to: t(d + 1, 7, 50))
        }
        XCTAssertEqual(book.places.count, 2)
        let h = try! XCTUnwrap(book.home), w = try! XCTUnwrap(book.work)
        XCTAssertLessThan(Geo.distance(h.lat, h.lon, home.lat, home.lon), 50)
        XCTAssertLessThan(Geo.distance(w.lat, w.lon, work.lat, work.lon), 50)
        XCTAssertEqual(book.label(h), "Home")
        XCTAssertEqual(book.label(w), "Work")
        XCTAssertEqual(book.symbol(w), "🏢")
    }

    func testLeavingAndHeadingHome() {
        var tr = PlaceTracker(), book = PlaceBook()
        _ = stay(&tr, &book, at: home, from: t(30, 1), to: t(30, 4))
        let homeID = book.places[0].id
        _ = stay(&tr, &book, at: work, from: t(30, 9), to: t(30, 10))           // a new place (jumped there)
        XCTAssertEqual(book.places.count, 2)
        // driving from work towards home
        let ev = travel(&tr, &book, from: work, to: home, start: t(30, 10), minutes: 20)
        XCTAssertTrue(ev.contains { if case .left = $0 { return true }; return false })
        if case .moving(_, _, let towards, let distance, _) = tr.state {
            XCTAssertEqual(towards, homeID)
            XCTAssertNotNil(distance)
        } else { XCTFail("not moving: \(tr.state)") }
        // and arriving there
        let back = stay(&tr, &book, at: home, from: t(30, 10, 21), to: t(30, 10, 40))
        XCTAssertTrue(back.contains { if case .arrived(let id, _) = $0 { return id == homeID }; return false })
    }

    func testBadFixesIgnored() {
        var tr = PlaceTracker(), book = PlaceBook()
        let ev = tr.fix(t: 0, lat: 1, lon: 1, accuracy: 500, speed: 0, book: &book)
        XCTAssertTrue(ev.isEmpty)
        XCTAssertEqual(tr.state, .unknown)
    }

    func testNamesWin() {
        var book = PlaceBook()
        let id = book.add(lat: 1, lon: 1, at: Date())
        book.places[0].name = "Gym"
        XCTAssertEqual(book.label(book.places[0]), "Gym")
        XCTAssertEqual(book.place(near: 1.0005, 1)?.id, id)
        XCTAssertNil(book.place(near: 1.01, 1))
        XCTAssertEqual(PlaceBook.decode(book.data), book)
    }
}
