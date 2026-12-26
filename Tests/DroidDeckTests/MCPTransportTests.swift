import Foundation

@main @MainActor
struct MCPTransportTests {
    static func start(_ server: MCPTransport, port: UInt16 = 0,
                      handle: @escaping MCPTransport.Handler) async throws -> UInt16 {
        var result: Result<UInt16, Error>?
        try server.start(port: port, state: { result = $0 }, handle: handle)
        for _ in 0..<200 {
            if let result { return try result.get() }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw Failure("MCP startup timed out")
    }

    // Raw sockets permit deliberately malformed and split requests.
    nonisolated static func raw(_ parts: [String], port: UInt16) async throws -> Int {
        try await Task.detached {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw Failure("socket") }
            defer { close(fd) }
            var enabled: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled)))
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let connected = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connected == 0 else { throw Failure("connect") }
            for part in parts {
                let data = Data(part.utf8)
                let sent = data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
                guard sent == data.count else { throw Failure("send") }
                if parts.count > 1 { try await Task.sleep(for: .milliseconds(20)) }
            }
            var buffer = [UInt8](repeating: 0, count: 512)
            let received = recv(fd, &buffer, buffer.count, 0)
            guard received > 0 else { return 0 }
            let status = String(decoding: buffer.prefix(received), as: UTF8.self).split(separator: " ")
            return status.count >= 2 ? Int(status[1]) ?? 0 : 0
        }.value
    }

    static func main() async throws {
        let server = MCPTransport()
        defer { server.stop() }
        var received: [Data] = []
        let notify = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        let port = try await start(server) { bytes in
            received.append(bytes)
            return bytes == notify ? nil : bytes
        }
        guard port > 0 else { fatalError("port 0") }
        let address = "127.0.0.1:\(port)"
        let url = URL(string: "http://\(address)/mcp")!
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let payload = Data((#"{"value":""# + String(repeating: "测试", count: 20000) + #""}"#).utf8)
        request.httpBody = payload
        let (body, response) = try await URLSession.shared.data(for: request)
        precondition((response as? HTTPURLResponse)?.statusCode == 200 && response.mimeType == "application/json")
        precondition(body == payload && received == [payload])
        request.httpBody = notify
        request.setValue(MCPTransport.supportedVersions[0], forHTTPHeaderField: "MCP-Protocol-Version")
        let (empty, accepted) = try await URLSession.shared.data(for: request)
        precondition((accepted as? HTTPURLResponse)?.statusCode == 202 && empty.isEmpty && received.last == notify)
        print("OK  MCP JSON POST with UTF-8 and body in multiple frames, notification 202")

        let head = "POST /mcp HTTP/1.1\r\nHost: \(address)\r\nContent-Type: application/json\r\n"
        let end = "Content-Length: 2\r\n\r\n{}"
        let split = try await raw([head + "Origin: http://\(address)\r\nContent-Length: 2\r\n\r", "\n{", "}"], port: port)
        precondition(split == 200 && received.count == 3 && received.last == Data("{}".utf8))
        let rejected: [(String, Int)] = [
            ("GET /mcp HTTP/1.1\r\nHost: \(address)\r\n\r\n", 405),
            ("GET /other HTTP/1.1\r\nHost: \(address)\r\n\r\n", 404),
            ("GET /mcp HTTP/1.1\r\nHost: example.com:\(port)\r\n\r\n", 403),
            (head + "Origin: https://example.com\r\n" + end, 403),
            (head + "Origin: null\r\n" + end, 403),
            (head + "MCP-Protocol-Version: 2099-01-01\r\n" + end, 400),
            (head.replacingOccurrences(of: "application/json", with: "text/plain") + end, 415),
            (head + "Content-Length: 3\r\n" + end, 400),
            (head + "Transfer-Encoding: chunked\r\n" + end, 400),
            (head + "Content-Length: 1048577\r\n\r\n", 413),
            (head + "X-Long: " + String(repeating: "a", count: 16400) + "\r\n" + end, 431)
        ]
        for (request, code) in rejected {
            let status = try await raw([request], port: port)
            precondition(status == code, "expected \(code) got \(status)")
        }
        precondition(received.count == 3)
        print("OK  fragmented MCP request and \(rejected.count) HTTP rejection cases")

        let second = MCPTransport()
        defer { second.stop() }
        do {
            _ = try await start(second, port: port) { $0 }
            fatalError("duplicate port accepted")
        } catch {
            precondition(error.localizedDescription.contains("端口已被占用"), error.localizedDescription)
        }
        let incomplete = Task { try await raw([head], port: port) }
        try await Task.sleep(for: .milliseconds(100))
        server.stop()
        let closed = try await incomplete.value
        precondition(closed == 0)
        let rebound = try await start(server, port: port) { $0 }
        precondition(rebound == port)
        let status = try await raw([head + end], port: port)
        precondition(status == 200)
        print("PASS  MCP listener conflict, shutdown of pending request, restart on same port")
    }
}
