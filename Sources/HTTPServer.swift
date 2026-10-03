import Foundation
import Network

// A deliberately tiny HTTP/1.1 server on Network.framework: GET only, no request
// bodies, keep-alive. Enough for one phone talking to the Mac on the LAN.

struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]   // names lower-cased
    let remoteAddress: String       // client IP, e.g. "192.168.1.23"

    func cookie(_ name: String) -> String? {
        guard let raw = headers["cookie"] else { return nil }
        for part in raw.split(separator: ";") {
            let kv = part.split(separator: "=", maxSplits: 1)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, kv[0] == name { return kv[1] }
        }
        return nil
    }
}

struct HTTPResponse {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    static func text(_ status: Int, _ text: String) -> HTTPResponse {
        HTTPResponse(status: status,
                     headers: ["Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store"],
                     body: Data(text.utf8))
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 503: return "Service Unavailable"
        default:  return "Status"
        }
    }
}

final class HTTPServer {
    typealias Handler = (HTTPRequest, @escaping (HTTPResponse) -> Void) -> Void

    private let queue = DispatchQueue(label: "screenpeek.http")
    private let handler: Handler
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// `onState` gets nil once listening, or an error message.
    func start(port: UInt16, onState: @escaping (String?) -> Void) {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port),
              let listener = try? NWListener(using: params, on: nwPort) else {
            onState("cannot listen on port \(port)")
            return
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:           onState(nil)
            case .failed(let err): onState("port \(port): \(err.localizedDescription)")
            default:               break
            }
        }
        listener.newConnectionHandler = { [weak self] nw in
            guard let self = self else { return }
            let conn = HTTPConnection(nw, queue: self.queue, handler: self.handler)
            let key = ObjectIdentifier(conn)
            self.connections[key] = conn
            conn.onClose = { [weak self] in self?.connections[key] = nil }
            conn.start()
        }
        listener.start(queue: queue)
        self.listener = listener
    }
}

private final class HTTPConnection {
    private static let maxHeader = 32 * 1024
    private static let terminator = Data("\r\n\r\n".utf8)

    private let conn: NWConnection
    private let queue: DispatchQueue
    private let handler: HTTPServer.Handler
    private var buffer = Data()
    private var closed = false
    var onClose: (() -> Void)?

    init(_ conn: NWConnection, queue: DispatchQueue, handler: @escaping HTTPServer.Handler) {
        self.conn = conn
        self.queue = queue
        self.handler = handler
    }

    func start() {
        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        conn.start(queue: queue)
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self = self, !self.closed else { return }
            if let data = data { self.buffer.append(data) }
            // A request is in flight: reading resumes once its response is sent.
            if self.handleBufferedRequest() { return }
            if isComplete || error != nil || self.buffer.count > HTTPConnection.maxHeader {
                self.close()
                return
            }
            self.receive()
        }
    }

    /// Dispatches one complete request from the buffer; false if none is complete yet.
    private func handleBufferedRequest() -> Bool {
        guard let end = buffer.range(of: HTTPConnection.terminator) else { return false }
        let head = buffer.subdata(in: buffer.startIndex..<end.lowerBound)
        buffer.removeSubrange(buffer.startIndex..<end.upperBound)

        guard let request = HTTPConnection.parse(head, from: remoteAddress) else {
            send(.text(400, "Bad Request"), keepAlive: false)
            return true
        }
        let keepAlive = request.headers["connection"]?.lowercased() != "close"
        handler(request) { [weak self] response in
            self?.queue.async { self?.send(response, keepAlive: keepAlive) }
        }
        return true
    }

    private func send(_ response: HTTPResponse, keepAlive: Bool) {
        guard !closed else { return }
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = keepAlive ? "keep-alive" : "close"
        var head = "HTTP/1.1 \(response.status) \(HTTPResponse.reason(response.status))\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(response.body)
        conn.send(content: out, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            if error != nil || !keepAlive { self.close(); return }
            if !self.handleBufferedRequest() { self.receive() }
        })
    }

    private func close() {
        guard !closed else { return }
        closed = true
        conn.cancel()
        onClose?()
        onClose = nil
    }

    private var remoteAddress: String {
        guard case .hostPort(let host, _) = conn.endpoint else { return "?" }
        var address = "\(host)"
        if let percent = address.firstIndex(of: "%") { address = String(address[..<percent]) }  // fe80::1%en0
        if address.hasPrefix("::ffff:") { address.removeFirst(7) }   // IPv4-mapped IPv6
        return address
    }

    private static func parse(_ head: Data, from remoteAddress: String) -> HTTPRequest? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let components = URLComponents(string: String(requestLine[1]))
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return HTTPRequest(method: String(requestLine[0]),
                           path: components?.path ?? "/",
                           query: query,
                           headers: headers,
                           remoteAddress: remoteAddress)
    }
}
