import SwiftUI
import AVFoundation

enum Page: String, CaseIterable, Identifiable {
    case home = "设备概览", media = "截图与录屏", apps = "应用管理", files = "文件管理", props = "系统属性", logs = "设备日志"
    case mcp = "MCP 能力", settings = "偏好设置"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .home: return "square.grid.2x2"
        case .media: return "photo.on.rectangle"
        case .apps: return "square.stack.3d.up"
        case .files: return "folder"
        case .props: return "slider.horizontal.3"
        case .logs: return "terminal"
        case .mcp: return "list.bullet.rectangle"
        case .settings: return "gearshape"
        }
    }
}

struct Notice: Identifiable {
    var id = UUID()
    var message: String
    var file: URL?
}

@MainActor
final class Store: ObservableObject {
    let tools: Tools
    let mcp: MCPService
    init(tools: Tools = .bundled, mcp: MCPService? = nil) {
        self.tools = tools
        self.mcp = mcp ?? MCPService()
    }
    @Published var page: Page = .home
    @Published var devices: [Device] = []
    @Published var selected = ""
    @Published var info = Info()
    @Published var activity: Activity?
    @Published var error: String?
    @Published var connectionError: String?
    @Published var scanning = false
    @Published var querying = false
    @Published var showConnect = false
    @Published private(set) var wirelessAddress: WirelessEndpoint?
    @Published private(set) var readingAddress = false
    private(set) var lastWirelessAddress: WirelessEndpoint?
    private var addressTask: Task<Void,Never>?
    @Published var showGuide = false
    @Published var notice: Notice?
    @Published var operation: String?
    private var exportTask: Task<Void,Never>?
    var exportingAPK: Bool { exportTask != nil }
    @Published var files = FileBrowser()
    @Published var following = true
    @Published var media: [URL] = []
    @Published var mirror: Process?
    @Published var recorder: Process?
    @Published var recordingSince: Date?
    @Published var finishing = false
    @Published var closingMirror = false
    @Published var folder = UserDefaults.standard.string(forKey:"folder") ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/DroidDeck").path {
        didSet { UserDefaults.standard.set(folder, forKey:"folder"); loadMedia() }
    }
    private var currentVideo: URL?
    private var generation = UUID()
    private var monitor: Task<Void,Never>?
    var device: Device? { devices.first { $0.id == selected } }
    var ready: Bool { device?.ready == true }
    var canReadAddress: Bool { ready && !selected.hasPrefix("emulator-") }
    var client: Client { Client(tools: tools, serial: selected) }
    var busy: Bool { operation != nil }
    var locked: Bool { recorder != nil || mirror != nil || busy }
    var directory: URL { URL(fileURLWithPath: folder, isDirectory: true) }

    func start() {
        guard monitor == nil else { return }
        mcp.start(store: self)
        loadMedia()
        monitor = Task {
            var tick = 0
            while !Task.isCancelled {
                if tick % 2 == 0 { await scan() }
                if ready && page == .home {
                    if following { await foreground() }
                    if tick % 20 == 19 { await details() }
                }
                try? await Task.sleep(for:.seconds(connectionError == nil ? 1.6 : 8))
                tick += 1
            }
        }
    }
    func scan(manual: Bool = false) async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        do {
            let found = Device.parse(String(decoding: try await tools.run(["devices","-l"], timeout: 9), as: UTF8.self))
            connectionError = nil
            let old = device
            if found != devices { devices = found }
            let next = device?.id ?? (locked ? selected : (found.first(where: \.ready) ?? found.first)?.id ?? "")
            if old != device || selected != next { change(next) }
            else if manual && ready { await details(); await foreground() }
            if manual && found.isEmpty { toast("未检测到设备，请检查 USB 调试或无线连接") }
        } catch {
            connectionError = error.localizedDescription
            if !devices.isEmpty { devices = []; change(locked ? selected : "") }
            if manual { self.error = "ADB 连接失败\n\(error.localizedDescription)" }
        }
    }
    func change(_ id: String) {
        mcp.deviceChanged()
        exportTask?.cancel()
        addressTask?.cancel()
        readingAddress = false
        wirelessAddress = nil
        selected = id
        generation = UUID()
        info = Info(); activity = nil; querying = false
        files.invalidate()
        files = FileBrowser()
        if ready {
            refreshAddress()
            Task { await details(); await foreground() }
        }
    }
    func refreshAddress() {
        guard canReadAddress, !readingAddress else { return }
        let request = generation, phone = client
        readingAddress = true
        addressTask = Task { [weak self] in
            let address = try? await phone.wirelessEndpoint()
            guard !Task.isCancelled, let self, self.generation == request, self.selected == phone.serial else { return }
            if let address { self.lastWirelessAddress = address }
            self.wirelessAddress = address
            self.readingAddress = false
        }
    }
    func details() async {
        let request = generation
        guard ready, let result = try? await client.info(), request == generation else { return }
        info = result
    }
    func foreground(manual: Bool = false) async {
        guard ready, !querying else { return }
        let request = generation
        querying = true
        defer { if generation == request { querying = false } }
        do {
            let result = try await client.activity()
            guard generation == request else { return }
            if activity != result { activity = result }
            if result == nil && manual { error = "未识别到前台 Activity，请解锁设备并打开应用。" }
        } catch {
            if generation == request { activity = nil; if manual { self.error = error.localizedDescription } }
        }
    }
    func perform(_ title: String, _ work: @escaping (Client) async throws -> Void) {
        guard !busy && ready else { return }
        operation = title
        let active = client
        Task {
            defer { operation = nil }
            do { try await work(active) } catch { self.error = error.localizedDescription }
        }
    }
    func exportPackage(_ name: String, chooseDestination: @escaping (APKExport) -> URL?) {
        guard ready, !busy else { return }
        let request = generation, phone = client
        operation = "正在读取安装包"
        exportTask = Task {
            defer { exportTask = nil; operation = nil }
            do {
                let plan = try await phone.apkExport(name)
                try Task.checkCancellation()
                guard let file = chooseDestination(plan) else { return }
                try Task.checkCancellation()
                operation = "正在导出安装包"
                try await phone.exportAPK(plan, to:file) { done,total in
                    Task { @MainActor [weak self] in
                        guard let self, request == self.generation, self.exportingAPK, total > 1 else { return }
                        self.operation = done == total ? "正在打包 ZIP" : "正在导出安装包 \(done)/\(total)"
                    }
                }
                toast("已导出 \(file.lastPathComponent)", file:file)
            } catch is CancellationError {
                toast("已取消导出安装包")
            } catch { self.error = error.localizedDescription }
        }
    }
    func cancelAPKExport() { exportTask?.cancel() }
    func openFiles(_ name: String) { files.setPrivate(name); page = .files }
    func toast(_ message: String, file: URL? = nil) {
        let msg = Notice(message: message, file: file)
        notice = msg
        Task {
            try? await Task.sleep(for: .seconds(file == nil ? 2 : 5))
            if notice?.id == msg.id { notice = nil }
        }
    }
    func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        toast("已复制到剪贴板")
    }
    func key(_ code: String) {
        perform("发送按键") { c in
            try await c.text(["input","keyevent","KEYCODE_" + code])
            try? await Task.sleep(for:.milliseconds(250))
            await self.foreground()
        }
    }
    func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.prompt = "选择文件夹"
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
    func showFolder() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(directory)
        } catch { self.error = error.localizedDescription }
    }
    func loadMedia() {
        let dir = directory
        let result = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys:nil, options:.skipsHiddenFiles)) ?? []
        media = result.filter { $0.lastPathComponent.hasPrefix("DroidDeck-") && ["png","mp4"].contains($0.pathExtension) && $0 != currentVideo }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
    func destination(_ ext: String) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories:true)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX"); fmt.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return directory.appendingPathComponent("DroidDeck-\(fmt.string(from: Date())).\(ext)")
    }
    func screenshot() {
        perform("正在截图") { c in
            let url = try self.destination("png")
            let png = try await c.shell(["screencap","-p"])
            guard png.starts(with:[137,80,78,71,13,10,26,10]), NSImage(data:png) != nil else { throw Failure("设备未返回有效截图。") }
            try png.write(to:url, options:.withoutOverwriting)
            self.loadMedia()
            self.toast("截图已保存", file:url)
        }
    }
    func toggle(_ record: Bool) {
        if let process = record ? recorder : mirror {
            if record { finishing = true } else { closingMirror = true }
            Self.stop(process)
            return
        }
        guard ready else { return }
        do {
            let output = record ? try destination("mp4") : nil
            let process = Process()
            var args = ["--serial=" + selected, "--no-clipboard-autosync"]
            let defaults = UserDefaults.standard
            if let limit = defaults.object(forKey:"maxSize") as? Int, limit > 0 { args.append("--max-size=\(limit)") }
            if let output {
                args += ["--record=" + output.path, "--no-playback", "--no-control", "--no-window"]
                if !defaults.bool(forKey:"sound") { args.append("--no-audio") }
            } else {
                args += ["--window-title=DroidDeck · " + (device?.model ?? selected), "--no-audio"]
                if defaults.bool(forKey:"awake") { args.append("--stay-awake") }
            }
            process.executableURL = tools.scrcpy
            process.environment = tools.environment
            process.arguments = args
            process.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardOutput = pipe; process.standardError = pipe
            try process.run()
            if record { recorder = process; recordingSince = Date(); currentVideo = output }
            else { mirror = process }
            DispatchQueue.global().async {
                let log = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                let tail = String(decoding: log.suffix(700), as:UTF8.self)
                Task { @MainActor in await self.ended(process, output, tail) }
            }
        } catch { self.error = error.localizedDescription }
    }
    static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.interrupt()
        DispatchQueue.global().asyncAfter(deadline:.now()+6) {
            if process.isRunning { process.terminate() }
        }
    }
    func ended(_ p: Process, _ url: URL?, _ detail: String) async {
        if let url {
            finishing = true
            let asset = AVURLAsset(url:url)
            let tracks = try? await asset.loadTracks(withMediaType:.video)
            let duration = try? await asset.load(.duration)
            currentVideo = nil; recordingSince = nil; recorder = nil; finishing = false
            loadMedia()
            if tracks?.isEmpty == false, (duration?.seconds ?? 0) > 0 {
                toast(p.terminationStatus == 0 ? "录屏已保存" : "录屏提前结束，已保留视频", file:url)
            } else {
                error = "没有收到可播放的录屏。请检查设备连接和编码支持。\n" + detail
            }
        } else {
            if !closingMirror && p.terminationStatus != 0 { error = "投屏已中断\n" + detail }
            closingMirror = false; mirror = nil
        }
    }
    func shutdown() {
        monitor?.cancel()
        exportTask?.cancel()
        addressTask?.cancel()
        monitor = nil
        mcp.stop()
        files.invalidate()
        for p in [recorder,mirror].compactMap({$0}) where p.isRunning { Self.stop(p) }
    }
}
