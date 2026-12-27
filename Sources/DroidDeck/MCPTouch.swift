import Foundation

extension MCPService {
    static var touchTools: [Tool] {
        let unit: Object = ["type":"string","enum":["px","percent"],"default":"px",
                            "description":"Integer pixels, or percentages from 0 to 100 (inclusive) of the current display."]
        let coordinate: Object = ["type":"number","minimum":0,"maximum":65535]
        let duration: Object = ["type":"integer","minimum":10,"maximum":5000]
        let delay: Object = ["type":"integer","minimum":0,"maximum":5000]
        let point = ["x":coordinate,"y":coordinate]
        let location: Object = ["type":"object","properties":point,"required":["x","y"],"additionalProperties":false]
        let path: Object = ["type":"array","minItems":2,"maxItems":32,"items":location]
        let paths: Object = ["type":"array","minItems":2,"maxItems":10,"items":path]
        let line = ["x1":coordinate,"y1":coordinate,"x2":coordinate,"y2":coordinate,"unit":unit,"durationMs":duration]
        var region = line
        region["holdMs"] = ["type":"integer","minimum":600,"maximum":5000,"default":1100]
        region["durationMs"] = ["type":"integer","minimum":100,"maximum":2000,"default":500]
        let ends = ["x1","y1","x2","y2"]
        let element: Object = ["type":"object","properties":selectorFields,"required":[String](),"additionalProperties":false]
        var double = selectorFields
        double["x"] = coordinate
        double["y"] = coordinate
        double["unit"] = unit
        double["intervalMs"] = ["type":"integer","minimum":40,"maximum":500,"default":80]
        var pinch = nativeSelectorFields
        pinch["percent"] = ["type":"integer","minimum":1,"maximum":100,"default":80]
        pinch["durationMs"] = duration
        let targets = Set(selectorFields.keys)

        // Coordinates have a shared unit, including all the vertices of a multi-finger path.
        func valid(_ args: Object) -> Bool {
            let percent = args["unit"] as? String == "percent"
            func validPoint(_ point: Object) -> Bool {
                for key in ["x","y","x1","y1","x2","y2"] {
                    guard let raw = point[key] else { continue }
                    guard let n = raw as? NSNumber else { return false }
                    if percent ? n.doubleValue > 100 : n as? Int == nil { return false }
                }
                return true
            }
            if let paths = args["paths"] as? [[Object]] { return paths.joined().allSatisfy(validPoint) }
            if let points = args["points"] as? [Object] { return points.allSatisfy(validPoint) }
            return validPoint(args) && (args["x"] == nil) == (args["y"] == nil)
        }

        return [
            Tool("click","Tap a point. Set durationMs for a long press.",
                 ["x":coordinate,"y":coordinate,"unit":unit,"durationMs":duration], required:["x","y"], validate:valid),
            Tool("double_click","Tap twice at x,y or on a selected element. intervalMs is the gap between taps.",
                 double, validate:{ args in
                    guard valid(args) else { return false }
                    return args["x"] != nil ? targets.isDisjoint(with: args.keys)
                        : args["unit"] == nil && !targets.isDisjoint(with: args.keys)
                 }),
            Tool("swipe","Swipe between two points. Duration defaults to 300 ms.",line,required:ends,validate:valid),
            Tool("drag","Long press and drag between two points. durationMs controls movement after the long press.",
                 line,required:ends,validate:valid),
            Tool("drag_to","Long press the source element and drag to the target element. Each takes a selector or XPath.",
                 ["source":element,"target":element,"durationMs":duration],required:["source","target"]),
            Tool("swipe_points","Trace one finger through 2–32 points. Total duration defaults to 300 ms.",
                 ["points":path,"unit":unit,"durationMs":duration],required:["points"],validate:valid),
            Tool("multi_swipe","Swipe 2–10 fingers together with distinct starts. Hold still for holdMs before moving for durationMs (default 300 ms). For a stationary hold prefer multi_long_press.",
                 ["paths":paths,"unit":unit,"durationMs":duration,"holdMs":delay],required:["paths"],validate:valid),
            Tool("multi_long_press","Hold 2–10 distinct screen points simultaneously, then lift all fingers. For a Xiaomi partial screenshot followed by a selection, use select_screenshot_region.",
                 ["points":["type":"array","minItems":2,"maxItems":10,"items":location],
                  "unit":unit,"durationMs":["type":"integer","minimum":100,"maximum":5000,"default":1000]],
                 required:["points"],validate:valid),
            Tool("select_screenshot_region","On Xiaomi with three-finger partial screenshots enabled, hold three fingers, lift, then draw a box from x1,y1 to x2,y2 only after the system overlay appears. Leaves selection open without saving or sharing.",
                 region,required:ends,validate:valid),
            Tool("pinch_in","Move two fingers together on a matching element or the first root element. Defaults to 80 percent over 300 ms.",pinch),
            Tool("pinch_out","Spread two fingers on a matching element or the first root element. Defaults to 80 percent over 300 ms.",pinch),
            Tool("touch_down","Hold a finger down until touch_up or timeoutMs (default 10000, counted from DOWN). Optionally wait holdMs before returning. Only touch_move, touch_up and screenshot can follow while held.",
                 ["x":coordinate,"y":coordinate,"unit":unit,"holdMs":delay,
                  "timeoutMs":["type":"integer","minimum":250,"maximum":10000,"default":10000]],
                 required:["x","y"],validate:{ valid($0) && ($0["holdMs"] as? Int ?? 0) < ($0["timeoutMs"] as? Int ?? 10000) }),
            Tool("touch_move","Move the held finger to x,y over durationMs, then pause for holdMs. Both default to 0. This does not extend the initial timeout.",
                 ["x":coordinate,"y":coordinate,"unit":unit,"durationMs":delay,"holdMs":delay],required:["x","y"],validate:valid),
            Tool("touch_up","Release the held finger at the last position or provide both x and y.",
                 ["x":coordinate,"y":coordinate,"unit":unit],validate:{ valid($0) && ($0["unit"] == nil || $0["x"] != nil) })
        ]
    }

    func runTouch(_ name: String, _ args: Object, _ context: ActionContext) async throws -> Any {
        let duration = args["durationMs"] as? Int ?? 300
        let steps = max(2, duration / 5)
        let percent = args["unit"] as? String == "percent"
        func display() async throws -> TouchDisplay { try await TouchDisplay(context.rpc("deviceInfo")) }
        let result: Any
        switch name {
        case "multi_long_press":
            guard let raw = args["points"] as? [Object] else { throw Failure("请提供长按坐标。") }
            let screen = try await display()
            let points = try raw.map { try TouchDisplay.point($0, screen, percent) }
            return try await longPress(points, duration:args["durationMs"] as? Int ?? 1000, screen:screen, context:context)
        case "select_screenshot_region":
            return try await selectRegion(args, screen:display(), percent:percent, context:context)
        case "click", "swipe", "drag":
            // Android can acknowledge off-display input without delivering it.
            let screen = try await display()
            if name == "click" {
                let p = try TouchDisplay.point(args, screen, percent)
                var tap = [p.x,p.y]
                if let ms = args["durationMs"] as? Int { tap.append(ms) }
                result = try await context.rpc("click",tap)
            } else {
                let p = try TouchDisplay.point(args, screen, percent, "1")
                let q = try TouchDisplay.point(args, screen, percent, "2")
                result = try await context.rpc(name,[p.x,p.y,q.x,q.y,steps])
            }
        case "drag_to":
            guard let source = args["source"] as? Object, let target = args["target"] as? Object else {
                throw Failure("请提供拖动的起始和目标控件。")
            }
            let p = try await Self.elementCenter(source, in:context)
            let q = try await Self.elementCenter(target, in:context)
            result = try await context.rpc("drag",[p.x,p.y,q.x,q.y,steps])
        case "swipe_points","multi_swipe","pinch_in","pinch_out":
            let screen = percent ? try await display() : nil
            let paths: [[TouchPoint]]
            if name == "pinch_in" || name == "pinch_out" {
                paths = try await pinchPaths(args, inward:name == "pinch_in", context)
            } else {
                paths = try swipePaths(args, display:screen, percent:percent)
            }
            let hold = args["holdMs"] as? Int ?? 0
            let stationary = paths.allSatisfy { path in path.dropFirst().allSatisfy { $0 == path[0] } }
            if stationary {
                guard paths.count > 1, let ms = args["durationMs"] as? Int, ms >= 100, hold == 0 else {
                    throw Failure("静止长按请用 multi_long_press，或为静止的多指轨迹指定至少 100 毫秒的 durationMs。")
                }
            }
            let size: TouchDisplay
            if let screen { size = screen } else { size = try await display() }
            for point in paths.joined() { try size.check(point) }
            if stationary {
                return try await longPress(paths.map { $0[0] }, duration:duration, screen:size, context:context)
            } else if paths.count == 1 {
                // AndroidX sleeps once on DOWN, then stepsPerSegment - 1 times per segment.
                let segments = paths[0].count - 1
                let perSegment = max(2, (steps - 1 + segments / 2) / segments + 1)
                result = try await context.rpc("swipePoints", [paths[0].flatMap { [$0.x, $0.y] }, perSegment])
            } else if hold == 0 && canUseTwoPointerGesture(paths, steps:steps) {
                let target = try Self.selector([:], fallback:.root)
                func point(_ p: TouchPoint) -> [String:Int] { ["x":p.x,"y":p.y] }
                result = try await context.rpc("gesture", [target, point(paths[0][0]), point(paths[1][0]),
                                                           point(paths[0][1]), point(paths[1][1]), steps])
            } else {
                try context.check()
                try await multiTouch.swipe(context.client, paths:paths, durationMs:duration, width:size.width, height:size.height, holdMs:hold)
                guard name == "multi_swipe" else { return "OK" }
                let message = "Sent \(paths.count)-finger swipe"
                if let warning = await threeFingerWarning(paths.count, context) { return message + ". " + warning }
                return message
            }
        case "double_click","touch_down":
            let screen = try await display()
            let point: TouchPoint
            if name == "double_click", args["x"] == nil {
                point = try await Self.elementCenter(args, in:context)
                try screen.check(point)
            } else { point = try TouchDisplay.point(args, screen, percent) }
            try await heldTouch.begin(name, args, point, screen, context)
            return "OK"
        case "touch_move","touch_up":
            try await heldTouch.continueTouch(name, args, context)
            return "OK"
        default: throw Failure("未知触控工具。")
        }
        guard result as? Bool == true else { throw Failure("设备未能执行 \(name)。") }
        return "OK"
    }

    private func pinchPaths(_ args: Object, inward: Bool, _ context: ActionContext) async throws -> [[TouchPoint]] {
        let target = try Self.selector(args, fallback:.root)
        guard let item = try await context.rpc("objInfo", [target]) as? Object else { throw Failure("未找到缩放控件。") }
        let (center, width) = try Self.visibleGeometry(item)
        // AndroidX's fixed 40px near span can exceed its percentage-based far
        // span. Scale the travel instead, then route short moves like multi_swipe.
        let near = 20, limit = (width - 1) / 2
        guard limit > near else { throw Failure("控件可见宽度不足，无法双指缩放。") }
        let travel = max(1, (limit - near) * (args["percent"] as? Int ?? 80) / 100)
        return [-1,1].map { side in
            let a = TouchPoint(x:center.x + side * near, y:center.y)
            let b = TouchPoint(x:a.x + side * travel, y:center.y)
            return inward ? [b,a] : [a,b]
        }
    }

    private func swipePaths(_ args: Object, display: TouchDisplay?, percent: Bool) throws -> [[TouchPoint]] {
        let raw: [[Object]]
        if let points = args["points"] as? [Object] { raw = [points] }
        else if let paths = args["paths"] as? [[Object]] { raw = paths }
        else { throw Failure("请提供滑动轨迹。") }
        let paths = try raw.map { path in try path.map { try TouchDisplay.point($0, display, percent) } }
        guard Set(paths.map { $0[0] }).count == paths.count else { throw Failure("每根手指的起点需要分开。") }
        return paths
    }

    private func longPress(_ points: [TouchPoint], duration: Int, screen: TouchDisplay, context: ActionContext) async throws -> Object {
        guard Set(points).count == points.count else { throw Failure("每根手指的长按位置需要分开。") }
        try context.check()
        let backend = try await multiTouch.longPress(context.client, points:points, durationMs:duration,
                                                    width:screen.width, height:screen.height, rotation:screen.rotation ?? 0)
        var result: Object = ["fingers":points.count,"durationMs":duration,"backend":backend]
        if backend == "scrcpy", let warning = await threeFingerWarning(points.count, context) {
            result["warning"] = warning
        }
        return result
    }

    // scrcpy confirms dispatch, but MIUI may then send ACTION_CANCEL to the app.
    // Read the shortcut only on affected systems. Never change it or replay input.
    private func threeFingerWarning(_ count: Int, _ context: ActionContext) async -> String? {
        guard count == 3, (try? context.check()) != nil else { return nil }
        let check = #"""
        case "$(getprop ro.miui.ui.version.name):$(getprop ro.build.version.sdk)" in
          V125:30) settings get system three_gesture_down ;;
          V10:28)
            # MIUI 10 may use the built-in default even when the setting is null.
            dumpsys window policy | sed -n 's/^[[:space:]]*mThreeGestureDown=//p' ;;
        esac
        """#
        guard let data = try? await context.client.shell(["sh","-c",check],timeout:1.5),
              String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines) == "screen_shot"
        else { return nil }
        return "MIUI 的「三指下滑截屏」可能拦截应用内三指手势。请检查实际效果，必要时手动关闭该快捷手势。"
    }

    private func selectRegion(_ args: Object, screen: TouchDisplay, percent: Bool, context: ActionContext) async throws -> Object {
        let start = try TouchDisplay.point(args, screen, percent, "1")
        let end = try TouchDisplay.point(args, screen, percent, "2")
        guard start.x != end.x, start.y != end.y else { throw Failure("选框需要有宽度和高度。") }
        func overlayFocused() async throws -> Bool {
            try context.check()
            // On Android 9 the displays subcommand omits the focus record.
            let focus = try await context.client.text(["sh","-c",
                "dumpsys window displays | grep 'mCurrentFocus=' || dumpsys window | grep 'mCurrentFocus='"])
            try context.check()
            return focus.split(whereSeparator:\.isNewline).count == 1 && focus.hasSuffix(" PartialScreenshot}")
        }
        try context.check()
        let setting = try await context.client.text(["settings","get","system","three_gesture_long_press"])
        guard setting == "partial_screen_shot" else {
            throw Failure("当前设备未配置小米三指长按局部截屏，未发送手势。")
        }
        guard try await !overlayFocused() else { throw Failure("已有局部截屏选框，请先完成或取消。") }
        let points = [(-1,1),(0,-1),(1,2)].map { offset,dy in
            TouchPoint(x:screen.width / 2 + offset * min(screen.width,screen.height) * 3 / 16,
                       y:screen.height / 3 + dy * min(screen.width,screen.height) / 160)
        }
        var reply = try await longPress(points, duration:args["holdMs"] as? Int ?? 1100, screen:screen, context:context)
        // The three contacts open a system window. A separate single-finger
        // stroke defines the box, and must never be sent to the underlying app.
        let deadline = ContinuousClock.now + .seconds(2)
        while try await !overlayFocused() {
            guard .now < deadline else { throw Failure("三指已抬起，但没有检测到小米局部截屏窗口，已停止划框。") }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard try await TouchDisplay(context.rpc("deviceInfo")) == screen, try await overlayFocused() else {
            throw Failure("屏幕方向或局部截屏窗口已改变，已停止划框。")
        }
        let steps = (args["durationMs"] as? Int ?? 500) / 5
        guard try await context.rpc("swipe",[start.x,start.y,end.x,end.y,steps]) as? Bool == true,
              try await overlayFocused() else { throw Failure("未能确认截屏选框，请查看手机屏幕。") }
        reply["window"] = "PartialScreenshot"
        reply["stroke"] = [start.x,start.y,end.x,end.y]
        reply["saved"] = false
        return reply
    }

    private func canUseTwoPointerGesture(_ paths: [[TouchPoint]], steps: Int) -> Bool {
        guard paths.count == 2 else { return false }
        return paths.allSatisfy { path in
            guard path.count == 2 else { return false }
            // AndroidX's integer deltas round to zero on a short drag.
            let distance = max(abs(path[1].x - path[0].x), abs(path[1].y - path[0].y))
            return distance == 0 || distance >= steps
        }
    }
}

@MainActor
private struct TouchDisplay: Equatable {
    let width: Int, height: Int
    let rotation: Int?

    init(_ info: Any) throws {
        guard let info = info as? MCPService.Object, let w = MCPService.integer(info["displayWidth"]),
              let h = MCPService.integer(info["displayHeight"]), (1...65535).contains(w), (1...65535).contains(h)
        else { throw Failure("无法读取设备当前的屏幕尺寸。") }
        width = w
        height = h
        rotation = MCPService.integer(info["displayRotation"])
    }

    func check(_ point: TouchPoint) throws {
        guard (0..<width).contains(point.x), (0..<height).contains(point.y) else {
            throw Failure("坐标超出当前屏幕范围（\(width) × \(height)），请重新获取 device_info。")
        }
    }

    static func point(_ args: MCPService.Object, _ screen: TouchDisplay?, _ percent: Bool, _ suffix: String = "") throws -> TouchPoint {
        let x = args["x" + suffix], y = args["y" + suffix]
        let p: TouchPoint
        if percent, let screen, let x = x as? NSNumber, let y = y as? NSNumber {
            p = TouchPoint(x:Int((x.doubleValue * Double(screen.width - 1) / 100).rounded()),
                           y:Int((y.doubleValue * Double(screen.height - 1) / 100).rounded()))
        } else if !percent, let x = MCPService.integer(x), let y = MCPService.integer(y) {
            p = TouchPoint(x:x,y:y)
        } else { throw Failure("无效的触点坐标。") }
        try screen?.check(p)
        return p
    }
}

/// A single short-lived forward keeps consecutive tap and motion RPCs on the
/// original device, including a final UP during a device switch or application exit.
@MainActor
final class HeldTouch {
    @MainActor private final class Contact {
        let request: U2Request
        let screen: TouchDisplay
        var point: TouchPoint?
        var timer: Task<Void,Never>?
        var operation: Task<Void,Error>?
        var finishing: Task<Void,Error>?
        var onFinish: [() -> Void] = []

        init(_ client: Client, _ screen: TouchDisplay) {
            request = U2Request(client:client)
            self.screen = screen
        }

        func check(_ context: MCPService.ActionContext) throws {
            try context.check()
            guard finishing == nil else { throw Failure("触点已自动释放。") }
        }

        func send(_ method: String, _ params: [Any]) async throws {
            let result = try await request.rpc(method,params,timeout:1.5)
            guard result as? Bool == true else { throw Failure("设备拒绝了触控操作。") }
        }

        func inject(_ action: Int, _ p: TouchPoint) async throws {
            // Record where UP is required even if the reply to DOWN or MOVE is lost.
            point = p
            try await send("injectInputEvent",[action,p.x,p.y,0])
        }

        func move(to end: TouchPoint, duration: Int, context: MCPService.ActionContext) async throws {
            guard let start = point else { throw Failure("请先调用 touch_down。") }
            let begin = DispatchTime.now().uptimeNanoseconds
            let total = UInt64(duration) * 1_000_000
            // Skip stale intermediate positions if a device reply takes more than a frame.
            while total > 0 {
                let elapsed = DispatchTime.now().uptimeNanoseconds - begin
                if elapsed >= total { break }
                try await Task.sleep(nanoseconds:min(16_666_667,total - elapsed))
                try check(context)
                let t = Double(DispatchTime.now().uptimeNanoseconds - begin) / Double(total)
                if t >= 1 { break }
                func at(_ a: Int, _ b: Int) -> Int { a + Int((Double(b-a) * t).rounded()) }
                let p = TouchPoint(x:at(start.x,end.x),y:at(start.y,end.y))
                if p != point && p != end { try await inject(2,p) }
            }
            try check(context)
            try await inject(2,end)
        }
    }

    private var active: Contact?
    var isRunning: Bool { active != nil }

    func release(_ completion: @escaping () -> Void = {}) {
        guard let contact = active else { completion(); return }
        contact.onFinish.append(completion)
        _ = finish(contact)
    }

    private func finish(_ contact: Contact) -> Task<Void,Error> {
        if let task = contact.finishing { return task }
        contact.timer?.cancel()
        // Never replay a lost UP. All terminal paths join this same cleanup task.
        let task = Task { [self] in
            defer {
                contact.request.close()
                active = nil
                for complete in contact.onFinish { complete() }
            }
            _ = await contact.operation?.result
            if let point = contact.point { try await contact.inject(1,point) }
        }
        contact.finishing = task
        return task
    }

    private func perform(_ contact: Contact, context: MCPService.ActionContext, end: Bool,
                         action: @escaping @MainActor () async throws -> Void) async throws {
        guard contact.operation == nil, contact.finishing == nil else { throw Failure("触点正在移动或已释放。") }
        let task = Task {
            try contact.check(context)
            try await action()
            try contact.check(context)
        }
        contact.operation = task
        defer { contact.operation = nil }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            try contact.check(context)
            if end { try await finish(contact).value }
        } catch {
            _ = await finish(contact).result
            throw error
        }
    }

    fileprivate func begin(_ name: String, _ args: MCPService.Object, _ point: TouchPoint, _ screen: TouchDisplay,
                           _ context: MCPService.ActionContext) async throws {
        try context.check()
        guard active == nil else { throw Failure("请先调用 touch_up 释放当前触点。") }
        let contact = Contact(context.client,screen)
        active = contact
        try await perform(contact, context:context, end:name == "double_click") { [self] in
            try await contact.request.open()
            try contact.check(context)
            guard try await contact.request.alive() else { throw Failure("UIAutomator2 已断开。") }
            try contact.check(context)
            if name == "double_click" {
                let tap = [point.x,point.y,30]
                try await contact.send("click",tap)
                try await Task.sleep(for:.milliseconds(args["intervalMs"] as? Int ?? 80))
                try contact.check(context)
                try await contact.send("click",tap)
                return
            }
            let timeout = args["timeoutMs"] as? Int ?? 10000
            // Keep the session alive until UP even if its initiating client disconnects.
            contact.timer = Task { [self] in
                do { try await Task.sleep(for:.milliseconds(timeout)) } catch { return }
                if self.active === contact { self.release() }
            }
            try await contact.inject(0,point)
            try await pause(args,contact,context)
        }
    }

    fileprivate func continueTouch(_ name: String, _ args: MCPService.Object,
                                   _ context: MCPService.ActionContext) async throws {
        guard let contact = active, contact.request.client.serial == context.client.serial,
              contact.point != nil else { throw Failure("当前设备没有按住的触点，请先调用 touch_down。") }
        try await perform(contact, context:context, end:name == "touch_up") { [self] in
            if name == "touch_up" && args["x"] == nil { return }
            let p = try TouchDisplay.point(args, contact.screen, args["unit"] as? String == "percent")
            let current = try await contact.request.rpc("deviceInfo",[],timeout:1.5)
            try contact.check(context)
            guard try TouchDisplay(current) == contact.screen else { throw Failure("屏幕尺寸或方向已改变，已停止触控。") }
            if name == "touch_up" { contact.point = p; return }
            try await contact.move(to:p,duration:args["durationMs"] as? Int ?? 0,context:context)
            try await pause(args,contact,context)
        }
    }

    // A bounded slice lets a stop/timeout release the contact promptly even during a hold.
    private func pause(_ args: MCPService.Object, _ contact: Contact, _ context: MCPService.ActionContext) async throws {
        let deadline = ContinuousClock.now + .milliseconds(args["holdMs"] as? Int ?? 0)
        while ContinuousClock.now < deadline {
            try contact.check(context)
            try await Task.sleep(until:min(deadline,ContinuousClock.now + .milliseconds(25)),clock:.continuous)
        }
    }
}
