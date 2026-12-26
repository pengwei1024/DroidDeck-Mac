import Foundation
import Combine

/// All device actions are bound to DroidDeck's selection. A client can additionally
/// pin a serial to ensure it never follows an unexpected device change.
@MainActor
final class MCPService: ObservableObject {
    static let defaultPort: UInt16 = 17890
    static let appVersion = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.1"
    private let transport = MCPTransport()
    private let automation: Uiautomator
    let multiTouch: MultiTouchDriving
    let heldTouch = HeldTouch()
    let watchers = MCPWatchers()
    @Published private(set) var watcherCount = 0
    private var monitorTask: Task<Void, Never>?
    private var polling = false
    private weak var store: Store?
    private var session = UUID()
    private var deviceGeneration = UUID()
    @Published private(set) var grants: [ADBPermission: AccessRequest] = [:]
    private var runningADB: (permission: ADBPermission, task: Task<Object,Error>)?
    var isRunningADB: Bool { runningADB != nil }
    @Published private(set) var port: UInt16?
    @Published private(set) var failure: String?
    @Published private(set) var starting = false
    @Published private(set) var activeTool: String?
    var isTouching: Bool { multiTouch.isRunning || heldTouch.isRunning }
    var endpoint: String? { port.map { "http://127.0.0.1:\($0)/mcp" } }
    var status: String {
        if starting { return "启动中" }
        if failure != nil { return "启动失败" }
        if let activeTool { return activeTool }
        if watcherCount > 0 { return "监听中 · \(watcherCount)" }
        return port == nil ? "已暂停" : "运行中"
    }

    init(multiTouch: MultiTouchDriving? = nil) {
        self.multiTouch = multiTouch ?? MultiTouch()
        self.automation = Uiautomator { [heldTouch] in heldTouch.isRunning }
    }

    func start(store: Store, port requestedPort: UInt16? = nil) {
        guard port == nil, !starting else { return }
        self.store = store
        let saved = UInt16(exactly: UserDefaults.standard.integer(forKey:"mcpPort")) ?? 0
        let requested = requestedPort ?? (saved >= 1024 ? saved : Self.defaultPort)
        let token = UUID()
        session = token
        starting = true
        failure = nil
        do {
            try transport.start(port: requested, state: { [weak self] result in
                guard let self, self.session == token else { return }
                self.starting = false
                switch result {
                case .success(let actual): self.port = actual
                case .failure(let error): self.failed(requested, error)
                }
            }, handle: { [weak self] body in
                guard let self, self.session == token else { return nil }
                return await self.handle(body)
            })
        } catch { failed(requested, error) }
    }

    private func failed(_ port: UInt16, _ error: Error) {
        stop()
        failure = "无法监听端口 \(port)。\(error.localizedDescription)"
    }

    func deviceChanged() {
        deviceGeneration = UUID()
        grants.removeAll()
        runningADB?.task.cancel()
        stopWatchers()
        multiTouch.stop()
        heldTouch.release { [automation] in automation.stop() }
    }

    func stop() {
        session = UUID()
        transport.stop()
        deviceChanged()
        starting = false
        port = nil
        failure = nil
    }

    typealias Object = [String: Any]

    // Confirmations are local to the app, bound to one connection and never persisted.
    struct AccessRequest: Equatable {
        let permission: ADBPermission
        let device: Device
        fileprivate let generation: UUID
    }

    func accessRequest(_ permission: ADBPermission) -> AccessRequest? {
        guard port != nil, let device = store?.device, device.ready else { return nil }
        return AccessRequest(permission:permission, device:device, generation:deviceGeneration)
    }

    func grant(_ request: AccessRequest) {
        guard request == accessRequest(request.permission) else { return }
        grants[request.permission] = request
    }

    func revoke(_ permission: ADBPermission) {
        grants[permission] = nil
        if runningADB?.permission == permission { runningADB?.task.cancel() }
    }

    private func handle(_ body: Data) async -> Data? {
        var id: Any = NSNull()
        func response(_ key: String, _ payload: Object) -> Data? {
            try? JSONSerialization.data(withJSONObject: ["jsonrpc":"2.0", "id":id, key:payload] as Object)
        }
        func error(_ code: Int, _ message: String) -> Data? {
            response("error", ["code":code, "message":message])
        }
        let json: Any
        do { json = try JSONSerialization.jsonObject(with:body, options:.fragmentsAllowed) }
        catch { return response("error", ["code":-32700,"message":"Parse error"]) }
        guard let request = json as? Object, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return error(-32600,"Invalid request") }
        // Never turn a JSON-RPC notification into a device command.
        guard let requestID = request["id"] else { return nil }
        guard requestID is String || Self.integer(requestID) != nil else { return error(-32600,"Invalid request id") }
        id = requestID
        guard let params = (request["params"] ?? Object()) as? Object else { return error(-32602,"Invalid params") }
        switch method {
        case "initialize":
            guard let version = params["protocolVersion"] as? String else { return error(-32602,"Missing protocolVersion") }
            let versions = MCPTransport.supportedVersions
            return response("result", [
                "protocolVersion": versions.contains(version) ? version : versions[0],
                "capabilities": ["tools":["listChanged":false]],
                "serverInfo": ["name":"droiddeck-uiautomator2","version":Self.appVersion],
                "instructions":"Use list_devices first. Only the device selected in DroidDeck can be controlled. Pass its serial to pin the target."
            ])
        case "ping": return response("result", [:])
        case "tools/list": return response("result", ["tools":Self.tools.map(\.schema)])
        case "tools/call":
            guard let name = params["name"] as? String, let tool = Self.tools.first(where:{ $0.name == name }),
                  let arguments = (params["arguments"] ?? Object()) as? Object, tool.valid(arguments)
            else { return error(-32602,"Unknown tool or invalid arguments. See tools/list.") }
            do {
                return response("result", try await invoke(tool, arguments))
            } catch {
                return response("result", ["content":[["type":"text","text":error.localizedDescription]], "isError":true])
            }
        default: return error(-32601, "Method not found")
        }
    }

    static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n as? Int
    }

    enum ToolGroup { case core, element, touch, device, watcher, adb(ADBPermission) }

    struct Tool {
        var group = ToolGroup.core
        let validate: @MainActor (Object) -> Bool
        let name: String, description: String
        let fields: [String:Object], required: [String]
        let readOnly: Bool
        init(_ name: String, _ description: String, _ fields: [String:Object] = [:], required: [String] = [],
             readOnly: Bool = false, validate: @escaping @MainActor (Object) -> Bool = { _ in true }) {
            self.validate = validate
            self.name = name
            self.description = description
            self.required = required
            self.readOnly = readOnly
            var properties = fields
            if name != "list_devices" { properties["serial"] = ["type":"string","description":"Must match the selected device if specified."] }
            self.fields = properties
        }
        var inputSchema: Object {
            ["type":"object","properties":fields,"required":required,"additionalProperties":false]
        }
        var schema: Object {
            var hints = ["readOnlyHint":readOnly]
            if case .adb(.shell) = group { hints["destructiveHint"] = true }
            return ["name":name, "description":description, "annotations":hints, "inputSchema":inputSchema]
        }
        @MainActor func valid(_ args: Object) -> Bool { valid(args, against: inputSchema) && validate(args) }

        @MainActor private func valid(_ value: Any, against field: Object, key: String? = nil) -> Bool {
            switch field["type"] as? String {
            case "object":
                guard let args = value as? Object, let fields = field["properties"] as? [String:Object],
                      (field["required"] as? [String] ?? []).allSatisfy({ args[$0] != nil }) else { return false }
                return args.allSatisfy { key, child in
                    guard let property = fields[key] else { return false }
                    return valid(child, against: property, key: key)
                }
            case "array":
                guard let items = value as? [Any], let item = field["items"] as? Object,
                      let min = field["minItems"] as? Int, let max = field["maxItems"] as? Int,
                      (min...max).contains(items.count) else { return false }
                return items.allSatisfy { valid($0, against: item) }
            case "integer":
                guard let n = MCPService.integer(value) else { return false }
                return n >= (field["minimum"] as? Int ?? 0) && n <= (field["maximum"] as? Int ?? 65535)
            case "number":
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return false }
                return n.doubleValue >= ((field["minimum"] as? NSNumber)?.doubleValue ?? 0)
                    && n.doubleValue <= ((field["maximum"] as? NSNumber)?.doubleValue ?? 65535)
            case "boolean":
                guard let n = value as? NSNumber else { return false }
                return CFGetTypeID(n) == CFBooleanGetTypeID()
            case "string":
                guard let text = value as? String, text.utf8.count <= 16384, !text.contains("\0"),
                      key == "value" || !text.isEmpty else { return false }
                if let limit = field["maxLength"] as? Int, text.unicodeScalars.count > limit { return false }
                if let min = field["minLength"] as? Int, text.unicodeScalars.count < min { return false }
                return (field["enum"] as? [String])?.contains(text) ?? true
            default: return false
            }
        }
    }

    static let tools: [Tool] = {
        let core = [
            Tool("list_devices","List ADB devices and the current selection.",readOnly:true),
            Tool("device_info","Read UIAutomator2 device info including display dimensions.",readOnly:true),
            Tool("current_app","Get the foreground package and activity.",readOnly:true),
            Tool("screenshot","Capture the screen as a PNG image.",readOnly:true),
            Tool("dump_hierarchy","Read the current UI hierarchy as XML.",["compressed":["type":"boolean"]],readOnly:true),
        ]
        let groups: [(ToolGroup, [Tool])] = [
            (.core, core), (.element, elementTools), (.touch, touchTools),
            (.device, deviceTools), (.watcher, watcherTools), (.adb(.shell), [shellTool])
        ]
        return groups.flatMap { group, tools in tools.map { tool in
            var entry = tool
            entry.group = group
            return entry
        }}
    }()

    /// Pin a sequence of RPCs to the selection that started it. A switch during
    /// a lookup must prevent a later click, even if the same serial reconnects.
    @MainActor
    struct ActionContext {
        let client: Client
        private let verify: () throws -> Void
        private let call: (String, [Any]) async throws -> Any
        private let poll: (() async throws -> Void)?
        var monitoring: Bool { poll != nil }

        init(client: Client, check: @escaping () throws -> Void, call: @escaping (String, [Any]) async throws -> Any,
             poll: (() async throws -> Void)? = nil) {
            self.client = client
            self.verify = check
            self.call = call
            self.poll = poll
        }

        func check() throws {
            try Task.checkCancellation()
            try verify()
        }

        func rpc(_ method: String, _ params: [Any] = []) async throws -> Any {
            try check()
            let result = try await call(method, params)
            try check()
            return result
        }

        func pollWatchers() async throws {
            try check()
            try await poll?()
            try check()
        }
    }

    private func context(_ client: Client, generation: UUID, monitor: Bool) -> ActionContext {
        var poll: (() async throws -> Void)?
        if monitor && watcherCount > 0 {
            poll = { [weak self] in await self?.pollWatchers(client, generation: generation) }
        }
        return ActionContext(client: client, check: { [weak self] in
            guard let self, self.deviceGeneration == generation, self.store?.selected == client.serial,
                  self.store?.ready == true else { throw Failure("目标设备已更改。") }
        }, call: { [automation] method, params in
            try await automation.call(client, method: method, params: params)
        }, poll: poll)
    }

    func stopWatchers() {
        monitorTask?.cancel()
        monitorTask = nil
        watchers.reset()
        watcherCount = 0
    }

    private func scheduleWatchers(_ client: Client, generation: UUID) {
        watcherCount = watchers.activeCount
        guard watcherCount > 0, monitorTask == nil else { return }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.deviceGeneration == generation else { return }
                if self.activeTool == nil { await self.pollWatchers(client, generation: generation) }
                guard !Task.isCancelled, self.deviceGeneration == generation else { return }
                if self.watcherCount == 0 { self.monitorTask = nil; return }
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            }
        }
    }

    private func pollWatchers(_ client: Client, generation: UUID) async {
        guard !polling, !isTouching, watcherCount > 0, deviceGeneration == generation else { return }
        polling = true
        defer { polling = false }
        await watchers.poll(context(client, generation: generation, monitor: false))
        watcherCount = watchers.activeCount
    }

    private static func content(_ value: Any, isError: Bool = false) throws -> Object {
        let text: String
        if let string = value as? String { text = string }
        else {
            let data = try JSONSerialization.data(withJSONObject:value, options:[.fragmentsAllowed,.sortedKeys])
            text = String(decoding:data, as:UTF8.self)
        }
        return ["content":[["type":"text","text":text]],"isError":isError]
    }

    private func withAccess(_ permission: ADBPermission, _ ctx: ActionContext,
                            run: @escaping @MainActor () async throws -> Object) async throws -> Object {
        guard let grant = grants[permission], grant == accessRequest(permission) else {
            throw Failure("请先在 DroidDeck「偏好设置」中为当前设备开启「\(permission.rawValue)」。")
        }
        // Include the wait in the cancellable task. A re-grant must not revive a queued call.
        let task = Task { try await run() }
        runningADB = (permission, task)
        defer { runningADB = nil }
        do {
            let reply = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            try ctx.check()
            guard !task.isCancelled, grant == grants[permission] else { throw CancellationError() }
            return reply
        } catch is CancellationError {
            throw Failure("ADB 请求已取消。已发到设备的操作可能仍然生效，请先检查结果。")
        }
    }

    private func invoke(_ tool: Tool, _ args: Object) async throws -> Object {
        let name = tool.name
        guard let store else { throw Failure("DroidDeck 已退出。") }
        if name == "list_devices" {
            return try Self.content(store.devices.map {
                ["serial":$0.id,"model":$0.model,"state":$0.state,"selected":$0.id == store.selected] as Object
            })
        }
        guard store.ready else { throw Failure("请先在 DroidDeck 中连接并选择已授权的设备。") }
        let client = store.client, generation = deviceGeneration
        if let serial = args["serial"] as? String, serial != client.serial {
            throw Failure("设备与 DroidDeck 当前选择不一致，请重新确认目标设备。")
        }
        // Allow inspection and revocation even while a foreground wait is running.
        if name == "list_watchers" { return try Self.content(watchers.list()) }
        if name == "stop_watcher" {
            let stopped = watchers.stop(args["id"] as? String)
            watcherCount = watchers.activeCount
            return try Self.content(stopped)
        }
        guard !heldTouch.isRunning || ["touch_move","touch_up","screenshot"].contains(name) else {
            throw Failure("仍有触点按下，请先调用 touch_up。")
        }
        guard activeTool == nil else { throw Failure("设备正在执行其他 MCP 请求，请稍后重试。") }
        activeTool = name
        defer { activeTool = nil }
        let ctx = context(client, generation: generation, monitor: true)
        if case .adb(let permission) = tool.group {
            return try await withAccess(permission, ctx) { try await self.execute(tool, args, ctx, generation) }
        }
        return try await execute(tool, args, ctx, generation)
    }

    private func execute(_ tool: Tool, _ args: Object, _ ctx: ActionContext, _ generation: UUID) async throws -> Object {
        while polling {
            try ctx.check()
            try await Task.sleep(for: .milliseconds(20))
        }
        try ctx.check()
        let name = tool.name, client = ctx.client
        let value: Any
        switch tool.group {
        case .adb(.shell):
            let result = try await Self.runShell(args, ctx)
            return try Self.content(result.payload, isError:result.timedOut || result.exitCode != 0)
        case .element: value = try await Self.runElement(name, args, ctx)
        case .device: value = try await Self.runDevice(name, args, ctx)
        case .touch: value = try await runTouch(name, args, ctx)
        case .watcher:
            value = try await watchers.run(name, args, ctx)
            try ctx.check()
            scheduleWatchers(client, generation: generation)
        case .core:
            switch name {
            case "current_app":
                guard let app = try await client.activity() else { throw Failure("无法识别前台应用。") }
                value = ["package":app.package, "activity":app.name]
            case "screenshot":
                let data = try await client.shell(["screencap","-p"])
                try ctx.check()
                guard data.starts(with:[137,80,78,71,13,10,26,10]) else { throw Failure("截图失败。") }
                return ["content":[["type":"image","mimeType":"image/png","data":data.base64EncodedString()]]]
            case "device_info": value = try await ctx.rpc("deviceInfo")
            case "dump_hierarchy": value = try await ctx.rpc("dumpWindowHierarchy",[args["compressed"] as? Bool ?? false, 50])
            default: throw Failure("未知工具。")
            }
        }
        try ctx.check()
        return try Self.content(value)
    }
}
