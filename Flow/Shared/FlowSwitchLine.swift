import Foundation

extension FlowSwitchWay {
    /// https only, nothing is kept, and the key goes to nobody else
    static let web: Line = { key, path, body, until in
        guard let url = URL(string: "https://\(key.host)/\(path)"), url.host == key.host else { throw LampFault.wrongKey }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: max(1, until.timeIntervalSinceNow))
        request.setValue("Bearer \(key.key)", forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        do {
            let (data, response) = try await FlowSwitchWay.session.data(for: request, delegate: StayHere())
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch let e as URLError {
            throw e.code == .timedOut ? LampFault.noAnswer : LampFault.noInternet
        }
    }

    private static let session = URLSession(configuration: .ephemeral)
}

/// follows no redirect, the key would go along
private final class StayHere: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
