import Foundation
import AVFoundation

@main struct MediaCheck {
    @MainActor static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data(("FAIL  " + error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
    @MainActor static func run() async throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let real = CommandLine.arguments[2] == "device"
        let app = URL(fileURLWithPath:"dist/DroidDeck.app/Contents",isDirectory:true)
        let bin = real ? app.appendingPathComponent("Helpers") : root
        let tools = Tools(adb:bin.appendingPathComponent("adb"),scrcpy:bin.appendingPathComponent("scrcpy"),assets:app.appendingPathComponent("Resources/scrcpy"))
        let store = Store(tools:tools)
        let devices = Device.parse(String(decoding:try await tools.run(["devices","-l"]),as:UTF8.self)).filter(\.ready)
        let serial = ProcessInfo.processInfo.environment["ANDROID_SERIAL"]
        let matches = devices.filter { !real || serial == nil || $0.id == serial }
        guard matches.count == 1, let device = matches.first else {
            throw Failure("请连接并授权一台设备，多台设备时用 ANDROID_SERIAL 指定目标。")
        }
        store.devices = [device]
        store.selected = device.id
        store.folder = root.appendingPathComponent("media").path
        print("OK  \(real ? "Android" : "fixture") connected")
        let shell = try await store.client.adbShell("printf '%s' 'DroidDeck 中文' | cat; printf 'err' >&2; exit 7")
        guard shell.stdout == "DroidDeck 中文", shell.stderr == "err", shell.exitCode == 7 else {
            throw Failure("ADB Shell 管道、错误输出或退出码未按预期返回。")
        }
        print("OK  Android shell quoting, pipeline and exit status")
        if real {
            let info = try await store.client.info()
            print("OK  Android \(info.release), API \(info.sdk)")
            if let active = try await store.client.activity() {
                print("OK  foreground Activity")
                do {
                    let files = try await store.client.list(Path(package:active.package))
                    print("OK  run-as, \(files.count) entries")
                } catch {
                    print("SKIP  run-as, 未读取私有文件，需可调试包")
                }
            } else { print("SKIP  no foreground Activity") }
            let props = try await store.client.properties()
            guard !props.isEmpty else { throw Failure("没有读到系统属性") }
            print("OK  getprop, \(props.count) keys")
        }
        store.screenshot()
        while store.busy { try await Task.sleep(for:.milliseconds(100)) }
        guard store.media.contains(where:{$0.pathExtension == "png"}) else { throw Failure(store.error ?? "PNG 未保存") }
        print("OK  PNG saved")
        store.toggle(true)
        guard let process = store.recorder else { throw Failure(store.error ?? "录屏未启动") }
        try await Task.sleep(for:.seconds(real ? 6 : 1))
        if process.isRunning { store.toggle(true) }
        for _ in 0..<120 {
            if store.recorder == nil { break }
            try await Task.sleep(for:.milliseconds(100))
        }
        guard store.recorder == nil, store.error == nil, let file = store.media.first(where:{$0.pathExtension == "mp4"}) else {
            throw Failure(store.error ?? "录屏无法正常结束")
        }
        let duration = try await AVURLAsset(url:file).load(.duration)
        print("OK  MP4 saved, \(duration.seconds) s")
        if !real {
            store.toggle(false)
            guard store.mirror != nil else { throw Failure(store.error ?? "投屏未启动") }
            try await Task.sleep(for:.milliseconds(500))
            store.toggle(false)
            for _ in 0..<90 {
                if store.mirror == nil { break }
                try await Task.sleep(for:.milliseconds(100))
            }
            guard store.mirror == nil && store.error == nil else { throw Failure(store.error ?? "投屏无法结束") }
            print("OK  mirror lifecycle")
        }
        print("PASS  Media checks")
    }
}
