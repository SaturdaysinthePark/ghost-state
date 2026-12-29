import Foundation
import Network

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    /// Header names are lower-cased.
    public var headers: [String: String]
    public var body: Data
    /// True when the request came from this Mac (the loopback interface). Set by the server.
    public var fromLoopback: Bool = true

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data(), fromLoopback: Bool = true) {
        self.method = method; self.path = path; self.query = query; self.headers = headers; self.body = body; self.fromLoopback = fromLoopback
    }
    /// Path segments, e.g. "/v1/engines/llamacpp/start" → ["v1", "engines", "llamacpp", "start"].
    public var segments: [String] { path.split(separator: "/").map(String.init) }
}

public struct HTTPResponse: Sendable {
    public enum Body: Sendable {
        case data(Data)
        /// Server-sent events: each element is written as one `data:` message until the stream ends
        /// or the client disconnects.
        case events(AsyncStream<String>)
        /// Raw bytes passed through as they arrive (a proxied engine response), until the stream
        /// ends or the client disconnects. The headers say what the bytes are.
        case stream(AsyncStream<Data>)
    }
    public var status: Int
    public var headers: [String: String]
    public var body: Body

    public init(status: Int, headers: [String: String] = [:], body: Body = .data(Data())) {
        self.status = status; self.headers = headers; self.body = body
    }

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> HTTPResponse {
        let data = (try? GhostJSON.encoder().encode(value)) ?? Data("null".utf8)
        return HTTPResponse(status: status, headers: ["Content-Type": "application/json; charset=utf-8"], body: .data(data))
    }

    public static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(["error": JSONValue.string(message)], status: status)
    }
}

/// A small HTTP/1.1 server for localhost use: one request per connection (Connection: close),
/// bounded header and body sizes, and server-sent events. Built on Network.framework, no dependencies.
public final class HTTPServer: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    public static let maxHeaderBytes = 64 * 1024
    public static let maxBodyBytes = 4 * 1024 * 1024

    private let host: String
    private let requestedPort: UInt16
    /// Largest request body accepted; the model router allows long conversations.
    public let bodyLimit: Int
    private let handler: Handler
    /// Looks at a request's headers before its body is read, and may refuse it there.
    private let admit: (@Sendable (HTTPRequest) async -> HTTPResponse?)?
    /// The requests whose work stops when their client hangs up before the answer (streams always do).
    private let hangUpCancels: @Sendable (HTTPRequest) -> Bool
    /// How long a client may take to send its headers.
    static let headerTimeout: Double = 15
    private let queue = DispatchQueue(label: "ghoststate.http")
    private var listener: NWListener?
    private let lock = NSLock()

    public init(host: String = "127.0.0.1", port: UInt16, bodyLimit: Int = HTTPServer.maxBodyBytes,
                admit: (@Sendable (HTTPRequest) async -> HTTPResponse?)? = nil, hangUpCancels: @escaping @Sendable (HTTPRequest) -> Bool = { _ in false },
                handler: @escaping Handler) {
        self.hangUpCancels = hangUpCancels; self.host = host; self.requestedPort = port; self.handler = handler; self.bodyLimit = bodyLimit; self.admit = admit
    }

    /// Starts listening and returns the bound port (useful when `port` is 0).
    @discardableResult
    public func start(timeout: Double = 5) throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        let listener = try NWListener(using: params)
        let ready = DispatchSemaphore(value: 0)
        let failure = LockedBox<Error?>(nil)
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let e): failure.set(e); ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + timeout) == .success else {
            listener.cancel(); throw HTTPServerError.startTimedOut
        }
        if let e = failure.get() { listener.cancel(); throw e }
        lock.withLock { self.listener = listener }
        return listener.port?.rawValue ?? requestedPort
    }

    static func isLoopback(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || a.asIPv4?.isLoopback == true
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }

    public func stop() {
        lock.withLock { listener?.cancel(); listener = nil }
    }

    private func accept(_ conn: NWConnection) {
        conn.start(queue: queue)
        let gotHeaders = LockedBox(false)
        queue.asyncAfter(deadline: .now() + HTTPServer.headerTimeout) { if !gotHeaders.get() { conn.cancel() } }
        receive(conn, buffer: Data(), gotHeaders: gotHeaders)
    }

    private func receive(_ conn: NWConnection, buffer: Data, gotHeaders: LockedBox<Bool>) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { conn.cancel(); return }
            var buf = buffer
            if let data { buf.append(data) }
            if error != nil { conn.cancel(); return }
            switch HTTPServer.parse(buf, bodyLimit: self.bodyLimit) {
            case .needMore:
                if isComplete { conn.cancel(); return }
                if buf.count > HTTPServer.maxHeaderBytes + self.bodyLimit { self.reject(conn, 413); return }
                // Headers are in and the body is still coming: refuse a stranger now, not after 64 MB.
                if !gotHeaders.get(), case .complete(var head) = HTTPServer.parse(buf, bodyLimit: self.bodyLimit, headersOnly: true) {
                    gotHeaders.set(true)
                    if let admit = self.admit {
                        head.fromLoopback = HTTPServer.isLoopback(conn.endpoint)
                        let request = head, received = buf
                        Task {
                            if let refusal = await admit(request) { self.send(refusal, on: conn) }
                            else { self.receive(conn, buffer: received, gotHeaders: gotHeaders) }
                        }
                        return
                    }
                }
                self.receive(conn, buffer: buf, gotHeaders: gotHeaders)
            case .invalid(let status):
                gotHeaders.set(true)
                self.reject(conn, status)
            case .complete(var request):
                gotHeaders.set(true)
                request.fromLoopback = HTTPServer.isLoopback(conn.endpoint)
                let handler = self.handler, asked = request
                let work = Task {
                    let response = await handler(asked)
                    self.send(response, on: conn)
                }
                // Nothing more is due from the client: the connection ending means it has gone.
                if self.hangUpCancels(asked) {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, isComplete, error in if isComplete || error != nil { work.cancel() } }
                }
            }
        }
    }

    private func reject(_ conn: NWConnection, _ status: Int) {
        send(.error(status, HTTPServer.reason(status)), on: conn)
    }

    private func send(_ response: HTTPResponse, on conn: NWConnection) {
        var head = "HTTP/1.1 \(response.status) \(HTTPServer.reason(response.status))\r\n"
        var headers = response.headers
        headers["Connection"] = "close"
        headers["Cache-Control"] = headers["Cache-Control"] ?? "no-store"
        switch response.body {
        case .data(let body):
            headers["Content-Length"] = String(body.count)
            for (k, v) in headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
            var out = Data((head + "\r\n").utf8)
            out.append(body)
            conn.send(content: out, completion: .contentProcessed { _ in conn.cancel() })
        case .events(let stream):
            headers["Content-Type"] = "text/event-stream"
            headers["X-Accel-Buffering"] = "no"
            for (k, v) in headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
            conn.send(content: Data((head + "\r\n").utf8), completion: .contentProcessed { _ in })
            Task {
                for await message in stream {
                    let frame = message.split(separator: "\n", omittingEmptySubsequences: false)
                        .map { "data: \($0)" }.joined(separator: "\n") + "\n\n"
                    let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                        conn.send(content: Data(frame.utf8), completion: .contentProcessed { c.resume(returning: $0 == nil) })
                    }
                    if !ok || conn.state != .ready { break }
                }
                conn.cancel()
            }
        case .stream(let stream):
            for (k, v) in headers.sorted(by: { $0.key < $1.key }) { head += "\(k): \(v)\r\n" }
            conn.send(content: Data((head + "\r\n").utf8), completion: .contentProcessed { _ in })
            Task {
                for await chunk in stream {
                    let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                        conn.send(content: chunk, completion: .contentProcessed { c.resume(returning: $0 == nil) })
                    }
                    if !ok || conn.state != .ready { break }   // client went away: stop reading upstream
                }
                conn.cancel()
            }
        }
    }

    enum ParseResult { case needMore, invalid(Int), complete(HTTPRequest) }

    /// `headersOnly`: complete as soon as the headers are, with an empty body.
    static func parse(_ buf: Data, bodyLimit: Int = maxBodyBytes, headersOnly: Bool = false) -> ParseResult {
        guard let headerEnd = buf.range(of: Data("\r\n\r\n".utf8)) else {
            return buf.count > maxHeaderBytes ? .invalid(431) : .needMore
        }
        guard let head = String(data: buf[..<headerEnd.lowerBound], encoding: .utf8) else { return .invalid(400) }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { return .invalid(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid(400) }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .invalid(501) }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .invalid(400) }
        guard length <= bodyLimit else { return .invalid(413) }
        let bodyStart = headerEnd.upperBound
        guard headersOnly || buf.count - bodyStart >= length else { return .needMore }
        let body = headersOnly ? Data() : buf.subdata(in: bodyStart..<(bodyStart + length))

        let target = String(requestLine[1])
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let path = comps?.percentEncodedPath.removingPercentEncoding ?? target
        return .complete(HTTPRequest(method: String(requestLine[0]), path: path, query: query, headers: headers, body: body))
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"; case 202: return "Accepted"; case 204: return "No Content"
        case 400: return "Bad Request"; case 401: return "Unauthorized"; case 403: return "Forbidden"
        case 404: return "Not Found"; case 405: return "Method Not Allowed"; case 409: return "Conflict"
        case 413: return "Payload Too Large"; case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"; case 501: return "Not Implemented"; case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "Status"
        }
    }
}

public enum HTTPServerError: Error, LocalizedError {
    case startTimedOut
    public var errorDescription: String? { "The server did not start in time" }
}

/// A tiny lock-protected box for passing values out of callbacks.
public final class LockedBox<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    public init(_ value: T) { self.value = value }
    public func get() -> T { lock.withLock { value } }
    public func set(_ v: T) { lock.withLock { value = v } }
    public func update(_ body: (inout T) -> Void) { lock.withLock { body(&value) } }
}
