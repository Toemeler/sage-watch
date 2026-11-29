import XCTest
@testable import Sage

final class SmartThingsTests: XCTestCase {
    private var saved: Data?

    override func setUp() {
        saved = UserDefaults.standard.data(forKey: SmartThings.key)
        UserDefaults.standard.removeObject(forKey: SmartThings.key)
    }

    override func tearDown() {
        UserDefaults.standard.set(saved, forKey: SmartThings.key)
    }

    private func auth(issued: Double, refresh: String = "r1", devices: [String: String] = ["192.168.0.71": "dev-tom"]) -> STAuth {
        STAuth(clientId: "c", clientSecret: "s", accessToken: "a", refreshToken: refresh, expires: 0, issued: issued,
               devices: devices, labels: ["192.168.0.71": "Tom"])
    }

    private func data(_ a: STAuth) -> Data { try! JSONEncoder().encode(a) }

    func testAdoptTakesNewerSignInOnly() {
        XCTAssertTrue(SmartThings.adopt(data(auth(issued: 10, refresh: "first"))))
        // the watch renewed meanwhile: the same sign-in from the iPhone must not bring the old token back
        var renewed = SmartThings.auth!
        renewed.refreshToken = "renewed"
        SmartThings.auth = renewed
        XCTAssertFalse(SmartThings.adopt(data(auth(issued: 10, refresh: "first"))))
        XCTAssertEqual(SmartThings.auth?.refreshToken, "renewed")
        // a newer sign-in replaces it
        XCTAssertTrue(SmartThings.adopt(data(auth(issued: 20, refresh: "second"))))
        XCTAssertEqual(SmartThings.auth?.refreshToken, "second")
    }

    func testAdoptUpdatesBulbListOfSameSignIn() {
        SmartThings.adopt(data(auth(issued: 10)))
        SmartThings.adopt(data(auth(issued: 10, devices: ["192.168.0.71": "dev-new"])))
        XCTAssertEqual(SmartThings.auth?.devices["192.168.0.71"], "dev-new")
    }

    func testCoversOnlyMappedBulbs() {
        XCTAssertFalse(SmartThings.covers(["192.168.0.71"]))
        SmartThings.adopt(data(auth(issued: 1)))
        XCTAssertTrue(SmartThings.covers(["192.168.0.71"]))
        XCTAssertFalse(SmartThings.covers(["192.168.0.219"]))
    }

    func testWatchOnlySwitchesTomsLamp() {
        XCTAssertEqual(Lamp.ips(Lamp.all), Lamp.mine)
        XCTAssertEqual(Lamp.ips("192.168.0.219"), Lamp.mine)      // another lamp: never switched from the watch
        XCTAssertEqual(Lamp.ips("192.168.0.148"), Lamp.mine)
        XCTAssertEqual(Lamp.mine, ["192.168.0.71"])
    }

    func testFormEncodesPlus() {
        let s = String(data: SmartThings.form(["refresh_token": "a+b/c="]), encoding: .utf8)!
        XCTAssertTrue(s.contains("refresh_token=a%2Bb/c%3D") || s.contains("refresh_token=a%2Bb%2Fc%3D"), s)
    }

    func testToggleWithoutSetupFailsFast() async {
        let r = await SmartThings.toggle(["192.168.0.71"])
        XCTAssertEqual(r[LampLink.okKey] as? Bool, false)
        XCTAssertNotNil(r[LampLink.errorKey])
    }

    func testNameFallsBackToSmartThingsLabel() {
        let names = UserDefaults.standard.dictionary(forKey: LampLink.namesKey)
        UserDefaults.standard.removeObject(forKey: LampLink.namesKey)
        defer { UserDefaults.standard.set(names, forKey: LampLink.namesKey) }
        SmartThings.adopt(data(auth(issued: 1)))
        XCTAssertEqual(Lamp.name("192.168.0.71"), "Tom")
    }
}
