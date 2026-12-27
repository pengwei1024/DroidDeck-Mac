import Foundation

@main @MainActor
struct MCPDeviceTests {
    typealias JSON = [String: Any]

    static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("DroidDeck-device-" + UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        func mode(_ name: String) throws { try name.write(to: file("mode"), atomically:true, encoding:.utf8) }
        func commands() -> [String] {
            let log = (try? String(contentsOf:file("log"))) ?? ""
            return log.split(whereSeparator:\.isNewline).map(String.init)
        }
        let adb = file("adb")
        try #"""
        #!/usr/bin/python3 -I
        import os, shlex, sys
        from pathlib import Path
        os.chdir(Path(__file__).parent)
        assert sys.argv[1:5] == ['-s','ABC','shell','-T']
        a = shlex.split(sys.argv[5])
        mode = Path('mode').read_text()
        if a[:4] == ['sh','-c','exec input "$@" 2>&1','input']:
            os.dup2(1,2)
            a = a[3:]
        with Path('log').open('a') as log: print(*a,file=log)
        if a[:3] == ['cmd','package','resolve-activity']:
            assert a[3:] == ['--brief','--user','current','-a','android.intent.action.MAIN',
                             '-c','android.intent.category.LAUNCHER','-p','org.example']
            if mode == 'legacy':
                sys.exit('Unknown command: resolve-activity')
            print('priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false')
            print({'foreign':'org.other/.Main', 'absent':'No activity found', 'invalid':'org.example/.Main -f 0',
                   'alias':'org.example/com.vendor.Launcher$Alias'}.get(mode,'org.example/.Main'))
        elif a[:2] == ['am','start']:
            assert a[2:5] == ['-W','--user','current']
            print('Error: Activity not found' if mode == 'missing' else 'Status: ok\nComplete')
        elif a[:2] == ['am','force-stop']:
            assert a[2:] == ['--user','current','org.example']
        elif a[:2] == ['sh','-c']:
            assert a[2].startswith('dumpsys activity activities')
            if mode == 'starting':
                print('topResumedActivity=ActivityRecord{123 u0 org.other/.Old t25}')
                Path('mode').write_text('ready')
            else:
                print('topResumedActivity=ActivityRecord{123 u0 org.example/.Main t25}')
        elif a[0] == 'input':
            if mode == 'old':
                print('Usage: input ...')
            elif len(a) == 1:
                if mode == 'stderrLegacy': sys.stdout = sys.stderr
                print('Usage: input [<source>] [-d DISPLAY_ID] <command> [<arg>...]')
                print('      keyevent [--longpress] <key code number or name>')
                print('      tap <x> <y>')
                if mode not in ('legacyInput','stderrLegacy'): print('      keycombination [-t durationms] <key code>...')
            elif mode in ('legacyInput','stderrLegacy','stderrError'):
                print('Error: Error: Unknown command: keycombination',file=sys.stderr)
            elif mode == 'denied':
                sys.exit('Input denied')
        elif a[0] == 'settings':
            assert a[1:] == ['--user','current','get','secure','default_input_method']
            packages = {'other':'com.other/.AdbKeyboard', 'latest':'com.github.uiautomator2/.AdbKeyboard'}
            print(packages.get(mode,'com.github.uiautomator/.AdbKeyboard'))
        elif a[0:2] == ['am','broadcast']:
            package = 'com.github.uiautomator2' if mode == 'latest' else 'com.github.uiautomator'
            assert a[2:10] == ['--user','current','-p',package,'-a','ADB_KEYBOARD_EDITOR_CODE','--es','code']
            print('Broadcast completed: result=' + ('-10' if mode == 'failure' else '-1'))
        else: sys.exit(99)
        """#.write(to:adb, atomically:true, encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o755], ofItemAtPath:adb.path)
        try mode("ready")
        let client = Client(tools:Tools(adb:adb, scrcpy:dir, assets:dir),serial:"ABC")
        var calls: [(String,[Any])] = []
        var clipboard: Any = NSNull()
        var original = "照片"
        var reject: String?
        var changed = false
        var polls = 0
        let context = MCPService.ActionContext(client:client,check:{
            if changed { throw CancellationError() }
        },call:{ method, params in
            calls.append((method,params))
            if method == reject { return false }
            switch method {
            case "getClipboard": return clipboard
            case "getText": return original
            case "getLastToast": return "已保存"
            case "openNotification","openQuickSettings","pressKey","pressKeyCode","setText": return true
            case "sleep","wakeUp","setOrientation","freezeRotation","clearLastToast","setClipboard","pasteClipboard": return NSNull()
            default: throw Failure("Unexpected RPC \(method)")
            }
        },poll:{ polls += 1 })
        @discardableResult func invoke(_ name: String, _ args: JSON = [:]) async throws -> Any {
            guard let tool = MCPService.deviceTools.first(where:{ $0.name == name }), tool.valid(args) else {
                throw Failure("Unexpected invalid arguments for \(name)")
            }
            return try await MCPService.runDevice(name,args,context)
        }
        func fails(_ name: String, _ args: JSON) async throws {
            do { _ = try await invoke(name,args) } catch is Failure { return }
            throw Failure("Expected \(name) to fail")
        }
        let app = ["package":"org.example"]
        let launch = "am start -W --user current -a android.intent.action.MAIN -c android.intent.category.LAUNCHER"
        try await invoke("app_start", app)
        precondition(commands().last == launch + " -n org.example/org.example.Main")
        try mode("alias")
        try await invoke("app_start", app)
        precondition(commands().last == launch + " -n org.example/com.vendor.Launcher$Alias")
        for invalid in ["foreign","absent","invalid"] {
            try mode(invalid)
            let before = commands().count
            try await fails("app_start",app)
            precondition(commands().count == before + 1 && commands().last?.hasPrefix("cmd package resolve-activity ") == true)
        }
        try mode("legacy")
        try await invoke("app_start", app)
        precondition(commands().last == launch + " -p org.example")
        let beforeExplicit = commands().count
        try await invoke("app_start", ["package":"org.example","activity":".Main$Nested"])
        precondition(commands().count == beforeExplicit + 1 && commands().last == "am start -W --user current -n org.example/org.example.Main$Nested")
        try await invoke("app_stop", app)
        try mode("starting")
        let ready = try await invoke("app_wait", ["package":"org.example","activity":".Main","timeoutMs":3000])
        precondition(ready as? Bool == true && polls == 1 && commands().filter({ $0.hasPrefix("sh -c") }).count == 2)
        let missed = try await invoke("app_wait", ["package":"org.example","activity":"org.example.Other","timeoutMs":0])
        precondition(missed as? Bool == false)
        try mode("missing")
        let beforeMissing = commands().count
        try await fails("app_start",app)
        precondition(commands().count == beforeMissing + 2 && commands().last == launch + " -n org.example/org.example.Main")
        let count = commands().count
        try await fails("app_stop",["package":"bad;command"])
        try await fails("app_start",["package":"org.example","activity":"other/.Main"])
        precondition(commands().count == count)
        print("OK  app start, stop, Activity wait, timeout and rejected targets")

        let empty = try await invoke("get_clipboard")
        precondition(empty is NSNull)
        let value = "备注 '你好'\n🌏"
        clipboard = value
        try await invoke("insert_text",["value":value])
        precondition(calls.suffix(3).map(\.0) == ["setClipboard","getClipboard","pasteClipboard"])
        precondition(calls[calls.count-3].1 as? [String] == ["DroidDeck",value])
        try await fails("insert_text",["value":"denied"])
        precondition(calls.suffix(2).map(\.0) == ["setClipboard","getClipboard"])
        try await invoke("set_clipboard",["value":value])
        try await invoke("paste_clipboard")
        try await invoke("append_text",["value":" 2026"])
        precondition(calls.last?.0 == "setText" && calls.last?.1.last as? String == "照片 2026")
        let field = calls.last?.1.first as? JSON
        precondition(field?["focused"] as? Bool == true && field?["instance"] as? Int == 0)
        try await invoke("set_text",["value":"", "resourceId":"app:id/search", "instance":2])
        precondition((calls.last?.1.first as? JSON)?["instance"] as? Int == 2 && calls.last?.1.last as? String == "")
        try await invoke("set_text",["value":"子项", "className":"Group", "child":["className":"EditText"]])
        precondition((calls.last?.1.first as? JSON)?["instance"] == nil)
        reject = "setText"
        try await fails("set_text",["value":"abc","className":"android.widget.Button"])
        precondition((calls.last?.1.first as? JSON)?["instance"] as? Int == 0)
        reject = nil
        original = "••••"
        try await fails("append_text",["value":"a"])
        precondition(calls.last?.0 == "getText")
        let toast = try await invoke("get_toast",["clear":true])
        precondition(toast as? String == "已保存" && calls.last?.0 == "clearLastToast")
        print("OK  clipboard readback before paste, append text and clear Toast")

        for tool in ["screen_on","screen_off","open_notification","open_quick_settings"] { try await invoke(tool) }
        try await invoke("set_orientation",["orientation":"right"])
        try await invoke("freeze_rotation",["freeze":false])
        precondition(calls.suffix(6).map(\.0) == ["wakeUp","sleep","openNotification","openQuickSettings","setOrientation","freezeRotation"])
        precondition(calls.last?.1.first as? Bool == false)
        reject = "openNotification"
        try await fails("open_notification",[:])
        try await invoke("press",["key":"power"])
        precondition(calls.last?.0 == "pressKey" && calls.last?.1.first as? String == "power")
        let beforeBack = calls.count
        try await invoke("press",["key":"back"])
        precondition(calls.count == beforeBack + 1 && calls.last?.0 == "pressKeyCode" && calls.last?.1 as? [Int] == [4])
        reject = "pressKeyCode"
        try await fails("press",["key":"back"])
        precondition(calls.count == beforeBack + 2)
        reject = nil
        try await invoke("press_keycode",["keyCode":31,"metaState":4096])
        precondition(calls.last?.0 == "pressKeyCode" && calls.last?.1 as? [Int] == [31,4096])
        try await invoke("press",["key":"volume_down","longPress":true])
        precondition(commands().last == "input keyevent --longpress 25")
        let beforeChords = calls.count
        try await invoke("key_combination",["keyCodes":[113,29],"durationMs":150])
        precondition(commands().suffix(2) == ["input","input keycombination -t 150 113 29"])
        try await fails("press_keycode",["keyCode":8,"metaState":2,"longPress":true])
        try await fails("key_combination",["keyCodes":[31,31]])
        try mode("old")
        try await fails("key_combination",["keyCodes":[113,29]])
        try mode("denied")
        try await fails("key_combination",["keyCodes":[113,29]])
        precondition(commands().suffix(2) == ["input","input keycombination 113 29"] && calls.count == beforeChords)
        print("OK  orientation, screen, notification, key codes, long press and chords")

        try mode("legacyInput")
        let beforeLegacy = commands().count
        let shortcut = try await invoke("key_combination",["keyCodes":[113,29]]) as! JSON
        precondition(shortcut["backend"] as? String == "pressKeyCode" && shortcut["metaState"] as? Int == 0x3000)
        precondition(calls.last?.0 == "pressKeyCode" && calls.last?.1 as? [Int] == [29,0x3000])
        try await invoke("key_combination",["keyCodes":[114,59,58,117,31],"durationMs":0])
        precondition(calls.last?.1 as? [Int] == [31,0x35063])
        try await fails("key_combination",["keyCodes":[113,29],"durationMs":110])
        for unsupported in [[113,114],[29,113],[29,30],[113,29,30],[78,29],[113,78]] {
            try await fails("key_combination",["keyCodes":unsupported])
        }
        precondition(calls.count == beforeChords + 2)
        reject = "pressKeyCode"
        try await fails("key_combination",["keyCodes":[113,29]])
        reject = nil
        precondition(calls.count == beforeChords + 3)
        precondition(commands().dropFirst(beforeLegacy).allSatisfy { $0 == "input" })
        print("OK  legacy shortcuts use one key plus meta state, reject holds and never replay")

        try mode("stderrLegacy")
        let previousKeys = calls.count
        let android9 = try await invoke("key_combination",["keyCodes":[113,29]]) as! JSON
        precondition(android9["backend"] as? String == "pressKeyCode")
        precondition(calls.last?.1 as? [Int] == [29,0x3000] && commands().last == "input")
        try await fails("key_combination",["keyCodes":[113,29],"durationMs":120])
        try mode("stderrError")
        try await fails("key_combination",["keyCodes":[113,29]])
        precondition(commands().suffix(2) == ["input","input keycombination 113 29"])
        precondition(calls.count == previousKeys + 1)
        print("OK  Android 9 stderr-only help and exit-zero input errors without replay")

        try mode("other")
        try await fails("editor_action",["action":"done"])
        precondition(commands().last?.hasPrefix("settings ") == true)
        try mode("ready")
        try await invoke("editor_action",["action":"search"])
        precondition(commands().last?.hasSuffix("code 3") == true)
        try mode("latest")
        try await invoke("editor_action",["action":"done"])
        precondition(commands().last?.hasSuffix("code 6") == true)
        try mode("failure")
        try await fails("editor_action",["action":"next"])
        precondition(commands().filter({ $0.hasPrefix("am broadcast") }).count == 3)
        changed = true
        let previous = commands()
        do { try await invoke("app_stop",app); fatalError("switched device") } catch is CancellationError {}
        precondition(commands() == previous)
        print("PASS  IME selection, explicit broadcast, failed acknowledgement without replay and device change")
    }
}
