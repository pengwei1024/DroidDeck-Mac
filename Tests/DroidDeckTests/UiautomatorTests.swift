import Foundation

/// No Android device is touched. A loopback server imitates u2.jar, and a
/// standalone adb fixture records the lifecycle of each forward and agent.
@main
struct UiautomatorTests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        func file(_ name: String) -> URL { root.appendingPathComponent(name) }
        func log(_ name: String = "events") -> String { (try? String(contentsOf: file(name))) ?? "" }
        func wait(_ check: () -> Bool) async throws {
            for _ in 0..<100 {
                if check() { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            throw Failure("Fixture timeout: \(log())")
        }

        let adb = file("adb")
        try #"""
        #!/bin/bash
        set -eu
        cd "$(dirname "$0")"
        [[ "$1" == -s && ( "$2" == ABC || "$2" == XYZ ) ]]
        echo "$*" >> events
        case "$3 $4" in
          'forward tcp:0')
            [[ "$5" == tcp:9008 ]]
            if [[ -f slow ]]; then sleep 0.3; fi
            cat port ;;
          'forward --remove') [[ "$5" == "tcp:$(cat port)" ]] ;;
          'push '*) [[ -f "$4" && "$5" == /data/local/tmp/droiddeck-*.jar ]] ;;
          'shell -tt')
            [[ "$5" == *"exec app_process / com.wetest.uia2.Main" ]]
            trap 'rm -f owned; exit 0' TERM
            touch owned
            while :; do sleep 0.05; done ;;
          'shell -T') [[ "$5" == "rm -f '/data/local/tmp/droiddeck-"*".jar'" ]] ;;
          *) exit 1 ;;
        esac
        """#.write(to: adb, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.currentDirectoryURL = root
        server.arguments = ["-I", "-c", #"""
        from http.server import BaseHTTPRequestHandler,HTTPServer
        from pathlib import Path
        import json
        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def reply(self, data):
                self.send_response(200)
                self.send_header('Content-Length', str(len(data)))
                self.end_headers()
                self.wfile.write(data)
            def do_GET(self):
                assert self.path == '/ping'
                if Path('owned').exists() or Path('external').exists(): self.reply(b'pong')
            def do_POST(self):
                assert self.path == '/jsonrpc/0'
                request = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                name = request['method']
                with open('calls', 'a') as f: f.write(name + '\n')
                assert request['jsonrpc'] == '2.0'
                if name == 'click': return  # Simulate a lost response AFTER applying the tap.
                answer = dict(id=request['id'], jsonrpc='2.0')
                if name == 'objInfo': answer['error'] = {'code':-32000,'message':'not found'}
                else: answer['result'] = request['params']
                self.reply(json.dumps(answer).encode())
        http = HTTPServer(('127.0.0.1',0), Handler)
        Path('port').write_text(str(http.server_port))
        http.serve_forever()
        """#]
        try server.run()
        defer { server.terminate(); server.waitUntilExit() }
        try await wait { !log("port").isEmpty }

        let tools = Tools(adb: adb, scrcpy: root, assets: root)
        let a = Client(tools: tools, serial: "ABC"), b = Client(tools: tools, serial: "XYZ")
        let u2 = Uiautomator(jar: file("port"))
        defer { u2.stop() }
        let params = ["单引号 ' 与换行\n\""]
        let echo = try await u2.call(a, method: "setText", params: params)
        precondition(echo as? [String] == params)
        _ = try await u2.call(a, method: "deviceInfo", params: [])
        precondition(log().components(separatedBy: " push ").count == 2)
        print("OK  UIAutomator2 startup, JSON-RPC parameter round trip and reuse")

        try Data().write(to: file("external"))
        _ = try await u2.call(b, method: "deviceInfo", params: [])
        try await wait { !fm.fileExists(atPath: file("owned").path) && log().contains("rm -f") }
        precondition(!log().contains("XYZ push"))
        do { _ = try await u2.call(b, method: "objInfo", params: []); fatalError("RPC error ignored") }
        catch { precondition(error.localizedDescription.contains("not found")) }
        do { _ = try await u2.call(b, method: "click", params: [1,2]); fatalError("missing response") }
        catch { precondition(log("calls").components(separatedBy: "click").count == 2) }
        print("OK  device switch, ownership, RPC errors and no duplicate taps")

        try Data().write(to: file("slow"))
        let pending = Task { try await u2.call(a, method: "deviceInfo", params: []) }
        try await wait { log().components(separatedBy: "forward tcp:0").count == 7 }
        do { _ = try await u2.call(b, method: "click", params: [1,2]); fatalError("concurrent operation") }
        catch { precondition(error.localizedDescription.contains("进行中")) }
        pending.cancel()
        u2.stop()
        do { _ = try await pending.value; fatalError("operation continued after stop") }
        catch is CancellationError {}
        try await wait { log().components(separatedBy: "forward --remove tcp:" + log("port")).count == 7 }
        precondition(log("calls").split(separator:"\n").count == 5)
        print("PASS  UIAutomator2 cancellation and per-request forward cleanup")
    }
}
