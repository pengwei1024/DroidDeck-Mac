import Foundation

@main @MainActor
struct MCPServiceTests {
    typealias JSON = [String: Any]

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixture = root.appendingPathComponent("mcp-u2-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let server = try await startDeviceAgent(in: fixture)
        defer { server.terminate(); server.waitUntilExit() }
        let store = Store(tools: Tools(adb: fixture.appendingPathComponent("adb"), scrcpy: root, assets: root))
        store.mcp.start(store: store, port: 0)
        defer { store.shutdown() }
        for _ in 0..<200 where store.mcp.starting { try await Task.sleep(for: .milliseconds(10)) }
        guard let endpoint = store.mcp.endpoint, let url = URL(string: endpoint) else {
            throw Failure(store.mcp.failure ?? "MCP startup timed out")
        }
        let version = "2025-06-18"
        func post(_ data: Data, status: Int = 200) async throws -> JSON {
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.httpMethod = "POST"
            request.httpBody = data
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
            let (bytes, response) = try await URLSession.shared.data(for: request)
            precondition((response as? HTTPURLResponse)?.statusCode == status)
            if status == 202 { precondition(bytes.isEmpty); return [:] }
            let json = try JSONSerialization.jsonObject(with: bytes) as! JSON
            precondition(json["jsonrpc"] as? String == "2.0")
            return json
        }
        func rpc(_ method: String, _ params: JSON = [:], error: Int? = nil) async throws -> JSON {
            let id = UUID().uuidString
            let message: JSON = ["jsonrpc":"2.0", "id":id, "method":method, "params":params]
            let response = try await post(JSONSerialization.data(withJSONObject: message))
            precondition(response["id"] as? String == id)
            precondition((response["error"] as? JSON)?["code"] as? Int == error, "\(response)")
            return response["result"] as? JSON ?? [:]
        }
        func call(_ name: String, _ args: JSON = [:], fails: Bool = false) async throws -> JSON {
            let result = try await rpc("tools/call", ["name":name, "arguments":args])
            precondition((result["isError"] as? Bool ?? false) == fails, "\(name) failed: \(result)")
            return (result["content"] as! [JSON])[0]
        }

        let hello = try await rpc("initialize", ["protocolVersion":version, "capabilities":JSON(),
                                                  "clientInfo":["name":"DroidDeckTests","version":"1"]])
        precondition(hello["protocolVersion"] as? String == version && (hello["capabilities"] as? JSON)?["tools"] != nil)
        _ = try await post(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8), status: 202)
        let list = try await rpc("tools/list")["tools"] as! [JSON]
        let names = Set(list.compactMap { $0["name"] as? String })
        precondition(names.isSuperset(of: ["list_devices","current_app","device_info","screenshot","dump_hierarchy",
                                           "find_element","click_element","click","swipe","press","set_text"]))
        precondition(names.count == list.count && list.allSatisfy { ($0["inputSchema"] as? JSON)?["type"] as? String == "object" })
        _ = try await call("device_info", fails: true)
        print("OK  MCP initialize, initialized, tool schemas, no device")

        await store.scan()
        precondition(store.selected == "ABC")
        let deviceText = try await call("list_devices")["text"] as! String
        let devices = try JSONSerialization.jsonObject(with: Data(deviceText.utf8)) as! [JSON]
        precondition(devices.count == 2 && devices[0]["serial"] as? String == "ABC" && devices[0]["selected"] as? Bool == true)
        let appText = try await call("current_app", ["serial":"ABC"])["text"] as! String
        let app = try JSONSerialization.jsonObject(with: Data(appText.utf8)) as! JSON
        precondition(app["activity"] as? String == "org.example.MainActivity")
        let image = try await call("screenshot")
        let png = try Data(contentsOf: root.appendingPathComponent("screen.png"))
        precondition(image["type"] as? String == "image" && image["mimeType"] as? String == "image/png")
        precondition(image["data"] as? String == png.base64EncodedString())
        _ = try await call("screenshot", ["serial":"XYZ"], fails: true)
        print("OK  MCP serial pinning, device list, foreground activity, PNG bytes")
        try await checkAutomation(in: fixture, call: call)

        let malformed = try await post(Data("{".utf8))
        precondition((malformed["error"] as? JSON)?["code"] as? Int == -32700 && malformed["id"] is NSNull)
        _ = try await rpc("unknown", error: -32601)
        _ = try await rpc("tools/call", ["name":"unknown"], error: -32602)
        let invalid: [JSON] = [["x":0], ["x":true,"y":2], ["x":1.2,"y":3], ["x":-1,"y":2],
                               ["x":65536,"y":0], ["x":0,"y":3,"other":1]]
        for args in invalid {
            _ = try await rpc("tools/call", ["name":"click", "arguments":args], error: -32602)
        }
        store.devices = []
        store.change("")
        _ = try await call("current_app", fails: true)
        _ = try await rpc("ping")
        store.shutdown()
        precondition(store.mcp.endpoint == nil && store.mcp.activeTool == nil)
        print("PASS  MCP validation, device disconnect, ping, shutdown")
    }

    // Only the TCP forward is new. Route the remaining ADB commands through
    // the same offline fixture used by the rest of the suite.
    private static func startDeviceAgent(in directory: URL) async throws -> Process {
        let adb = directory.appendingPathComponent("adb")
        try #"""
        #!/bin/bash
        set -eu
        cd "$(dirname "$0")"
        if [[ "${3:-}" != forward ]]; then exec ../adb "$@"; fi
        [[ "$1" == -s && "$2" == ABC ]]
        case "$4 $5" in
          'tcp:0 tcp:9008') cat port ;;
          "--remove tcp:$(cat port)") exit 0 ;;
          *) exit 1 ;;
        esac
        """#.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.currentDirectoryURL = directory
        process.arguments = ["-I", "-c", #"""
        import json, os
        from http.server import BaseHTTPRequestHandler, HTTPServer
        from pathlib import Path
        class Agent(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def reply(self, data):
                self.send_response(200)
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def do_GET(self):
                assert self.path == '/ping'
                self.reply(b'pong')
            def do_POST(self):
                assert self.path == '/jsonrpc/0'
                req = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                assert req['jsonrpc'] == '2.0'
                name, args = req['method'], req['params']
                with open('calls', 'a') as f: print(json.dumps([name, args]), file=f)
                results = {
                    'deviceInfo': {'displayWidth':1080},
                    'dumpWindowHierarchy': '<hierarchy>相册</hierarchy>',
                    'objInfo': {'text':'确定', 'bounds':dict(left=0,top=0,right=400,bottom=400),
                                'visibleBounds':dict(left=28,top=22,right=50,bottom=90)},
                    'pressKey': args != ['menu']
                }
                self.reply(json.dumps(dict(jsonrpc='2.0', id=req['id'], result=results.get(name, True))).encode())
        server = HTTPServer(('127.0.0.1', 0), Agent)
        server.timeout = 1
        Path('port').write_text(str(server.server_port))
        while os.getppid() != 1: server.handle_request()
        """#]
        try process.run()
        for _ in 0..<200 where process.isRunning {
            if let port = try? String(contentsOf: directory.appendingPathComponent("port")), UInt16(port) != nil {
                return process
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        if process.isRunning { process.terminate() }
        throw Failure("Mock UIAutomator2 server did not start")
    }

    private static func checkAutomation(in directory: URL,
                                        call: (String, JSON, Bool) async throws -> JSON) async throws {
        let info = try await call("device_info", ["serial":"ABC"], false)
        let xml = try await call("dump_hierarchy", ["compressed":true], false)
        precondition(info["text"] as? String == #"{"displayWidth":1080}"#)
        precondition(xml["text"] as? String == "<hierarchy>相册</hierarchy>")
        let selector: JSON = ["text":"确定", "resourceId":"app:id/ok", "instance":2]
        let match = try await call("find_element", selector, false)
        precondition((match["text"] as? String)?.contains("确定") == true)
        _ = try await call("click_element", ["description":"保存"], false)
        _ = try await call("click", ["x":91,"y":12,"durationMs":500], false)
        _ = try await call("swipe", ["x1":10,"y1":900,"x2":20,"y2":40,"durationMs":400], false)
        _ = try await call("press", ["key":"home"], false)
        _ = try await call("press", ["key":"menu"], true)
        let value = "文件名 «照片»\n含空格和 ' 引号"
        _ = try await call("set_text", ["value":value], false)
        _ = try await call("set_text", ["textContains":"标题","className":"EditText","value":""], false)
        _ = try await call("find_element", [:], true)
        _ = try await call("click", ["serial":"XYZ","x":1,"y":2], true)

        func target(_ mask: Int, _ values: JSON) -> JSON {
            var result = values
            result["mask"] = mask
            result["childOrSibling"] = [String]()
            result["childOrSiblingSelector"] = [JSON]()
            return result
        }
        let expected: [[Any]] = [
            ["deviceInfo", [Any]()],
            ["dumpWindowHierarchy", [true,50] as [Any]],
            ["objInfo", [target(0x01200001, selector)]],
            ["objInfo", [target(0x40, ["description":"保存"])]],
            ["click", [39,56]], // center of visibleBounds, not the unclipped bounds
            ["click", [91,12,500]],
            ["swipe", [10,900,20,40,80]],
            ["pressKey", ["home"]],
            ["pressKey", ["menu"]],
            ["setText", [target(0x020000, ["focused":true]), value] as [Any]],
            ["clearTextField", [target(0x12, ["textContains":"标题","className":"EditText"])]]
        ]
        let calls = try Data(contentsOf: directory.appendingPathComponent("calls")).split(separator: 10)
        let actual = try calls.map { try JSONSerialization.jsonObject(with: $0) }
        let recorded = try JSONSerialization.data(withJSONObject: actual, options: .sortedKeys)
        let wanted = try JSONSerialization.data(withJSONObject: expected, options: .sortedKeys)
        precondition(recorded == wanted, "Unexpected UIAutomator2 calls: \(actual)")
        print("OK  MCP tools to UIAutomator2 RPCs, selectors, gestures, keys, text and hierarchy")
    }
}
