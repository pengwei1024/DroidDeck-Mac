import Foundation

extension MCPService {
    private static let namedKeys = [
        "home":3, "back":4, "left":21, "right":22, "up":19, "down":20, "center":23,
        "menu":82, "search":84, "enter":66, "delete":67, "recent":187, "volume_up":24,
        "volume_down":25, "volume_mute":164, "power":26, "camera":27
    ]
    private static let editorCodes = ["go":2, "search":3, "send":4, "next":5, "done":6, "previous":7]

    static var deviceTools: [Tool] {
        let package: Object = ["type":"string", "maxLength":255]
        let app = ["package":package, "activity":["type":"string", "maxLength":512,
                    "description":"Fully qualified Activity class or a relative name starting with a dot."] as Object]
        let bool: Object = ["type":"boolean"]
        let value: Object = ["type":"string"]
        let keyCode: Object = ["type":"integer", "minimum":1, "maximum":65535]
        let textFields = nativeSelectorFields.merging(["value":value]) { _, v in v }
        return [
            Tool("app_start","Launch an app's main entry point or an explicit Activity.",app,required:["package"]),
            Tool("app_stop","Force-stop the package for the current Android user. Unsaved data may be lost.",["package":package],required:["package"]),
            Tool("app_wait","Wait for the foreground package and optional Activity. Returns false on timeout, default 5 seconds.",
                 app.merging(["timeoutMs":["type":"integer","minimum":0,"maximum":60000]]) { _, v in v },required:["package"],readOnly:true),
            Tool("get_clipboard","Read Android clipboard text. Null means empty, non-text, or unavailable.",readOnly:true),
            Tool("set_clipboard","Replace Android clipboard text. Pass an empty value to clear the text.",["value":value],required:["value"]),
            Tool("paste_clipboard","Paste the Android clipboard into the focused field."),
            Tool("get_toast","Read the last Toast observed by the Android agent, or null. Set clear to forget it after reading.",["clear":bool]),
            Tool("set_text","Replace text in a matched field or the focused field. An empty value clears it.",textFields,required:["value"]),
            Tool("append_text","Append to a readable plain text field. Omit the selector to use the focused field.",textFields,required:["value"]),
            Tool("insert_text","Insert at the cursor or replace selected text by pasting. Replaces the Android clipboard.",
                 ["value":["type":"string","minLength":1]],required:["value"]),
            Tool("editor_action","Send an IME editor action. Requires UIAutomator2 AdbKeyboard already selected on Android.",
                 ["action":["type":"string","enum":editorCodes.keys.sorted()]],required:["action"]),
            Tool("open_notification","Open the Android notification shade."),
            Tool("open_quick_settings","Open the Android quick settings panel."),
            Tool("screen_on","Wake the screen without unlocking it."),
            Tool("screen_off","Put the screen to sleep."),
            Tool("set_orientation","Set and lock the screen orientation. Use freeze_rotation(false) to allow rotation again.",
                 ["orientation":["type":"string","enum":["natural","left","right"]]],required:["orientation"]),
            Tool("freeze_rotation","Lock the current rotation or allow automatic rotation.",["freeze":bool],required:["freeze"]),
            Tool("press","Press or long-press an Android key.",
                 ["key":["type":"string","enum":namedKeys.keys.sorted()],"longPress":bool],required:["key"]),
            Tool("press_keycode","Send an Android KeyEvent key code. Choose longPress or an optional metaState modifier mask.",
                 ["keyCode":keyCode,"longPress":bool,"metaState":["type":"integer","minimum":0,"maximum":Int(Int32.max)]],required:["keyCode"]),
            Tool("key_combination","Press 2–8 distinct Android key codes together, modifiers first. On older devices only modifiers plus one key without a hold are supported, via pressKeyCode and metaState.",
                 ["keyCodes":["type":"array","items":keyCode,"minItems":2,"maxItems":8,"uniqueItems":true],
                  "durationMs":["type":"integer","minimum":0,"maximum":5000]],required:["keyCodes"])
        ]
    }

    static func runDevice(_ name: String, _ args: Object, _ context: ActionContext) async throws -> Any {
        func perform(_ method: String, _ params: [Any] = []) async throws {
            let result = try await context.rpc(method, params)
            // UIAutomator2 uses both void (JSON null) and boolean methods.
            guard result is NSNull || result as? Bool == true else { throw Failure("设备未能执行 \(name)。") }
        }
        // Some Android 9 builds send even the usage text to stderr and exit 0
        // for unknown commands. Capture both streams for the probe and dispatch.
        // Only pass key codes as positional arguments, never as shell text.
        let inputCommand = ["sh","-c",#"exec input "$@" 2>&1"#,"input"]
        func input(_ argv: [String]) async throws {
            let message = try await deviceCommand(inputCommand + argv, context)
            guard message.isEmpty else { throw Failure("设备不支持该按键操作，或拒绝了输入。\(message.prefix(240))") }
        }
        try context.check()
        switch name {
        case "app_start","app_stop","app_wait":
            return try await runApp(name, args, context)
        case "get_clipboard": return try await context.rpc("getClipboard")
        case "set_clipboard","insert_text":
            guard let value = args["value"] as? String, name != "insert_text" || !value.isEmpty else {
                throw Failure("请提供要输入的文本。")
            }
            try await perform("setClipboard", ["DroidDeck", value])
            // Never paste stale clipboard contents if Android silently denied the write.
            guard let actual = try await context.rpc("getClipboard") as? String, actual.utf8.elementsEqual(value.utf8) else {
                throw Failure("无法核实设备剪贴板内容，请检查 Android 剪贴板权限。")
            }
            if name == "insert_text" { try await perform("pasteClipboard") }
        case "paste_clipboard": try await perform("pasteClipboard")
        case "get_toast":
            let last = try await context.rpc("getLastToast")
            if args["clear"] as? Bool == true { try await perform("clearLastToast") }
            return last
        case "set_text","append_text":
            let target = try selector(args, fallback:.textField)
            guard let value = args["value"] as? String else { throw Failure("缺少文本内容。") }
            if name == "append_text" {
                guard !value.isEmpty, let original = try await context.rpc("getText",[target]) as? String,
                      !original.contains("•"), !original.contains("●"), original.utf8.count + value.utf8.count <= 65536 else {
                    throw Failure("无法安全追加文本。请检查输入内容，避免使用密码框或不可读的输入框。")
                }
                try await perform("setText",[target, original + value])
            } else {
                try await perform("setText",[target,value])
            }
        case "editor_action":
            guard let action = args["action"] as? String, let code = editorCodes[action] else { throw Failure("无效的键盘动作。") }
            try await editorAction(code, context)
        case "open_notification": try await perform("openNotification")
        case "open_quick_settings": try await perform("openQuickSettings")
        case "screen_on": try await perform("wakeUp")
        case "screen_off": try await perform("sleep")
        case "set_orientation":
            guard let orientation = args["orientation"] as? String else { throw Failure("请选择屏幕方向。") }
            try await perform("setOrientation",[orientation])
        case "freeze_rotation":
            guard let freeze = args["freeze"] as? Bool else { throw Failure("请选择是否锁定旋转。") }
            try await perform("freezeRotation",[freeze])
        case "press","press_keycode":
            let key = args["key"] as? String
            guard let code = key.flatMap({ namedKeys[$0] }) ?? args["keyCode"] as? Int else { throw Failure("缺少按键。") }
            if args["longPress"] as? Bool == true {
                guard args["metaState"] == nil else { throw Failure("长按不支持同时设置 metaState。") }
                try await input(["keyevent","--longpress",String(code)])
            } else if let key, key != "back" { try await perform("pressKey",[key]) }
            else if let mask = args["metaState"] as? Int { try await perform("pressKeyCode",[code,mask]) }
            // UiDevice.pressBack waits for an accessibility event that some
            // overlays never emit after dismissal. Use the injection result.
            else { try await perform("pressKeyCode",[code]) }
        case "key_combination":
            guard let codes = args["keyCodes"] as? [Int], Set(codes).count == codes.count else {
                throw Failure("组合键的按键编码不能重复。")
            }
            // Pick a backend before sending any keys. Never replay a shortcut.
            let help = try await deviceCommand(inputCommand, context)
            if lacksKeyCombination(help) {
                guard (args["durationMs"] as? Int ?? 0) == 0 else {
                    throw Failure("设备不支持定时组合键。请省略 durationMs，使用修饰键加一个普通键。")
                }
                let (key, mask) = try shortcut(codes)
                try await perform("pressKeyCode",[key,mask])
                return ["backend":"pressKeyCode","keyCode":key,"metaState":mask,
                        "note":"设备不支持 input keycombination，已向目标键附加修饰状态，未单独按下修饰键。"] as Object
            }
            var argv = ["keycombination"]
            if let duration = args["durationMs"] as? Int { argv += ["-t",String(duration)] }
            try await input(argv + codes.map(String.init))
        default: throw Failure("未知设备操作。")
        }
        return "OK"
    }

    private static func lacksKeyCombination(_ help: String) -> Bool {
        let commands = help.split(whereSeparator:\.isNewline).compactMap { $0.split(whereSeparator:\.isWhitespace).first }
        return help.hasPrefix("Usage: input ") && commands.contains("keyevent") &&
            commands.contains("tap") && !help.contains("keycombination")
    }

    private static func shortcut(_ codes: [Int]) throws -> (Int, Int) {
        // Android KeyEvent includes both the directional and universal modifier bits.
        let modifiers = [
            57:0x12, 58:0x22,      // Alt
            59:0x41, 60:0x81,      // Shift
            113:0x3000, 114:0x5000, // Ctrl
            117:0x30000, 118:0x50000, // Meta
            63:0x04, 119:0x08       // Sym, Function
        ]
        let masks = codes.dropLast().compactMap { modifiers[$0] }
        // KEYCODE_NUM (78) is a modifier with no dedicated Android meta mask.
        guard let key = codes.last, key != 78, modifiers[key] == nil,
              !masks.isEmpty, masks.count == codes.count - 1 else {
            throw Failure("设备不支持 input keycombination，仅支持修饰键在前、一个普通键在后的快捷键。")
        }
        return (key, masks.reduce(0, |))
    }

    private static func deviceCommand(_ argv: [String], _ context: ActionContext, timeout: Double = 10) async throws -> String {
        try context.check()
        let output = try await context.client.shell(argv, timeout:timeout)
        try context.check()
        return String(decoding:output, as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
    }

    private static func activityName(_ raw: String, package: String) throws -> String {
        guard raw.range(of: #"\A\.?[a-zA-Z_$][a-zA-Z0-9_$]*(\.[a-zA-Z_$][a-zA-Z0-9_$]*)*\z"#,
                        options:.regularExpression) != nil else { throw Failure("Activity 名称无效。") }
        return raw.hasPrefix(".") ? package + raw : raw
    }

    private static func launcherIntent(_ package: String, _ context: ActionContext) async throws -> [String] {
        // Some Android versions fail to launch a package-only intent even when
        // the launcher Activity is resolvable. Resolve first and issue one start.
        let main = ["-a","android.intent.action.MAIN","-c","android.intent.category.LAUNCHER"]
        let implicit = main + ["-p",package]
        let resolve = ["cmd","package","resolve-activity","--brief","--user","current"] + implicit
        func unsupported(_ text: String) -> Bool {
            text.contains("cmd: not found") || text.contains("cmd: inaccessible or not found")
                || text.hasPrefix("Unknown command: resolve-activity")
        }
        let reply: String
        do { reply = try await deviceCommand(resolve, context) }
        catch let error as Failure where unsupported(error.message) { return implicit }
        if unsupported(reply) { return implicit }
        let prefix = package + "/"
        guard let component = reply.split(whereSeparator:\.isNewline).last, component.hasPrefix(prefix) else {
            throw Failure("未找到 \(package) 的启动入口，请指定 activity。")
        }
        let activity = try activityName(String(component.dropFirst(prefix.count)), package:package)
        return main + ["-n","\(package)/\(activity)"]
    }

    private static func runApp(_ name: String, _ args: Object, _ context: ActionContext) async throws -> Any {
        guard let package = args["package"] as? String, Path.validPackage(package) else { throw Failure("Android 包名无效。") }
        let activity = try (args["activity"] as? String).map { try activityName($0, package:package) }
        if name == "app_wait" {
            let timeout = args["timeoutMs"] as? Int ?? 5000
            let deadline = ContinuousClock.now + .milliseconds(timeout)
            repeat {
                try context.check()
                let active = try await context.client.activity()
                try context.check()
                if let active, active.package == package, activity == nil || active.name == activity { return true }
                if .now >= deadline { break }
                if context.monitoring { try await context.pollWatchers() }
                try await Task.sleep(until:min(deadline, .now + .milliseconds(200)),clock:.continuous)
            } while .now < deadline
            return false
        }
        if name == "app_stop" {
            let reply = try await deviceCommand(["am","force-stop","--user","current",package], context)
            guard reply.isEmpty else { throw Failure("停止应用失败。\(reply.prefix(240))") }
        } else {
            var argv = ["am","start","-W","--user","current"]
            if let activity { argv += ["-n","\(package)/\(activity)"] }
            else { argv += try await launcherIntent(package, context) }
            let reply = try await deviceCommand(argv, context, timeout:25)
            guard reply.split(whereSeparator:\.isNewline).contains("Status: ok") else {
                throw Failure("设备未确认应用启动。\(reply.prefix(360))")
            }
        }
        return "OK"
    }

    private static func editorAction(_ code: Int, _ context: ActionContext) async throws {
        // An ENTER key is not an InputConnection.performEditorAction. Only send
        // to the already-selected AdbKeyboard, never install or switch an IME.
        let ime = try await deviceCommand(["settings","--user","current","get","secure","default_input_method"], context)
        let packages = ["com.github.uiautomator", "com.github.uiautomator2"]
        guard let package = packages.first(where: { ime == "\($0)/.AdbKeyboard" || ime == "\($0)/\($0).AdbKeyboard" }) else {
            throw Failure("键盘动作需要在设备上选用 UIAutomator2 AdbKeyboard。普通回车可使用 press 的 enter 键。")
        }
        let reply = try await deviceCommand(["am","broadcast","--user","current","-p",package,
                                             "-a","ADB_KEYBOARD_EDITOR_CODE","--es","code",String(code)], context)
        guard reply.range(of: #"\bresult=-1\b"#, options:.regularExpression) != nil else {
            throw Failure("AdbKeyboard 未确认键盘动作，请检查输入框焦点和输入法状态。")
        }
    }
}
