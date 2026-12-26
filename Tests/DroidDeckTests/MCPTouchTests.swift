import Foundation

/// The normal RPC path is stubbed. Double taps and held strokes use a real local
/// HTTP server to exercise forward ownership, cancellation and single delivery.
@main @MainActor
struct MCPTouchTests {
    typealias JSON = MCPService.Object
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:root) }
        func file(_ name:String) -> URL { root.appendingPathComponent(name) }
        func read(_ name:String) -> String { (try? String(contentsOf:file(name))) ?? "" }
        func wait(_ done:() -> Bool) async throws {
            for _ in 0..<150 {
                if done() { return }
                try await Task.sleep(for:.milliseconds(20))
            }
            throw Failure("Timed out waiting for touch fixture.")
        }

        let server = try startFixture(root)
        defer { server.terminate(); server.waitUntilExit() }
        try await wait { !read("port").isEmpty }
        let tools = Tools(adb:file("adb"),scrcpy:root,assets:root)
        let service = MCPService()
        defer { service.stop() }
        var calls: [String] = []
        let context = MCPService.ActionContext(client:Client(tools:tools,serial:"ABC"),check:{},call:{ method,params in
            let json = try JSONSerialization.data(withJSONObject:params,options:.sortedKeys)
            calls.append(method + String(decoding:json,as:UTF8.self))
            switch method {
            case "deviceInfo": return ["displayWidth":1080,"displayHeight":1920,"displayRotation":0]
            case "objInfo": return ["bounds":["left":10,"right":30,"top":120,"bottom":150]]
            case "dumpWindowHierarchy": return #"<hierarchy><node text="Drop" bounds="[310,410][330,440]"/></hierarchy>"#
            default: return true
            }
        })
        let all = MCPService.touchTools
        func valid(_ name:String, _ args:JSON) -> Bool { all.first { $0.name == name }!.valid(args) }
        func run(_ name:String, _ args:JSON = [:]) async throws {
            precondition(valid(name,args), "\(name) \(args)")
            _ = try await service.runTouch(name,args,context)
        }
        func fail(_ name:String, _ args:JSON = [:]) async {
            do { try await run(name,args); fatalError("Expected \(name) to fail") } catch {}
        }
        let start = ["x":0,"y":100], end = ["x":100,"y":0]
        precondition(!valid("click",["x":2.1,"y":50]))
        precondition(!valid("click",["x":true,"y":50,"unit":"percent"]))
        precondition(!valid("swipe_points",["points":[start,["x":100.01,"y":20]],"unit":"percent"]))
        precondition(!valid("multi_swipe",["paths":[[start,end],[end,["x":1.1,"y":0]]]]))
        precondition(!valid("double_click",["x":1,"y":2,"text":"Btn"]))
        precondition(!valid("double_click",["intervalMs":30,"text":"Btn"]))
        precondition(!valid("double_click",[:]))
        precondition(!valid("touch_up",["x":1]))
        precondition(!valid("touch_down",["x":10,"y":10,"holdMs":300,"timeoutMs":250]))
        await fail("click",["x":1080,"y":100])
        await fail("swipe",["x1":0,"y1":0,"x2":100,"y2":1920])
        precondition(calls == ["deviceInfo[]","deviceInfo[]"])
        try await run("click",["x":12.5,"y":50,"unit":"percent","durationMs":75])
        precondition(calls.last == "click[135,960,75]")
        try await run("swipe",["x1":0,"y1":0,"x2":100,"y2":100,"unit":"percent"])
        precondition(calls.last == "swipe[0,0,1079,1919,60]")
        try await run("drag",["x1":100,"y1":0,"x2":0,"y2":100,"unit":"percent","durationMs":500])
        precondition(calls.last == "drag[1079,0,0,1919,100]")
        try await run("drag_to",["source":["text":"Mover"],"target":["xpath":"//node[@text='Drop']"]])
        precondition(calls.last == "drag[20,135,320,425,60]")
        try await run("swipe_points",["points":[start,end],"unit":"percent"])
        precondition(calls.last == "swipePoints[[0,1919,1079,0],60]")
        try await run("multi_swipe",["paths":[[start,end],[end,start]],"unit":"percent"])
        precondition(calls.last?.contains(#"{"x":1079,"y":0}"#) == true)
        print("OK  pixel/percent validation and conversion, drag between native and XPath targets")

        func events() -> [String] { read("events").split(separator:"\n").map(String.init) }
        try await run("double_click",["text":"Button","intervalMs":50])
        precondition(events() == ["tap 20 135 30","tap 20 135 30"])
        let timestamps = read("taps").split(separator:"\n").map { Double($0)! }
        precondition(timestamps.count == 2 && timestamps[1] - timestamps[0] >= 0.04)
        try await run("touch_down",["x":0,"y":100,"unit":"percent","holdMs":50])
        precondition(service.isTouching)
        try await run("touch_move",["x":100,"y":0,"unit":"percent","durationMs":200,"holdMs":40])
        try await run("touch_up")
        precondition(!service.isTouching && events()[2] == "0 0 1919")
        precondition(events().count >= 6 && events().suffix(2) == ["2 1079 0","1 1079 0"])
        precondition(events()[3].hasPrefix("2 "))
        try await wait { read("adbLog").split(separator:"\n").count == 4 }
        precondition(read("adbLog").split(separator:"\n").filter({ $0 == "forward tcp:0" }).count == 2)
        print("OK  double tap and held drag each share one temporary forward")

        try await run("touch_down",start)
        try await run("touch_up",end)
        precondition(events().suffix(2) == ["0 0 100","1 100 0"])
        try await run("touch_down",["x":5,"y":6,"timeoutMs":250])
        try await wait { !service.isTouching }
        await fail("touch_move",end)
        precondition(events().suffix(2) == ["0 5 6","1 5 6"])
        try await run("touch_down",start)
        await fail("touch_move",["x":1080,"y":0])
        precondition(!service.isTouching && events().suffix(2) == ["0 0 100","1 0 100"])
        try Data().write(to:file("drop"))
        await fail("touch_down",end)
        precondition(!service.isTouching && events().suffix(3) == ["1 0 100","0 100 0","1 100 0"])
        print("OK  explicit UP, timeout, invalid move and lost DOWN reply each release once")

        try Data().write(to:file("drop"))
        await fail("double_click",start)
        precondition(!service.isTouching && events().suffix(2) == ["1 100 0","tap 0 100 30"])
        try await run("touch_down",start)
        try Data().write(to:file("rotate"))
        await fail("touch_move",end)
        precondition(!service.isTouching && events().suffix(2) == ["0 0 100","1 0 100"])
        print("OK  no duplicate tap on lost reply, stale coordinates rejected across rotation")

        let hold = Task { try await run("touch_down",["x":11,"y":12,"holdMs":5000]) }
        try await wait { events().last == "0 11 12" }
        service.deviceChanged()
        service.stop()
        do { try await hold.value; fatalError("Expected cancellation on switch") } catch {}
        precondition(!service.isTouching && events().suffix(2) == ["0 11 12","1 11 12"])
        try await wait { read("adbLog").split(separator:"\n").count == 18 }
        print("PASS  disconnect and repeated shutdown release pending touch on original device")
    }

    static func startFixture(_ root:URL) throws -> Process {
        let adb = root.appendingPathComponent("adb")
        try #"""
        #!/bin/bash
        set -eu
        cd "$(dirname "$0")"
        [[ "$1 $2 $3" == '-s ABC forward' ]]
        echo "$3 $4" >> adbLog
        if [[ "$4 $5" == 'tcp:0 tcp:9008' ]]; then cat port; else [[ "$4 $5" == "--remove tcp:$(cat port)" ]]; fi
        """#.write(to:adb,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:adb.path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
        process.currentDirectoryURL = root
        process.arguments = ["-I","-c",#"""
        from http.server import BaseHTTPRequestHandler,HTTPServer
        from pathlib import Path
        import json, time
        class Agent(BaseHTTPRequestHandler):
            def log_message(self, *args): pass
            def reply(self,body):
                self.send_response(200)
                self.send_header("Content-Length",str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            def do_GET(self):
                assert self.path == '/ping'
                self.reply(b'pong')
            def do_POST(self):
                req = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                name,args = req['method'], req['params']
                result = True
                if name == 'deviceInfo':
                    result = dict(displayWidth=1080,displayHeight=1920,displayRotation=2 if Path('rotate').exists() else 0)
                else:
                    assert name == 'click' or (name == 'injectInputEvent' and args[3] == 0)
                    with open('events','a') as f:
                        if name == 'click':
                            print('tap', *args, file=f)
                            with open('taps','a') as t: print(time.monotonic(),file=t)
                        else: print(*args[:3],file=f)
                    if Path('drop').exists():
                        Path('drop').unlink()
                        return
                self.reply(json.dumps(dict(jsonrpc='2.0',id=req['id'],result=result)).encode())
        server = HTTPServer(('127.0.0.1',0),Agent)
        Path('port').write_text(str(server.server_port))
        server.serve_forever()
        """#]
        try process.run()
        return process
    }
}
