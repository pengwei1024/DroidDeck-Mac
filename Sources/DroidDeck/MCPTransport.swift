import Foundation
import Network

/// Stateless MCP Streamable HTTP. Each connection carries one JSON POST.
@MainActor
final class MCPTransport {
    static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26"]
    typealias Handler = @MainActor (Data) async -> Data?

    private var listener: NWListener?
    private var clients: [ObjectIdentifier: (NWConnection, Task<Void, Never>)] = [:]

    func start(port: UInt16, state: @escaping @MainActor (Result<UInt16, Error>) -> Void,
               handle: @escaping Handler) throws {
        stop()
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        let server = try NWListener(using: parameters)
        listener = server
        server.stateUpdateHandler = { [weak self, weak server] change in
            Task { @MainActor [weak self, weak server] in
                guard let self, let server, self.listener === server else { return }
                switch change {
                case .ready:
                    if let bound = server.port { state(.success(bound.rawValue)) }
                case .failed(let error), .waiting(let error):
                    self.stop()
                    let detail = error == .posix(.EADDRINUSE) ? "端口已被占用，请更换端口。" : error.localizedDescription
                    state(.failure(Failure("无法启动 MCP 服务。\(detail)")))
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self, weak server] connection in
            Task { @MainActor [weak self, weak server] in
                guard let self, let server, self.listener === server, let bound = server.port,
                      self.clients.count < 16 else { connection.cancel(); return }
                self.accept(connection, port: bound.rawValue, handle: handle)
            }
        }
        server.start(queue: .main)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for (connection, task) in clients.values {
            task.cancel()
            connection.forceCancel()
        }
        clients.removeAll()
    }

    private func accept(_ connection: NWConnection, port: UInt16, handle: @escaping Handler) {
        let key = ObjectIdentifier(connection)
        connection.start(queue: .main)
        let task = Task { [weak self] in
            defer {
                connection.cancel()
                self?.clients[key] = nil
            }
            guard !Task.isCancelled else { return }
            var timeout = Self.deadline(connection, seconds: 10)
            defer { timeout.cancel() }
            do {
                let body = try await Self.request(connection, port: port)
                try Task.checkCancellation()
                timeout.cancel()
                timeout = Self.deadline(connection, seconds: 120)
                let reply = await handle(body)
                try Task.checkCancellation()
                await Self.send(connection, status: reply == nil ? "202 Accepted" : "200 OK", body: reply)
            } catch let failure as HTTPError {
                await Self.send(connection, status: failure.rawValue)
            } catch { /* Connection closed or service stopped. */ }
        }
        clients[key] = (connection, task)
    }

    private static func deadline(_ connection: NWConnection, seconds: Int) -> Task<Void, Error> {
        Task {
            try await Task.sleep(for: .seconds(seconds))
            connection.forceCancel()
        }
    }

    private static func send(_ connection: NWConnection, status: String, body: Data? = nil) async {
        var head = "HTTP/1.1 \(status)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if status == HTTPError.method.rawValue { head += "Allow: POST\r\n" }
        if body != nil { head += "Content-Type: application/json\r\n" }
        head += "Content-Length: \(body?.count ?? 0)\r\n\r\n"
        var bytes = Data(head.utf8)
        if let body { bytes.append(body) }
        await withCheckedContinuation { done in
            connection.send(content: bytes, completion: .contentProcessed { _ in done.resume() })
        }
    }

    private enum HTTPError: String, Error {
        case bad = "400 Bad Request"
        case forbidden = "403 Forbidden"
        case route = "404 Not Found"
        case method = "405 Method Not Allowed"
        case length = "411 Length Required"
        case large = "413 Payload Too Large"
        case type = "415 Unsupported Media Type"
        case headers = "431 Request Header Fields Too Large"
    }

    private static func request(_ connection: NWConnection, port: UInt16) async throws -> Data {
        var bytes = Data()
        var length: Int?
        let separator = Data("\r\n\r\n".utf8)
        while true {
            let chunk: Data = try await withCheckedThrowingContinuation { next in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, error in
                    if let data, !data.isEmpty { next.resume(returning: data) }
                    else { next.resume(throwing: error ?? NWError.posix(.ECONNRESET)) }
                }
            }
            try Task.checkCancellation()
            let start = max(0, bytes.count - 3)
            bytes.append(chunk)
            if length == nil {
                guard let boundary = bytes.range(of: separator, in: start..<bytes.count) else {
                    if bytes.count > 16384 { throw HTTPError.headers }
                    continue
                }
                guard boundary.upperBound <= 16384 else { throw HTTPError.headers }
                length = try contentLength(bytes.prefix(boundary.lowerBound), port: port)
                bytes = Data(bytes.dropFirst(boundary.upperBound))
            }
            if let length, bytes.count >= length {
                guard bytes.count == length else { throw HTTPError.bad }
                return bytes
            }
        }
    }

    private static func contentLength(_ head: Data, port: UInt16) throws -> Int {
        guard let text = String(data: head, encoding: .ascii) else { throw HTTPError.bad }
        let lines = text.components(separatedBy: "\r\n")
        let request = lines[0].split(separator: " ")
        guard request.count == 3, ["HTTP/1.1", "HTTP/1.0"].contains(request[2]) else { throw HTTPError.bad }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw HTTPError.bad }
            let key = line[..<colon].lowercased()
            guard key.utf8.allSatisfy({ $0 > 32 && $0 < 127 }), headers[key] == nil else { throw HTTPError.bad }
            headers[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let host = headers["host"]?.lowercased(), ["127.0.0.1:\(port)", "localhost:\(port)"].contains(host),
              headers["origin"].map({ $0.lowercased() == "http://\(host)" }) ?? true else { throw HTTPError.forbidden }
        if let version = headers["mcp-protocol-version"], !supportedVersions.contains(version) { throw HTTPError.bad }
        guard request[1] == "/mcp" else { throw HTTPError.route }
        guard request[0] == "POST" else { throw HTTPError.method }
        let type = headers["content-type"]?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)
        guard type?.lowercased() == "application/json", headers["content-encoding"] == nil else { throw HTTPError.type }
        guard headers["transfer-encoding"] == nil else { throw HTTPError.bad }
        guard let raw = headers["content-length"] else { throw HTTPError.length }
        guard raw.utf8.allSatisfy({ (48...57).contains($0) }), let size = Int(raw), size > 0 else { throw HTTPError.bad }
        guard size <= 1024 * 1024 else { throw HTTPError.large }
        return size
    }
}
