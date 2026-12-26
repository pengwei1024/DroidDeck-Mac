import Foundation

/// Talks directly to the Android server shipped with uiautomator2.
/// Only a device tool call can launch it. Starting MCP never touches the phone.
@MainActor
final class Uiautomator {
    private let jar: URL?
    private var current: U2Request?
    private var owned: (client: Client, process: Process, path: String)?
    private var idle: Task<Void, Never>?
    private let touching: () -> Bool

    init(jar: URL? = nil, touching: @escaping () -> Bool = { false }) {
        self.jar = jar ?? Bundle.main.resourceURL?.appendingPathComponent("uiautomator2/u2.jar")
        self.touching = touching
    }

    func call(_ client: Client, method: String, params: [Any]) async throws -> Any {
        guard !client.serial.isEmpty else { throw Failure("请先连接设备。") }
        guard current == nil else { throw Failure("设备自动化操作进行中，请稍后重试。") }
        try Task.checkCancellation()
        idle?.cancel()
        if owned?.client.serial != client.serial { stopAgent() }
        let request = U2Request(client: client)
        current = request
        defer {
            request.close()
            if current === request {
                current = nil
                if owned != nil {
                    // Release Android's exclusive UI automation service between bursts of calls.
                    idle = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(15)) } catch { return }
                        // A held finger uses a separate, bounded U2 forward. Let
                        // it deliver UP before releasing our Android process.
                        while self?.touching() == true {
                            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                        }
                        guard !Task.isCancelled else { return }
                        self?.stopAgent()
                    }
                }
            }
        }
        do {
            try await request.open()
            if try await !request.alive() {
                try request.check()
                stopAgent()
                try await launch(request)
            }
            // On some devices /ping becomes available just before UiAutomation
            // can read the display. Only an explicit failure of this read is safe
            // to repeat. Lost replies and input actions always propagate.
            let deadline = DispatchTime.now() + .seconds(1)
            var timeout: TimeInterval = 20
            while true {
                do {
                    return try await request.rpc(method, params, timeout: timeout)
                } catch let error as U2RPCError where method == "deviceInfo" && params.isEmpty
                        && error.message == "java.lang.IllegalStateException" {
                    guard DispatchTime.now() + .milliseconds(200) < deadline else { throw error }
                    try await Task.sleep(for: .milliseconds(200))
                    try request.check()
                    let now = DispatchTime.now()
                    guard now < deadline else { throw error }
                    timeout = Double(deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1e9
                }
            }
        } catch let error as U2RPCError {
            // A selector miss leaves a perfectly usable server.
            if current === request, error.message.contains("UiAutomation not connected") || error.message.contains("DeadObjectException") {
                stopAgent()
            }
            throw error
        } catch {
            if current === request { stopAgent() }
            throw error
        }
    }

    func stop() {
        idle?.cancel()
        current?.close()
        current = nil
        stopAgent()
    }

    private func launch(_ request: U2Request) async throws {
        guard let jar, FileManager.default.isReadableFile(atPath: jar.path) else {
            throw Failure("缺少 UIAutomator2 组件，请重新安装 DroidDeck。")
        }
        let client = request.client
        let path = "/data/local/tmp/droiddeck-\(UUID().uuidString).jar"
        let process = Process()
        do {
            _ = try await client.tools.run(["-s", client.serial, "push", jar.path, path], timeout: 30)
            try request.check()
            // A dedicated PTY ties the remote process to this adb connection. Never
            // use killall or /stop, which might terminate another client's server.
            process.executableURL = client.tools.adb
            process.arguments = ["-s", client.serial, "shell", "-tt",
                "chmod 0444 \(path) && CLASSPATH=\(path) exec app_process / com.wetest.uia2.Main"]
            process.standardInput = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            owned = (client, process, path)
        } catch {
            client.removeU2Jar(path)
            throw error
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline && process.isRunning {
            try await Task.sleep(for: .milliseconds(200))
            if try await request.alive() { return }
        }
        throw Failure("UIAutomator2 启动失败，请检查设备授权及是否有其他自动化工具正在使用设备。")
    }

    private func stopAgent() {
        guard let agent = owned else { return }
        owned = nil
        if agent.process.isRunning { agent.process.terminate() }
        agent.client.removeU2Jar(agent.path)
    }
}

struct U2RPCError: LocalizedError {
    let message: String
    var errorDescription: String? { "UIAutomator2 · \(message.prefix(360))" }
}

/// Keep a forward only for the lifetime of one request or a bounded touch sequence.
@MainActor
final class U2Request {
    let client: Client
    private let session: URLSession
    private var port: UInt16?
    private var closed = false

    init(client: Client) {
        self.client = client
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        session = URLSession(configuration: config, delegate: NoU2Redirects(), delegateQueue: nil)
    }

    func open() async throws {
        // Even if the caller is cancelled we need the allocated port number so
        // that the deferred close can remove this exact forward.
        let raw = try await Task { [client] in
            try await client.tools.run(["-s", client.serial, "forward", "tcp:0", "tcp:9008"], timeout: 8)
        }.value
        guard let number = UInt16(String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              number != 0 else { throw Failure("无法创建 UIAutomator2 的 ADB 端口转发。") }
        port = number
        try check()
    }

    func check() throws {
        guard !closed else { throw CancellationError() }
        try Task.checkCancellation()
    }

    func alive() async throws -> Bool {
        do {
            let data = try await fetch("/ping")
            guard data == Data("pong".utf8) else { throw Failure("设备端口 9008 已被其他服务占用。") }
            return true
        } catch is URLError {
            try check()
            return false
        }
    }

    func rpc(_ method: String, _ params: [Any], timeout: TimeInterval = 20) async throws -> Any {
        // A lost reply does not mean an action failed. Send each POST only once.
        let body = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": 1, "method": method, "params": params
        ])
        let data = try await fetch("/jsonrpc/0", body: body, timeout: timeout)
        guard let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              reply["id"] as? Int == 1 else { throw Failure("UIAutomator2 返回了无效响应。") }
        if let error = reply["error"] as? [String: Any] {
            throw U2RPCError(message: error["message"] as? String ?? "执行失败")
        }
        guard let result = reply["result"] else { throw Failure("UIAutomator2 未返回结果。") }
        return result
    }

    private func fetch(_ path: String, body: Data? = nil, timeout: TimeInterval = 1.5) async throws -> Data {
        try check()
        guard let port, let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { throw CancellationError() }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if let body {
            req.httpMethod = "POST"
            // The bundled server decodes JSON as ASCII unless the charset is explicit.
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        let (data, response) = try await session.data(for: req)
        try check()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure("UIAutomator2 HTTP 请求失败。") }
        return data
    }

    func close() {
        closed = true
        session.invalidateAndCancel()
        if let port {
            client.cleanupU2(["forward", "--remove", "tcp:\(port)"])
            self.port = nil
        }
    }
}

private final class NoU2Redirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private extension Client {
    func removeU2Jar(_ path: String) {
        cleanupU2(["shell", "-T", "rm -f \(Client.quoted(path))"])
    }

    // Start cleanup before returning from applicationShouldTerminate. A new Swift
    // Task might never get scheduled once the application is already quitting.
    func cleanupU2(_ args: [String]) {
        let cleanup = Process()
        cleanup.executableURL = tools.adb
        cleanup.arguments = ["-s", serial] + args
        cleanup.standardInput = FileHandle.nullDevice
        cleanup.standardOutput = FileHandle.nullDevice
        cleanup.standardError = FileHandle.nullDevice
        try? cleanup.run()
    }
}
