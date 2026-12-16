import Foundation

/// Minimal HTTP client for talking to engines and to the helper.
public enum HTTPClient {
    public struct Response: Sendable {
        public var status: Int
        public var body: Data
        public var json: JSONValue? { try? GhostJSON.decoder().decode(JSONValue.self, from: body) }
    }

    public static func request(_ url: URL, method: String = "GET", json body: JSONValue? = nil,
                               headers: [String: String] = [:], timeout: Double = 10) async throws -> Response {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder().encode(body)
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.connectionProxyDictionary = [:]   // never route localhost traffic through a proxy
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: req)
        return Response(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, body: data)
    }

    /// POSTs JSON and yields the response's lines as they arrive (server-sent events).
    /// The first value is the HTTP status as "status: N".
    public static func streamLines(_ url: URL, json body: JSONValue, timeout: Double, headers: [String: String] = [:]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
                req.httpBody = try? JSONEncoder().encode(body)
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = timeout
                config.timeoutIntervalForResource = timeout
                config.connectionProxyDictionary = [:]
                let session = URLSession(configuration: config)
                defer { session.invalidateAndCancel() }
                do {
                    let (bytes, resp) = try await session.bytes(for: req)
                    continuation.yield("status: \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// True if GET `url` returns 200 within `timeout`.
    public static func isHealthy(_ url: URL, timeout: Double = 2) async -> Bool {
        (try? await request(url, timeout: timeout))?.status == 200
    }
}
