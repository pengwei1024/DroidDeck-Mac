import Foundation
import Combine

/// All device actions are bound to DroidDeck's selection. A client can additionally
/// pin a serial to ensure it never follows an unexpected device change.
@MainActor
final class MCPService: ObservableObject {
    static let defaultPort: UInt16 = 17890
    private let transport = MCPTransport()
    private let automation = Uiautomator()
    private weak var store: Store?
    private var session = UUID()
    private var deviceGeneration = UUID()
    @Published private(set) var port: UInt16?
    @Published private(set) var failure: String?
    @Published private(set) var starting = false
    @Published private(set) var activeTool: String?
    var endpoint: String? { port.map { "http://127.0.0.1:\($0)/mcp" } }
    var status: String {
        if starting { return "启动中" }
        if failure != nil { return "启动失败" }
        if let activeTool { return activeTool }
        return port == nil ? "已暂停" : "运行中"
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
        automation.stop()
    }

    func stop() {
        session = UUID()
        transport.stop()
        deviceChanged()
        starting = false
        port = nil
        failure = nil
    }

    private typealias Object = [String: Any]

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
            let appVersion = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.1.0"
            return response("result", [
                "protocolVersion": versions.contains(version) ? version : versions[0],
                "capabilities": ["tools":["listChanged":false]],
                "serverInfo": ["name":"droiddeck-uiautomator2","version":appVersion],
                "instructions":"Use list_devices first. Only the device selected in DroidDeck can be controlled. Pass its serial to pin the target."
            ])
        case "ping": return response("result", [:])
        case "tools/list": return response("result", ["tools":Self.tools.map(\.schema)])
        case "tools/call":
            guard let name = params["name"] as? String, let tool = Self.tools.first(where:{ $0.name == name }),
                  let arguments = (params["arguments"] ?? Object()) as? Object, tool.valid(arguments)
            else { return error(-32602,"Unknown tool or invalid arguments. See tools/list.") }
            do {
                let result = try await invoke(name, arguments)
                return response("result", ["content":[result]])
            } catch {
                return response("result", ["content":[["type":"text","text":error.localizedDescription]], "isError":true])
            }
        default: return error(-32601, "Method not found")
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        return n as? Int
    }

    private struct Tool {
        let name: String, description: String
        let fields: [String:Object], required: [String]
        let readOnly: Bool
        init(_ name: String, _ description: String, _ fields: [String:Object] = [:], required: [String] = [], readOnly: Bool = false) {
            self.name = name
            self.description = description
            self.required = required
            self.readOnly = readOnly
            var properties = fields
            if name != "list_devices" { properties["serial"] = ["type":"string","description":"Must match the selected device if specified."] }
            self.fields = properties
        }
        var schema: Object {
            ["name":name, "description":description,
             "annotations":["readOnlyHint":readOnly],
             "inputSchema":["type":"object","properties":fields,"required":required,"additionalProperties":false] as Object]
        }
        @MainActor func valid(_ args: Object) -> Bool {
            guard required.allSatisfy({ args[$0] != nil }) else { return false }
            for (key, value) in args {
                guard let field = fields[key] else { return false }
                switch field["type"] as? String {
                case "integer":
                    guard let n = MCPService.integer(value), n >= (field["minimum"] as? Int ?? 0),
                          n <= (field["maximum"] as? Int ?? 65535) else { return false }
                case "boolean":
                    guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
                case "string":
                    guard let text = value as? String, text.utf8.count <= 16384, !text.contains("\0"),
                          key == "value" || !text.isEmpty else { return false }
                    if let choices = field["enum"] as? [String], !choices.contains(text) { return false }
                default: return false
                }
            }
            return true
        }
    }

    private static let tools: [Tool] = {
        let point: Object = ["type":"integer","minimum":0,"maximum":65535]
        let duration: Object = ["type":"integer","minimum":10,"maximum":5000]
        let string: Object = ["type":"string"]
        let selector: [String:Object] = ["text":string,"textContains":string,"resourceId":string,"description":string,"className":string,
                                         "instance":["type":"integer","minimum":0,"maximum":4096]]
        let keys = ["home","back","left","right","up","down","center","menu","search","enter","delete","recent","volume_up","volume_down","volume_mute"]
        return [
            Tool("list_devices","List ADB devices and the current selection.",readOnly:true),
            Tool("device_info","Read UIAutomator2 device info including display dimensions.",readOnly:true),
            Tool("current_app","Get the foreground package and activity.",readOnly:true),
            Tool("screenshot","Capture the screen as a PNG image.",readOnly:true),
            Tool("dump_hierarchy","Read the current UI hierarchy as XML.",["compressed":["type":"boolean"]],readOnly:true),
            Tool("find_element","Read bounds and properties. Provide at least one selector. instance is zero-based.",selector,readOnly:true),
            Tool("click_element","Tap the visible center of a control. Provide at least one selector.",selector),
            Tool("click","Tap at screen pixel coordinates. Set durationMs for a long press.",["x":point,"y":point,"durationMs":duration],required:["x","y"]),
            Tool("swipe","Swipe in screen pixels. Duration defaults to 300 ms.",["x1":point,"y1":point,"x2":point,"y2":point,"durationMs":duration],required:["x1","y1","x2","y2"]),
            Tool("press","Press an Android key.",["key":["type":"string","enum":keys]],required:["key"]),
            Tool("set_text","Replace text in the matched field, or the focused field if no selector. Pass an empty value to clear.",selector.merging(["value":string]) { _,v in v },required:["value"])
        ]
    }()

    private func selector(_ args: Object, allowFocused: Bool) throws -> Object {
        var mask = 0
        var selector: Object = ["childOrSibling":[String](), "childOrSiblingSelector":[Object]()]
        for (key, bit) in ["text":1,"textContains":2,"className":16,"description":64,"resourceId":0x200000] {
            if let value = args[key] { mask |= bit; selector[key] = value }
        }
        if mask == 0 {
            guard allowFocused, args["instance"] == nil else { throw Failure("请提供文本、资源 ID、描述或类名来定位控件。") }
            mask = 0x020000
            selector["focused"] = true
        }
        if let index = args["instance"] { mask |= 0x01000000; selector["instance"] = index }
        selector["mask"] = mask
        return selector
    }

    private func invoke(_ name: String, _ args: Object) async throws -> Object {
        func text(_ value: String) -> Object { ["type":"text", "text":value] }
        func json(_ value: Any) throws -> Object {
            if let message = value as? String { return text(message) }
            return text(String(decoding:try JSONSerialization.data(withJSONObject:value,options:[.fragmentsAllowed,.sortedKeys]), as:UTF8.self))
        }
        guard let store else { throw Failure("DroidDeck 已退出。") }
        if name == "list_devices" {
            return try json(store.devices.map { ["serial":$0.id,"model":$0.model,"state":$0.state,"selected":$0.id == store.selected] as Object })
        }
        guard store.ready else { throw Failure("请先在 DroidDeck 中连接并选择已授权的设备。") }
        let client = store.client, generation = deviceGeneration
        if let serial = args["serial"] as? String, serial != client.serial { throw Failure("设备与 DroidDeck 当前选择不一致，请重新确认目标设备。") }
        guard activeTool == nil else { throw Failure("设备正在执行其他 MCP 请求，请稍后重试。") }
        activeTool = name
        defer { activeTool = nil }
        func rpc(_ method: String, _ params: [Any] = []) async throws -> Any {
            try Task.checkCancellation()
            guard generation == deviceGeneration else { throw Failure("目标设备已更改。") }
            return try await automation.call(client,method:method,params:params)
        }
        let result: Any
        switch name {
        case "current_app":
            guard let app = try await client.activity() else { throw Failure("无法识别前台应用。") }
            return try json(["package":app.package,"activity":app.name])
        case "screenshot":
            let data = try await client.shell(["screencap","-p"])
            guard data.starts(with:[137,80,78,71,13,10,26,10]) else { throw Failure("截图失败。") }
            return ["type":"image","mimeType":"image/png","data":data.base64EncodedString()]
        case "device_info": return try await json(rpc("deviceInfo"))
        case "dump_hierarchy": return try await json(rpc("dumpWindowHierarchy",[args["compressed"] as? Bool ?? false, 50]))
        case "find_element","click_element":
            let info = try await rpc("objInfo",[selector(args,allowFocused:false)])
            if name == "find_element" { return try json(info) }
            guard let item = info as? Object, let rect = (item["visibleBounds"] ?? item["bounds"]) as? [String:Int],
                  let left = rect["left"], let right = rect["right"], let top = rect["top"], let bottom = rect["bottom"],
                  left >= 0, top >= 0, left < right, top < bottom, right <= 65536, bottom <= 65536
            else { throw Failure("没有可点击的可见控件。") }
            result = try await rpc("click",[(left+right)/2, (top+bottom)/2])
        case "click": result = try await rpc("click",["x","y","durationMs"].compactMap { args[$0] })
        case "swipe":
            let steps = max(2, (args["durationMs"] as? Int ?? 300) / 5)
            result = try await rpc("swipe",["x1","y1","x2","y2"].compactMap { args[$0] } + [steps])
        case "press":
            guard let key = args["key"] as? String else { throw Failure("缺少按键名称。") }
            result = try await rpc("pressKey",[key])
        case "set_text":
            let target = try selector(args,allowFocused:true)
            guard let value = args["value"] as? String else { throw Failure("缺少文本内容。") }
            if value.isEmpty { result = try await rpc("clearTextField",[target]) }
            else { result = try await rpc("setText",[target,value]) }
        default: throw Failure("未知工具。")
        }
        if result as? Bool == false { throw Failure("设备未能执行 \(name)。") }
        return text("OK")
    }
}
