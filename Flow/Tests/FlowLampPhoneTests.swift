import Network
import SwiftUI
import XCTest
@testable import SageFlow

/// The iPhone's side of the lamp: the real connection, but only to a pretended lamp inside this machine, and the page.
final class FlowLampPhoneTests: XCTestCase {
    /// answers on this machine only, and only from the `deaf`-th packet on
    private final class Listener: @unchecked Sendable {
        let queue = DispatchQueue(label: "pretend.lamp"), listener: NWListener
        private var deaf: Int, count = 0, connections: [NWConnection] = []
        var packets: Int { queue.sync { count } }

        init(deaf: Int) throws {
            self.deaf = deaf
            let way = NWParameters.udp
            way.requiredInterfaceType = .loopback
            listener = try NWListener(using: way, on: .any)
        }

        func start(_ test: XCTestCase) throws -> NWEndpoint.Port {
            let ready = test.expectation(description: "listens")
            listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
            listener.newConnectionHandler = { c in
                self.connections.append(c)
                c.start(queue: self.queue)
                self.hear(c)
            }
            listener.start(queue: queue)
            test.wait(for: [ready], timeout: 10)
            return try XCTUnwrap(listener.port)
        }

        func stop() {
            queue.sync {
                connections.forEach { $0.cancel() }
                connections = []
            }
            listener.cancel()
        }

        private func hear(_ c: NWConnection) {
            c.receiveMessage { data, _, _, error in
                guard data != nil, error == nil else { return }
                self.count += 1
                if self.count > self.deaf {
                    // an answer to something else first: it must not count
                    for reply in [#"{"method":"syncPilot","env":"pro","params":{}}"#, #"{"method":"getPilot","env":"pro","result":{"mac":"aa0000000001","state":true,"dimming":25,"temp":3000}}"#] {
                        c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
                    }
                }
                self.hear(c)
            }
        }
    }

    private let question = Data(#"{"method":"getPilot","params":{}}"#.utf8)

    func testAsksAgainWhenAPacketIsLost() async throws {
        let lamp = try Listener(deaf: 2), port = try await MainActor.run { try lamp.start(self) }
        defer { lamp.stop() }
        let a = try await BulbTalk(question, "getPilot", host: "127.0.0.1", port: port).run(until: Date().addingTimeInterval(5))
        XCTAssertEqual(a.dimming, 25)
        XCTAssertEqual(a.state, true)
        let sent = lamp.packets
        XCTAssertGreaterThanOrEqual(sent, 3)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(lamp.packets, sent, "quiet after the answer")
    }

    func testGivesUpInTime() async throws {
        let lamp = try Listener(deaf: .max), port = try await MainActor.run { try lamp.start(self) }
        defer { lamp.stop() }
        let start = Date()
        do {
            _ = try await BulbTalk(question, "getPilot", host: "127.0.0.1", port: port).run(until: start.addingTimeInterval(0.6))
            XCTFail("nobody answered")
        } catch { XCTAssertEqual(error as? LampFault, .noAnswer) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        let sent = lamp.packets
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(lamp.packets, sent, "nothing is sent after the time")

        do {
            _ = try await BulbTalk(question, "getPilot", host: "127.0.0.1", port: port).run(until: Date().addingTimeInterval(-1))
            XCTFail("too late")
        } catch { XCTAssertEqual(error as? LampFault, .noAnswer) }
        XCTAssertEqual(lamp.packets, sent)
    }

    @MainActor
    func testLampPage() async throws {
        let name = "lamp-page-\(UUID().uuidString)", store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let owner = BulbOwner(mac: "aa0000000001", module: "ESP24_SHRGB_01")
        let bulb = FlowBulb(line: { _, method, _ in
            method == "getPilot" ? BulbAnswer.Result(mac: "aa0000000001", state: true, dimming: 60, temp: 2700) : BulbAnswer.Result(mac: "aa0000000001", moduleName: "ESP24_SHRGB_01")
        }, memory: LampMemory(store: store))

        var found = await FlowLampPage.find(bulb)
        XCTAssertEqual(found, .unknown(owner))
        bulb.owner = owner
        found = await FlowLampPage.find(bulb)
        XCTAssertEqual(found, .mine(LampState(on: true, level: 60, tint: .white(2700))))
        XCTAssertEqual(FlowLampPage.text(LampState(on: true, level: 60)), "Lampe an, 60 %")
        XCTAssertEqual(FlowLampPage.text(LampState(on: false, level: 60)), "Lampe aus")
        let key = SwitchKey(host: "switch.example", key: "secret")
        func web(_ status: Int, _ key: SwitchKey?) -> FlowSwitchWay {
            FlowSwitchWay(line: { _, _, _, _ in (status, Data(#"{"now":9000,"light":{"on":true,"brightness":60,"at":1000}}"#.utf8)) }, key: { key })
        }
        let good = await FlowLampPage.ask(web(200, key)), bad = await FlowLampPage.ask(web(401, key))
        XCTAssertEqual(good, .mine(LampState(on: true, level: 60)))
        XCTAssertEqual(bad, .trouble(.wrongKey))

        guard let path = ProcessInfo.processInfo.environment["FACE_OUT"] else { throw XCTSkip("no FACE_OUT") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let dead = FlowBulb(line: { _, _, _ in throw LampFault.noAnswer }, memory: LampMemory(store: store))
        for (file, lamp, way, finding) in [("phone-lamp", bulb, web(200, key), found), ("phone-lamp-new", bulb, web(200, nil), .unknown(owner)),
                                           ("phone-lamp-trouble", dead, web(401, key), .trouble(.noAnswer))]
            as [(String, FlowBulb, FlowSwitchWay, FlowLampPage.Finding)] {
            bulb.owner = finding == found ? owner : nil
            let window = UIWindow(windowScene: scene)
            window.overrideUserInterfaceStyle = .dark
            window.rootViewController = UIHostingController(rootView: FlowLampPage(bulb: lamp, web: way, finding: finding))
            window.makeKeyAndVisible()
            try await Task.sleep(nanoseconds: 700_000_000)
            let picture = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) }
            try XCTUnwrap(picture.pngData()).write(to: folder.appendingPathComponent(file + ".png"))
            window.isHidden = true
        }
    }
}
