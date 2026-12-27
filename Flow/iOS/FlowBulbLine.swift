import Foundation
import Network

extension FlowBulb {
    /// the only address there is: the user's own lamp (`Lamp.mine`)
    static let mine = FlowBulb(line: { try await BulbTalk($0, $1, host: "192.168.0.71", port: 38899).run(until: $2) })
}

/// One question to one address. Packets can get lost, so it is asked again a few times; every question names a fixed state,
/// so that does no harm.
final class BulbTalk: @unchecked Sendable {
    private static let waits = [0.25, 0.25, 0.4, 0.6, 0.8, 1.0]

    private let question: Data, method: String, connection: NWConnection
    /// everything below only here
    private let queue = DispatchQueue(label: "flow.lamp")
    private var next: CheckedContinuation<BulbAnswer.Result, Error>?
    private var why = LampFault.noAnswer
    private var sending = false

    init(_ question: Data, _ method: String, host: NWEndpoint.Host, port: NWEndpoint.Port) {
        self.question = question
        self.method = method
        let way = NWParameters.udp
        // the address belongs to the home network, not to the mobile one
        way.prohibitedInterfaceTypes = [.cellular]
        connection = NWConnection(host: host, port: port, using: way)
    }

    func run(until: Date) async throws -> BulbAnswer.Result {
        let left = until.timeIntervalSinceNow
        guard left > 0 else { throw LampFault.noAnswer }
        return try await withCheckedThrowingContinuation { next in
            queue.async {
                self.next = next
                self.connection.stateUpdateHandler = { self.changed($0) }
                self.connection.start(queue: self.queue)
            }
            queue.asyncAfter(deadline: .now() + left) { self.finish(.failure(self.why)) }
        }
    }

    private func changed(_ state: NWConnection.State) {
        switch state {
        case .ready:
            why = .noAnswer
            guard !sending else { return }
            sending = true
            listen()
            send(0)
        case .waiting:
            // can still become ready: the Wi-Fi of a locked iPhone needs a moment
            why = connection.currentPath?.unsatisfiedReason == .localNetworkDenied ? .notAllowed : .noNetwork
        case .failed: finish(.failure(.noNetwork))
        default: break
        }
    }

    private func send(_ n: Int) {
        guard next != nil else { return }
        guard n < Self.waits.count else { return finish(.failure(.noAnswer)) }
        connection.send(content: question, completion: .contentProcessed { _ in })
        queue.asyncAfter(deadline: .now() + Self.waits[n]) { self.send(n + 1) }
    }

    private func listen() {
        connection.receiveMessage { data, _, _, error in
            if let data, let a = try? JSONDecoder().decode(BulbAnswer.self, from: data), a.method == self.method {
                if let r = a.result { self.finish(.success(r)) } else { self.finish(.failure(.noAnswer)) }
            } else if error == nil, self.next != nil {
                self.listen()
            }
        }
    }

    private func finish(_ result: Result<BulbAnswer.Result, LampFault>) {
        guard let n = next else { return }
        next = nil
        connection.stateUpdateHandler = nil
        connection.cancel()
        n.resume(with: result)
    }
}
