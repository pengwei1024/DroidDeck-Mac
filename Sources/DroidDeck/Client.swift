import Foundation

struct Tools {
    let adb: URL, scrcpy: URL, assets: URL
    static var bundled: Tools {
        let root = Bundle.main.bundleURL.appendingPathComponent("Contents")
        return Tools(adb: root.appendingPathComponent("Helpers/adb"),
                     scrcpy: root.appendingPathComponent("Helpers/scrcpy"),
                     assets: root.appendingPathComponent("Resources/scrcpy"))
    }
    var environment: [String:String] {
        var env = ProcessInfo.processInfo.environment
        env["ADB"] = adb.path
        env["SCRCPY_SERVER_PATH"] = assets.appendingPathComponent("scrcpy-server").path
        env["SCRCPY_ICON_DIR"] = assets.path
        return env
    }
    func run(_ args: [String], timeout: Double = 15, output: URL? = nil, input: Data? = nil) async throws -> Data {
        try await Runner.run(adb, args, timeout: timeout, output: output, input: input)
    }
}

enum Runner {
    static func run(_ executable: URL, _ args: [String], timeout: Double, output: URL? = nil, input: Data? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    let p = Process(), stdout = Pipe(), stderr = Pipe(), stdin = Pipe()
                    p.executableURL = executable
                    p.arguments = args
                    p.standardError = stderr
                    p.standardInput = stdin
                    var file: FileHandle?
                    if let output {
                        try Data().write(to: output, options: .withoutOverwriting)
                        file = try FileHandle(forWritingTo: output)
                        p.standardOutput = file
                    } else { p.standardOutput = stdout }
                    defer { try? file?.close() }
                    let terminated = DispatchSemaphore(value: 0)
                    p.terminationHandler = { _ in terminated.signal() }
                    try p.run()
                    if let input { try? stdin.fileHandleForWriting.write(contentsOf: input) }
                    try? stdin.fileHandleForWriting.close()
                    // Drain both pipes while the process runs. Large dumps must not block ADB.
                    let group = DispatchGroup()
                    let out = Buffer(), err = Buffer()
                    if file == nil { out.drain(stdout, group) }
                    err.drain(stderr, group)
                    if terminated.wait(timeout: .now() + timeout) == .timedOut {
                        if p.isRunning { p.terminate() }
                        if terminated.wait(timeout: .now()+1) == .timedOut && p.isRunning { kill(p.processIdentifier, SIGKILL) }
                        throw Failure("操作超时，请检查设备连接后重试。")
                    }
                    guard group.wait(timeout: .now() + 5) == .success else { throw Failure("ADB 输出超时。") }
                    let msg = String(decoding: err.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard p.terminationStatus == 0 else {
                        let detail = msg.isEmpty ? String(decoding: out.data.prefix(600), as: UTF8.self) : String(msg.suffix(600))
                        if detail.contains("not debuggable") { throw Failure("该应用不允许 run-as，请使用 debuggable 的调试包。") }
                        if detail.contains("unauthorized") { throw Failure("请解锁设备并允许这台 Mac 进行 USB 调试。") }
                        throw Failure(detail.isEmpty ? "ADB 执行失败（\(p.terminationStatus)）" : detail)
                    }
                    try file?.synchronize()
                    return out.data
                })
            }
        }
    }
    private final class Buffer: @unchecked Sendable {
        var data = Data()
        func drain(_ pipe: Pipe, _ group: DispatchGroup) {
            DispatchQueue.global().async(group: group) { self.data = pipe.fileHandleForReading.readDataToEndOfFile() }
        }
    }
}

struct Client {
    let tools: Tools
    let serial: String
    static func quoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    func shell(_ argv: [String], timeout: Double = 20, output: URL? = nil) async throws -> Data {
        guard !serial.isEmpty, !argv.contains(where: { $0.contains("\0") }) else { throw Failure("无效的设备或参数。") }
        let command = argv.map(Self.quoted).joined(separator: " ")
        return try await tools.run(["-s",serial,"shell","-T",command], timeout: timeout, output: output)
    }
    @discardableResult func text(_ argv: [String]) async throws -> String {
        String(decoding: try await shell(argv), as: UTF8.self).trimmingCharacters(in: .newlines)
    }
    func activity() async throws -> Activity? {
        let raw = try await text(["sh","-c","dumpsys activity activities | grep -E 'topResumedActivity|mResumedActivity|ResumedActivity' || true"])
        if let active = Activity.parse(raw) { return active }
        return Activity.parse(try await text(["sh","-c","dumpsys window | grep -E 'mCurrentFocus|mFocusedApp' || true"]))
    }
    func info() async throws -> Info {
        try await Info(text(["sh","-c","getprop ro.build.version.release; getprop ro.build.version.sdk; getprop ro.product.manufacturer; wm size; dumpsys battery"]))
    }
    func properties() async throws -> [Property] { Property.parse(try await text(["getprop"])) }
    func set(_ key: String, value: String) async throws {
        guard Self.writable(key, value) else { throw Failure("属性名或值无效，ro.* 为只读属性。") }
        let reply = try await text(["setprop",key,value])
        guard reply.isEmpty, try await text(["getprop",key]) == value else { throw Failure(reply.isEmpty ? "属性未生效，请检查系统权限。" : reply) }
    }
    static func writable(_ key: String, _ value: String) -> Bool {
        !key.hasPrefix("ro.") && !key.hasPrefix("ctl.") && key.range(of: #"^[a-zA-Z0-9_][a-zA-Z0-9_-]*(\.[a-zA-Z0-9_-]+)*$"#, options: .regularExpression) != nil && !value.contains("\0") && !value.contains("\n")
    }
    func list(_ path: Path) async throws -> [Entry] {
        try await Entry.parse(shell(path.command(), timeout: 90))
    }
    func export(_ path: Path, _ entry: Entry, to url: URL) async throws {
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: temp) }
        _ = try await shell(path.command(entry), timeout: 1800, output: temp)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
        } else {
            try FileManager.default.moveItem(at: temp, to: url)
        }
    }
}
