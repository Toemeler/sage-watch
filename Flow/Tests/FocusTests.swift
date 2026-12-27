import SwiftUI
import UIKit
import XCTest
@testable import SageFlow

/// The Focus filter and the outlines of its symbols. Which Focus is on can only be seen on the real devices.
final class FocusTests: XCTestCase {
    /// What stands there without the user is also what comes when the Focus ends. A moon here would never go away.
    func testNothingIsChosenByItself() async {
        XCTAssertNil(ShowFocusIcon().icon)
        let context = FocusIcon.allCases.compactMap { FocusIcon.caseDisplayRepresentations[$0] }
        XCTAssertEqual(context.count, 9, "every symbol has a name in the settings")
        XCTAssertEqual(FocusIcon.work.name, "Arbeiten")
        XCTAssertEqual(Set(FocusIcon.allCases.map { $0.look.symbol }).count, 9)
    }

    /// without the private file these have to exist, otherwise nothing is seen
    func testEverySpareSymbolExists() {
        for icon in FocusIcon.allCases { XCTAssertNotNil(UIImage(systemName: icon.look.spare), icon.look.spare) }
    }

    func testOutlines() throws {
        let file = Data(#"{"moon.fill":{"w":11.5,"h":10,"parts":[[[0,0],[11.5,0],[11.5,0,11.5,10,11.5,10],[0,10]]]}}"#.utf8)
        let outlines = try XCTUnwrap(FocusOutlines(file)), path = try XCTUnwrap(outlines.path("moon.fill"))
        // in the middle, on half points, and standing on its line
        XCTAssertEqual(path.boundingRect, CGRect(x: 75.5, y: 6, width: 11.5, height: 10))
        XCTAssertNil(outlines.path("car.fill"))
        XCTAssertNil(FocusOutlines(Data(#"{"moon.fill":{"w":1,"h":1,"parts":[[[0,0],[1,2,3]]]}}"#.utf8)), "a broken file does not count")
        XCTAssertNil(FocusOutlines(Data(#"{"moon.fill":{"w":1,"h":1,"parts":[[]]}}"#.utf8)))
    }
}
