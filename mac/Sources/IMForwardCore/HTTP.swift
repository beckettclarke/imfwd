import Foundation
import Network

public struct HTTPRequest: Sendable {
    public let method: String
    public let path: String
    public let query: [String: String]
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    public static func text(_ string: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data(string.utf8))
    }

    public static func data(_ data: Data, type: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": type, "Cache-Control": "no-cache"], body: data)
    }
}

/// Loopback-only static server. Mirrors the production topology: the app shell
/// comes from one directory and the exported data from another, so the same
/// files can later be uploaded to R2 and fronted by the Worker unchanged.
public final class StaticServer: @unchecked Sendable {
    private let root: URL
    private let web: URL
    private let port: UInt16
    private let queue = DispatchQueue(label: "ca.beckettclarke.imforward.http")
    private var listener: NWListener?

    public init(root: URL, web: URL, port: UInt16 = 8080) {
        self.root = root
        self.web = web
        self.port = port
    }

    /// The port actually bound, which differs from `port` when 0 was requested.
    public var boundPort: UInt16 { listener?.port?.rawValue ?? port }

    public func start() throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)

        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.handle(connection) }

        // Wait for the socket so a busy port is reported here rather than as a
        // silently dead tab in the browser.
        let semaphore = DispatchSemaphore(value: 0)
        var failure: Error?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready:
                semaphore.signal()
            case .failed(let error):
                failure = error
                semaphore.signal()
            default:
                break
            }
        }

        listener.start(queue: queue)
        semaphore.wait()

        if let failure { throw failure }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }

            var buffer = buffer
            if let data { buffer.append(data) }

            if let terminator = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(data: buffer[..<terminator.lowerBound], encoding: .utf8) ?? ""
                self.send(self.route(Self.parse(head)), over: connection)
                return
            }

            if isComplete || error != nil || buffer.count > 64 * 1024 {
                self.send(HTTPResponse(status: 400), over: connection)
                return
            }

            self.receive(connection, buffer: buffer)
        }
    }

    private func route(_ request: HTTPRequest) -> HTTPResponse {
        let raw = request.path.isEmpty || request.path == "/" ? "/index.html" : request.path
        let segments = raw.split(separator: "/").filter { $0 != "." && $0 != ".." }
        let relative = segments.joined(separator: "/")

        if let response = serve(web.appendingPathComponent(relative)) { return response }
        if let response = serve(root.appendingPathComponent(relative)) { return response }

        // Chat deep links are client-side routes, not files.
        if relative.split(separator: "/").last?.contains(".") == false {
            return serve(web.appendingPathComponent("index.html")) ?? HTTPResponse(status: 404)
        }

        return HTTPResponse(status: 404)
    }

    private func serve(_ url: URL) -> HTTPResponse? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url)
        else { return nil }
        return .data(data, type: Self.contentType(for: url))
    }

    private func send(_ response: HTTPResponse, over connection: NWConnection) {
        var head = "HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n"
        var headers = response.headers
        headers["Content-Length"] = String(response.body.count)
        headers["Connection"] = "close"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            head += "\(key): \(value)\r\n"
        }
        head += "\r\n"

        var payload = Data(head.utf8)
        payload.append(response.body)

        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func parse(_ head: String) -> HTTPRequest {
        let requestLine = head.components(separatedBy: "\r\n").first ?? "GET / HTTP/1.1"
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        let method = parts.count > 0 ? String(parts[0]) : "GET"
        let target = parts.count > 1 ? String(parts[1]) : "/"
        let pieces = target.split(separator: "?", maxSplits: 1)

        var query: [String: String] = [:]
        if pieces.count > 1 {
            for pair in pieces[1].split(separator: "&") {
                let pairParts = pair.split(separator: "=", maxSplits: 1)
                let key = String(pairParts[0]).removingPercentEncoding ?? String(pairParts[0])
                let value = pairParts.count > 1 ? (String(pairParts[1]).removingPercentEncoding ?? String(pairParts[1])) : ""
                query[key] = value
            }
        }

        return HTTPRequest(method: method, path: String(pieces[0]), query: query)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 404: return "Not Found"
        default: return "Status"
        }
    }

    private static func contentType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "jsonl": return "application/x-ndjson; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        case "webmanifest": return "application/manifest+json"
        default: return "application/octet-stream"
        }
    }
}
