import Foundation

@main @MainActor
struct MCPServiceTests {
    typealias JSON = [String: Any]

    @MainActor
    private final class FakeMultiTouch: MultiTouchDriving {
        var waitForStop = false
        private var pending: CheckedContinuation<Void, Error>?
        var isRunning: Bool { pending != nil }
        var swipes: [[[TouchPoint]]] = []
        var durations: [Int] = []
        var holds: [Int] = []
        var presses: [[TouchPoint]] = []
        var pressDurations: [Int] = []
        var onPress: (() throws -> Void)?
        var holdBackend = "uinput"

        func swipe(_ client: Client, paths: [[TouchPoint]], durationMs: Int, width: Int, height: Int, holdMs: Int) async throws {
            precondition(client.serial == "ABC" && width == 1080 && height == 1920)
            swipes.append(paths)
            durations.append(durationMs)
            holds.append(holdMs)
            if waitForStop {
                try await withCheckedThrowingContinuation { pending = $0 }
            }
        }

        func longPress(_ client: Client, points: [TouchPoint], durationMs: Int, width: Int, height: Int,
                       rotation: Int) async throws -> String {
            precondition(client.serial == "ABC" && width == 1080 && height == 1920 && rotation == 0)
            presses.append(points)
            pressDurations.append(durationMs)
            try onPress?()
            return holdBackend
        }

        func stop() {
            pending?.resume(throwing: CancellationError())
            pending = nil
        }
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fixture = root.appendingPathComponent("mcp-u2-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let server = try await startDeviceAgent(in: fixture)
        defer { server.terminate(); server.waitUntilExit() }
        let suite = "DroidDeckTests-" + UUID().uuidString
        let preferences = UserDefaults(suiteName:suite)!
        defer { preferences.removePersistentDomain(forName:suite) }
        let multiTouch = FakeMultiTouch()
        let store = Store(tools: Tools(adb: fixture.appendingPathComponent("adb"), scrcpy: root, assets: root),
                          mcp: MCPService(multiTouch: multiTouch, defaults:preferences))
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
        try checkCatalog(names)
        let shell = list.first { $0["name"] as? String == "adb_shell" }!
        let hints = shell["annotations"] as! [String:Bool]
        precondition(hints["readOnlyHint"] == false && hints["destructiveHint"] == true)
        precondition(store.mcp.shellEnabled)
        _ = try await call("adb_shell",["command":"test"],fails:true)
        precondition(names.isSuperset(of: ["list_devices","current_app","device_info","screenshot","dump_hierarchy",
                                           "find_element","click_element","click","swipe","press","set_text",
                                           "swipe_points","multi_swipe","multi_long_press","select_screenshot_region",
                                           "pinch_in","pinch_out"]))
        precondition(names.isSuperset(of: [
            "find_elements","count_elements","long_click_element","element_exists","wait_for_element","wait_until_gone",
            "click_if_exists","scroll_to","scroll","fling","app_start","app_stop","app_wait","get_clipboard",
            "set_clipboard","paste_clipboard","get_toast","append_text","insert_text","editor_action","open_notification",
            "open_quick_settings","screen_on","screen_off","set_orientation","freeze_rotation","press_keycode","key_combination",
            "double_click","drag","drag_to","touch_down","touch_move","touch_up","watch_popup","watch_ui",
            "list_watchers","stop_watcher","wait_for_change"
        ]))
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
        try await checkShell(store, preferences:preferences, in:fixture, rpc:rpc, call:call)
        try await checkGestureArguments(rpc)
        try await checkAutomation(in: fixture, multiTouch: multiTouch, call: call)
        try await checkActions(store, rpc: rpc, call: call)
        try await checkLongPress(multiTouch, in:fixture, call:call)
        try await checkSelection(fixture, multiTouch, call:call)

        let malformed = try await post(Data("{".utf8))
        precondition((malformed["error"] as? JSON)?["code"] as? Int == -32700 && malformed["id"] is NSNull)
        _ = try await rpc("unknown", error: -32601)
        _ = try await rpc("tools/call", ["name":"unknown"], error: -32602)
        let invalid: [JSON] = [["x":0], ["x":true,"y":2], ["x":1.2,"y":3], ["x":-1,"y":2],
                               ["x":65536,"y":0], ["x":0,"y":3,"other":1]]
        for args in invalid {
            _ = try await rpc("tools/call", ["name":"click", "arguments":args], error: -32602)
        }
        // Keep a gesture in flight so disconnect must release its pending request.
        multiTouch.waitForStop = true
        let paths = [100, 200, 300].map { [["x":$0,"y":900],["x":$0,"y":100]] }
        let gesture = Task { _ = try await call("multi_swipe", ["paths":paths], fails: true) }
        for _ in 0..<200 where !multiTouch.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        precondition(store.mcp.isTouching && store.mcp.activeTool == "multi_swipe")
        _ = try await call("press", ["key":"home"], fails: true)
        store.devices = []
        store.change("")
        try await gesture.value
        precondition(!store.mcp.isTouching && store.mcp.activeTool == nil)
        _ = try await call("current_app", fails: true)
        _ = try await rpc("ping")
        store.shutdown()
        precondition(store.mcp.endpoint == nil && store.mcp.activeTool == nil)
        print("PASS  MCP validation, gesture cancellation on disconnect, ping, shutdown")
    }

    private static func checkShell(_ store: Store, preferences:UserDefaults, in fixture: URL,
                                   rpc: (String, JSON, Int?) async throws -> JSON,
                                   call: (String, JSON, Bool) async throws -> JSON) async throws {
        let service = store.mcp
        func run(_ args: JSON, fails: Bool = false) async throws -> JSON {
            let data = try await call("adb_shell",args,fails)["text"] as! String
            return try JSONSerialization.jsonObject(with:Data(data.utf8)) as! JSON
        }
        let invalid: [JSON] = [
            [:], ["command":""], ["command":" \n"], ["command":"test\0extra"], ["command":["test"]],
            ["command":String(repeating:"a",count:16385)], ["command":"test","timeoutMs":true],
            ["command":"test","timeoutMs":60001], ["command":"test","timeoutMs":0],
            ["command":"test","maxOutputBytes":0], ["command":"test","maxOutputBytes":262145],
            ["command":"test","grant":true]
        ]
        for args in invalid {
            _ = try await rpc("tools/call",["name":"adb_shell","arguments":args],-32602)
        }
        let command: JSON = ["serial":"ABC","command":"getprop ro.build.version.release"]
        _ = try await call("adb_shell",["command":"test","serial":"XYZ"],true)
        let output = try await run(command)
        precondition(output["stdout"] as? String == "15\n" && output["stderr"] as? String == "")
        precondition(output["exitCode"] as? Int == 0 && output["timedOut"] as? Bool == false)
        let error = try await run(["command":"bad","maxOutputBytes":4],fails:true)
        precondition(error["stdout"] as? String == "out" && error["stderr"] as? String == "erro")
        precondition(error["exitCode"] as? Int == 17 && error["truncated"] as? Bool == true)
        precondition(error["stdoutTruncated"] as? Bool == false && error["stderrTruncated"] as? Bool == true)
        let timeout = try await run(["command":"slow","timeoutMs":350],fails:true)
        precondition(timeout["exitCode"] is NSNull && timeout["timedOut"] as? Bool == true)
        precondition(timeout["stdout"] as? String == "started")
        print("OK  adb_shell permission, schemas, serial pinning, exit status, truncation and timeout via MCP")

        let marker = fixture.appendingPathComponent("running")
        for revoke in [true,false] {
            async let pending = call("adb_shell",["command":"block"],true)
            for _ in 0..<150 {
                if FileManager.default.fileExists(atPath:marker.path) { break }
                try await Task.sleep(for:.milliseconds(10))
            }
            precondition(service.isRunningADB && service.activeTool == "adb_shell")
            try FileManager.default.removeItem(at:marker)
            _ = try await call("current_app",[:],true)
            if revoke {
                service.shellEnabled = false
                service.shellEnabled = true // Never resume an old call.
            } else {
                service.deviceChanged()
            }
            let result = try await pending
            precondition((result["text"] as? String)?.contains("取消") == true)
            precondition(!service.isRunningADB && service.activeTool == nil)
            precondition(service.shellEnabled)
        }
        _ = try await run(command)
        service.shellEnabled = false
        service.deviceChanged()
        let denied = try await call("adb_shell",command,true)
        precondition((denied["text"] as! String).contains("偏好设置"))
        precondition(!MCPService(defaults:preferences).shellEnabled)
        service.shellEnabled = true
        precondition(MCPService(defaults:preferences).shellEnabled)
        _ = try await run(command)
        print("OK  adb_shell enabled by default, persistent opt-out, exclusive access and cancellation on reconnect")
    }

    private static func checkCatalog(_ names: Set<String>) throws {
        let all = MCPCatalog.entries
        precondition(Set(all.map(\.id)) == names && all.count == names.count)
        precondition(Set(MCPService.toolGuides.keys) == names)
        for entry in all {
            let params = try JSONSerialization.jsonObject(with:Data(entry.example.utf8)) as! JSON
            let args = params["arguments"] as! JSON
            precondition(params["name"] as? String == entry.id && entry.tool.valid(args), entry.id)
            precondition(!entry.guide.summary.isEmpty && !entry.guide.title.isEmpty && args["serial"] == nil)
            precondition(Set(entry.parameters) == Set(entry.tool.fields.keys))
            precondition(entry.parameters.starts(with:entry.tool.required))
            precondition(!MCPCatalog.json(entry.tool.inputSchema).isEmpty)
        }
        let touch = MCPCatalog.results(query:"  三指  截屏 ",category:.touch,readOnly:false)
        precondition(touch.contains { $0.id == "select_screenshot_region" })
        let taps = MCPCatalog.results(query:"CLICK",category:.elements,readOnly:false)
        precondition(taps.contains { $0.id == "click_element" } && !taps.contains { $0.id == "click" })
        let reads = MCPCatalog.results(query:"",category:nil,readOnly:true)
        precondition(reads.map(\.id) == all.filter { $0.tool.readOnly }.map(\.id))
        precondition(MCPCatalog.results(query:"holdMs",category:.touch,readOnly:false).contains { $0.id == "multi_swipe" })
        precondition(MCPCatalog.results(query:"missing_tool_for_tests",category:nil,readOnly:false).isEmpty)
        print("OK  MCP catalog covers tools/list, examples validate, search, category and read-only filters")
    }

    private static func checkActions(_ store: Store,
                                     rpc: (String, JSON, Int?) async throws -> JSON,
                                     call: (String, JSON, Bool) async throws -> JSON) async throws {
        func text(_ name: String, _ args: JSON = [:]) async throws -> String {
            try await call(name, args, false)["text"] as! String
        }
        func decode(_ data: String) throws -> Any {
            try JSONSerialization.jsonObject(with: Data(data.utf8))
        }
        for (name, args) in [
            ("click", ["unit":"percent", "x":100.1, "y":25]),
            ("key_combination", ["keyCodes":[true, 32]]),
            ("find_elements", ["checked":1]),
            ("watch_popup", ["when":["child":["unknown":"Ignore"]]]),
            ("watch_popup", ["when":["text":"Later"], "maxTriggers":11]),
            ("touch_down", ["x":1,"y":2,"timeoutMs":10001]),
            ("app_wait", ["package":"org.example","timeoutMs":-1])
        ] as [(String, JSON)] {
            _ = try await rpc("tools/call", ["name":name, "arguments":args], -32602)
        }
        _ = try await call("watch_popup", ["when":["text":"Later"], "serial":"XYZ"], true)
        _ = try await call("watch_popup", ["when":JSON()], true)
        _ = try await call("app_stop", ["package":"org.example; exit"], true)
        precondition(store.mcp.watcherCount == 0)
        let app = try await text("app_wait", ["package":"org.example","activity":".MainActivity","timeoutMs":0])
        let gone = try await text("wait_until_gone", ["text":"确定","timeoutMs":0])
        let count = try await text("count_elements", ["xpath":"//node"])
        precondition(app == "true" && gone == "false" && count == "0")
        _ = try await text("double_click", ["x":50.5,"y":100,"unit":"percent"])
        _ = try await text("touch_down", ["x":10,"y":20])
        precondition(store.mcp.isTouching)
        _ = try await call("press", ["key":"home"], true)
        _ = try await text("touch_move", ["x":50,"y":70,"unit":"percent"])
        _ = try await text("touch_up")
        precondition(!store.mcp.isTouching)
        print("OK  MCP action schemas, app waits, XPath, multi-request touch and exclusive access")

        let rule = try await decode(text("watch_popup", ["when":["text":"弹窗"],"target":["text":"关闭"]])) as! JSON
        for _ in 0..<120 where store.mcp.watcherCount > 0 { try await Task.sleep(for:.milliseconds(25)) }
        let reports = try await decode(text("list_watchers")) as! [JSON]
        precondition(reports.count == 1 && reports[0]["id"] as? String == rule["id"] as? String)
        precondition(reports[0]["count"] as? Int == 1 && reports[0]["state"] as? String == "completed")
        let watch = try await decode(text("watch_ui")) as! JSON
        let ok = try await text("stop_watcher", ["id":watch["id"]!])
        precondition(ok == "true" && store.mcp.watcherCount == 0)
        _ = try await text("watch_ui")
        precondition(store.mcp.watcherCount == 1)
        store.mcp.deviceChanged()
        let after = try await text("list_watchers")
        precondition(after == "[]" && store.mcp.watcherCount == 0)
        print("OK  MCP background popup handling, watcher revocation and device change")
    }

    private static func checkLongPress(_ touch: FakeMultiTouch, in directory: URL, call: (String, JSON, Bool) async throws -> JSON) async throws {
        let starts = [270,540,809].map { ["x":$0,"y":768] }
        let expected = [270,540,809].map { TouchPoint(x:$0,y:768) }
        let percentages = [25,50,75].map { ["x":$0,"y":40] }
        let native = try await call("multi_long_press", ["points":percentages,"unit":"percent","serial":"ABC"], false)
        precondition((native["text"] as! String).contains("warning") == false)
        touch.holdBackend = "scrcpy"
        let held = try await call("multi_long_press", ["points":starts,"durationMs":1600], false)
        precondition((held["text"] as! String).contains("三指下滑截屏"))
        touch.holdBackend = "uinput"
        // Existing clients may encode a hold as three explicitly timed, stationary paths.
        _ = try await call("multi_swipe", ["paths":starts.map { [$0,$0] },"durationMs":1200], false)
        _ = try await call("multi_long_press", ["points":starts,"serial":"XYZ"], true)
        _ = try await call("multi_long_press", ["points":[starts[0],starts[0]]], true)
        _ = try await call("multi_long_press", ["points":[starts[0],["x":1080,"y":768]]], true)
        precondition(touch.presses == [expected,expected,expected] && touch.pressDurations == [1000,1600,1200])

        // A pre-swipe hold must bypass AndroidX's immediate two-pointer gesture.
        let lines = starts.prefix(2).map { [$0,["x":$0["x"]!,"y":1300]] }
        let count = touch.swipes.count
        let two = try await call("multi_swipe", ["paths":lines,"durationMs":450,"holdMs":850], false)
        precondition(two["text"] as? String == "Sent 2-finger swipe")
        let moved = expected.prefix(2).map { [$0,TouchPoint(x:$0.x,y:1300)] }
        precondition(touch.swipes.count == count + 1 && touch.swipes.last == moved)
        precondition(touch.durations.last == 450 && touch.holds.last == 850 && touch.holds.dropLast().allSatisfy { $0 == 0 })
        print("OK  MCP three-finger holds, timed stationary paths, coordinates and delay before moving")

        let paths = starts.map { [$0,["x":$0["x"]!,"y":400]] }
        touch.holdBackend = "scrcpy"
        let pressCount = touch.presses.count, swipeCount = touch.swipes.count
        for policy in ["screen_shot","none"] {
            try policy.write(to:directory.appendingPathComponent("policy"),atomically:true,encoding:.utf8)
            let swipe = try await call("multi_swipe",["paths":paths],false)
            let press = try await call("multi_long_press",["points":starts],false)
            for result in [swipe,press] {
                precondition((result["text"] as! String).contains("三指下滑截屏") == (policy == "screen_shot"))
            }
        }
        touch.holdBackend = "uinput"
        precondition(touch.presses.count == pressCount + 2 && touch.swipes.count == swipeCount + 2)
        print("OK  MIUI 10 default policy detection, disabled shortcut and no gesture replay")
    }

    private static func checkGestureArguments(_ rpc: (String, JSON, Int?) async throws -> JSON) async throws {
        let a: JSON = ["x":0, "y":0], b: JSON = ["x":10, "y":20]
        let path = [a, b]
        let invalidPoints: [JSON] = [["x":true,"y":1], ["x":1,"y":0.5], ["x":-1,"y":1], ["x":0,"y":65536],
                                     ["x":1], ["x":0,"y":1,"z":2]]
        for point in invalidPoints {
            _ = try await rpc("tools/call", ["name":"multi_swipe","arguments":["paths":[path,[b,point]]]], -32602)
            _ = try await rpc("tools/call", ["name":"multi_long_press","arguments":["points":[a,point]]], -32602)
        }
        let box: JSON = ["x1":120,"y1":500,"x2":360,"y2":820]
        let malformed: [(String, JSON)] = [
            ("multi_long_press", ["points":[a]]),
            ("multi_long_press", ["points":Array(repeating:a, count:11)]),
            ("multi_long_press", ["points":path,"durationMs":99]),
            ("multi_long_press", ["points":path,"durationMs":5001]),
            ("multi_long_press", ["points":path,"unit":"dp"]),
            ("multi_long_press", ["points":[a,["x":101,"y":50]],"unit":"percent"]),
            ("select_screenshot_region", ["x1":0,"y1":0,"x2":100]),
            ("select_screenshot_region", box.merging(["holdMs":599]) { _,v in v }),
            ("select_screenshot_region", box.merging(["durationMs":2001]) { _,v in v }),
            ("multi_swipe", ["paths":[path,[b,a]],"holdMs":5001]),
            ("multi_swipe", ["paths":[path,[b,a]],"holdMs":-1]),
            ("multi_swipe", [:]),
            ("multi_swipe", ["paths":path]),
            ("multi_swipe", ["paths":[path]]),
            ("multi_swipe", ["paths":[path,[b]]]),
            ("multi_swipe", ["paths":Array(repeating:path, count:11)]),
            ("multi_swipe", ["paths":[path, Array(repeating:b, count:33)]]),
            ("swipe_points", ["points":[a]]),
            ("swipe_points", ["points":Array(repeating:a, count:33)]),
            ("swipe_points", ["points":path,"durationMs":9]),
            ("pinch_in", ["percent":0]),
            ("pinch_out", ["percent":101]),
            ("pinch_in", ["percent":true]),
            ("pinch_out", ["durationMs":5001])
        ]
        for (name, args) in malformed {
            _ = try await rpc("tools/call", ["name":name, "arguments":args], -32602)
        }
        print("OK  MCP gesture schemas reject malformed paths, coordinates, counts, durations and percentages")
    }

    private static func checkSelection(_ directory: URL, _ touch: FakeMultiTouch,
                                       call: (String, JSON, Bool) async throws -> JSON) async throws {
        func put(_ name: String, _ value: String) throws {
            try value.write(to:directory.appendingPathComponent(name),atomically:true,encoding:.utf8)
        }
        func strokes() throws -> [[Int]] {
            let data = try Data(contentsOf:directory.appendingPathComponent("calls"))
            return try data.split(separator:10).compactMap { line in
                let rpc = try JSONSerialization.jsonObject(with:line) as! [Any]
                return rpc[0] as? String == "swipe" ? rpc[1] as? [Int] : nil
            }
        }
        let before = try strokes()
        let box: JSON = ["x1":25,"y1":40,"x2":75,"y2":60,"unit":"percent","durationMs":450]
        let n = touch.presses.count
        try put("setting", "none")
        _ = try await call("select_screenshot_region",box,true)
        try put("setting", "partial_screen_shot")
        try put("focus", "PartialScreenshot")
        _ = try await call("select_screenshot_region",box,true)
        precondition(touch.presses.count == n)
        try put("focus", "org.example")
        _ = try await call("select_screenshot_region",box,true)
        let afterTimeout = try strokes()
        precondition(touch.presses.count == n + 1 && before == afterTimeout)
        touch.onPress = { try put("focus", "PartialScreenshot") }
        let output = try await call("select_screenshot_region",box,false)
        touch.onPress = nil
        let result = try JSONSerialization.jsonObject(with:Data((output["text"] as! String).utf8)) as! JSON
        let actual = try strokes()
        precondition(actual == before + [[270,768,809,1151,90]])
        precondition(touch.presses.last?.count == 3 && touch.pressDurations.last == 1100)
        precondition(result["saved"] as? Bool == false && result["window"] as? String == "PartialScreenshot")
        print("OK  three-finger screenshot selection, no stroke on failed activation or pre-existing overlay")
    }

    private static func startDeviceAgent(in directory: URL) async throws -> Process {
        // Exercise the actual remote shell snippets with both Android 9 and 11 outputs.
        let commands = #"""
        #!/bin/bash
        case "$(basename "$0") $*" in
          "getprop ro.miui.ui.version.name") if [[ -f policy ]]; then echo V10; else echo V125; fi ;;
          "getprop ro.build.version.sdk") if [[ -f policy ]]; then echo 28; else echo 30; fi ;;
          "settings get system three_gesture_down") if [[ -f policy ]]; then echo null; else echo screen_shot; fi ;;
          "dumpsys window policy") echo "      mThreeGestureDown=$(cat policy)" ;;
          "dumpsys window displays") echo "Display info without focus" ;;
          "dumpsys window") echo "mCurrentFocus=Window{test u0 $(cat focus)}" ;;
          *) exit 1 ;;
        esac
        """#
        for name in ["getprop","settings","dumpsys"] {
            let file = directory.appendingPathComponent(name)
            try commands.write(to:file,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:file.path)
        }
        let adb = directory.appendingPathComponent("adb")
        try #"""
        #!/bin/bash
        set -eu
        cd "$(dirname "$0")"
        if [[ "${3:-}" == shell ]]; then
            case "$5" in
              "sh -c 'getprop ro.build.version.release'") echo 15; exit ;;
              "sh -c 'bad'") printf 'out'; printf 'error' >&2; exit 17 ;;
              "sh -c 'slow'") printf 'started'; exec sleep 15 ;;
              "sh -c 'block'") touch running; exec sleep 15 ;;
              "sh -c "*) exit 91 ;;
              *three_gesture_down*|*"dumpsys window displays"*) PATH="$PWD:$PATH" exec /bin/sh -c "$5" ;;
              *three_gesture_long_press*) cat setting; exit ;;
            esac
        fi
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
                    'deviceInfo': {'displayWidth':1080, 'displayHeight':1920},
                    'gesture': args[-1:] != [2],
                    'dumpWindowHierarchy': '<hierarchy>相册</hierarchy>',
                    'objInfo': {'text':'确定', 'bounds':dict(left=0,top=0,right=400,bottom=400),
                                'visibleBounds':dict(left=28,top=22,right=50,bottom=90)},
                    'pressKey': args != ['menu']
                }
                if name == 'objInfo' and (args[0]['mask'] == 0 or args[0].get('resourceId') == 'app:id/map'):
                    results[name] = dict(visibleBounds=dict(left=40,top=0,right=1040,bottom=1920))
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

    private static func checkAutomation(in directory: URL, multiTouch: FakeMultiTouch,
                                        call: (String, JSON, Bool) async throws -> JSON) async throws {
        let info = try await call("device_info", ["serial":"ABC"], false)
        let xml = try await call("dump_hierarchy", ["compressed":true], false)
        precondition(info["text"] as? String == #"{"displayHeight":1920,"displayWidth":1080}"#)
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

        let a = ["x":0, "y":0], b = ["x":150, "y":800]
        let c = ["x":1079, "y":1919], d = ["x":920, "y":810]
        let paths = [[a,b],[c,d]]
        _ = try await call("multi_swipe", ["paths":paths, "serial":"XYZ"], true)
        _ = try await call("multi_swipe", ["paths":paths, "serial":"ABC", "durationMs":450], false)
        _ = try await call("multi_swipe", ["paths":[[a,a],[c,d]]], false)
        // A rejected U2 gesture must never be replayed through scrcpy.
        _ = try await call("multi_swipe", ["paths":paths, "durationMs":10], true)
        _ = try await call("swipe_points", ["points":[a,b,c], "durationMs":400], false)
        _ = try await call("swipe_points", ["points":[a,b,c,d], "durationMs":10], false)
        _ = try await call("pinch_in", [:], false)
        _ = try await call("pinch_out", ["resourceId":"app:id/map","percent":65,"durationMs":500], false)
        let three = try await call("multi_swipe", ["paths":[[a,b],[c,d],[b,c]]], false)
        precondition((three["text"] as! String).contains("三指下滑截屏"))
        _ = try await call("multi_swipe", ["paths":[[a,b,c],[c,d]],"durationMs":750], false)
        // U2 rounds movement to zero when a finger travels less than one pixel per step.
        _ = try await call("multi_swipe", ["paths":[[a,b],[c,["x":1060,"y":1910]]]], false)
        let maximum = (0..<10).map { finger in (0..<32).map { ["x":finger * 100, "y":$0 * 50] } }
        _ = try await call("multi_swipe", ["paths":maximum,"durationMs":5000], false)
        _ = try await call("multi_swipe", ["paths":[[a,b],[c,["x":1080,"y":0]]]], true)
        _ = try await call("swipe_points", ["points":[a,["x":0,"y":1920],b]], true)
        _ = try await call("multi_swipe", ["paths":[[a,b],[a,d]]], true)
        _ = try await call("multi_swipe", ["paths":[[a,a],[c,c]]], true)
        _ = try await call("swipe_points", ["points":[a,a]], true)

        func target(_ mask: Int, _ values: JSON) -> JSON {
            var result = values
            result["mask"] = mask
            result["childOrSibling"] = [String]()
            result["childOrSiblingSelector"] = [JSON]()
            return result
        }
        let screen = target(0, [:])
        let readDisplay: [Any] = ["deviceInfo", [Any]()]
        let expected: [[Any]] = [
            readDisplay,
            ["dumpWindowHierarchy", [true,50] as [Any]],
            ["objInfo", [target(0x01200001, selector)]],
            ["objInfo", [target(0x40, ["description":"保存"])]],
            ["click", [39,56]], // center of visibleBounds, not the unclipped bounds
            readDisplay, ["click", [91,12,500]],
            readDisplay, ["swipe", [10,900,20,40,80]],
            ["pressKey", ["home"]],
            ["pressKey", ["menu"]],
            ["setText", [target(0x1020000, ["focused":true,"instance":0]), value] as [Any]],
            ["setText", [target(0x1000012, ["textContains":"标题","className":"EditText","instance":0]), ""] as [Any]],
            readDisplay, ["gesture", [screen,a,c,b,d,90] as [Any]],
            readDisplay, ["gesture", [screen,a,c,a,d,60] as [Any]],
            readDisplay, ["gesture", [screen,a,c,b,d,2] as [Any]],
            readDisplay, ["swipePoints", [[0,0,150,800,1079,1919],41] as [Any]],
            readDisplay, ["swipePoints", [[0,0,150,800,1079,1919,920,810],2] as [Any]],
            ["objInfo", [screen]], readDisplay,
            ["gesture", [screen,["x":137,"y":960],["x":943,"y":960],["x":520,"y":960],["x":560,"y":960],60] as [Any]],
            ["objInfo", [target(0x200000, ["resourceId":"app:id/map"])]], readDisplay,
            ["gesture", [screen,["x":520,"y":960],["x":560,"y":960],["x":209,"y":960],["x":871,"y":960],100] as [Any]],
            readDisplay, readDisplay, readDisplay, readDisplay, // scrcpy gestures
            readDisplay, readDisplay  // out-of-bounds gestures
        ]
        let calls = try Data(contentsOf: directory.appendingPathComponent("calls")).split(separator: 10)
        let actual = try calls.map { try JSONSerialization.jsonObject(with: $0) }
        let recorded = try JSONSerialization.data(withJSONObject: actual, options: .sortedKeys)
        let wanted = try JSONSerialization.data(withJSONObject: expected, options: .sortedKeys)
        precondition(recorded == wanted, "Unexpected UIAutomator2 calls: \(actual)")
        let p = TouchPoint(x:0,y:0), q = TouchPoint(x:150,y:800)
        let r = TouchPoint(x:1079,y:1919), s = TouchPoint(x:920,y:810)
        let tenFingers = (0..<10).map { finger in (0..<32).map { TouchPoint(x:finger * 100, y:$0 * 50) } }
        precondition(multiTouch.swipes == [[[p,q],[r,s],[q,r]], [[p,q,r],[r,s]],
                                            [[p,q],[r,TouchPoint(x:1060,y:1910)]], tenFingers])
        precondition(multiTouch.durations == [300,750,300,5000])
        _ = try await call("pinch_out", ["percent":1], false)
        let short = [[TouchPoint(x:520,y:960),TouchPoint(x:516,y:960)],
                     [TouchPoint(x:560,y:960),TouchPoint(x:564,y:960)]]
        precondition(multiTouch.swipes.last == short)
        _ = try await call("pinch_in", ["percent":1], false)
        precondition(multiTouch.swipes.last == short.map { Array($0.reversed()) })
        _ = try await call("pinch_in", ["text":"narrow"], true)
        print("OK  MCP tools to UIAutomator2 RPCs, selectors, gestures, keys, text and hierarchy")
    }
}
