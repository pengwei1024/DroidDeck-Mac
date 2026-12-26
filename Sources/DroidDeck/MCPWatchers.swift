import Foundation

extension MCPService {
    static let watcherTools: [Tool] = {
        let selector: Object = ["type":"object", "properties":selectorFields,
                                "required":[String](), "additionalProperties":false]
        let lifetime: Object = ["type":"integer","minimum":1000,"maximum":300000,"default":30000]
        return [
            Tool("watch_popup","While the selected device stays connected, click target when the given control appears. Target defaults to the condition. By default click once within 30 seconds. Returns a watcher id.",
                 ["when":selector,"target":selector,"timeoutMs":lifetime,
                  "maxTriggers":["type":"integer","minimum":1,"maximum":10,"default":1]], required:["when"]),
            Tool("watch_ui","Track changes to the UI hierarchy for 30 seconds by default. Read counts and timestamps with list_watchers.",
                 ["timeoutMs":lifetime],readOnly:true),
            Tool("list_watchers","List active and recent UI and popup watchers on the selected device.",readOnly:true),
            Tool("stop_watcher","Stop the watcher with this id. Returns true if it was active.",
                 ["id":["type":"string","maxLength":64]],required:["id"]),
            Tool("wait_for_change","Wait for the current UI hierarchy to change. Returns false on timeout.",
                 ["timeoutMs":["type":"integer","minimum":0,"maximum":15000,"default":5000]],readOnly:true)
        ]
    }()
}

/// Explicit, finite watches live on the Mac. They share the same device checks
/// as foreground actions and never install persistent rules in another U2 client.
@MainActor
final class MCPWatchers {
    typealias Object = MCPService.Object
    typealias Context = MCPService.ActionContext

    private final class Watch {
        let id = UUID().uuidString
        let deadline: ContinuousClock.Instant
        let condition: Object?
        let target: Object?
        let limit: Int
        var state = "active"
        var previous: Int?
        var latched = false
        var count = 0
        var lastEvent: Date?
        var error: String?

        init(_ args: Object) {
            condition = args["when"] as? Object
            target = args["target"] as? Object
            deadline = .now + .milliseconds(args["timeoutMs"] as? Int ?? 30000)
            limit = args["maxTriggers"] as? Int ?? 1
        }
        var active: Bool {
            if state == "active", .now >= deadline { state = "expired" }
            return state == "active"
        }
        func record() {
            count += 1
            lastEvent = Date()
            if condition != nil, count >= limit { state = "completed" }
        }
        func report() -> Object {
            let _ = active
            var info: Object = ["id":id, "type":condition == nil ? "ui" : "popup",
                                "state":state, "count":count]
            if let lastEvent { info["lastEvent"] = lastEvent.ISO8601Format() }
            if let error { info["error"] = error }
            return info
        }
    }

    private var entries: [Watch] = []
    var activeCount: Int { entries.filter { $0.active }.count }

    func reset() {
        for entry in entries { entry.state = "stopped" }
        entries.removeAll()
    }
    func list() -> [Object] { entries.map { $0.report() } }

    func stop(_ id: String?) -> Bool {
        guard let watch = entries.first(where: { $0.id == id }), watch.active else { return false }
        watch.state = "stopped"
        return true
    }

    // Only a process-local fingerprint is retained, never text from previous screens.
    private func fingerprint(_ context: Context) async throws -> Int {
        guard let xml = try await context.rpc("dumpWindowHierarchy",[false,50]) as? String, !xml.isEmpty else {
            throw Failure("无法读取当前界面。")
        }
        return xml.hashValue
    }

    func run(_ name: String, _ args: Object, _ context: Context) async throws -> Any {
        if name == "wait_for_change" {
            let baseline = try await fingerprint(context)
            let deadline = ContinuousClock.now + .milliseconds(args["timeoutMs"] as? Int ?? 5000)
            while .now < deadline {
                try await context.pollWatchers()
                try await Task.sleep(until:min(deadline, .now + .milliseconds(350)),clock:.continuous)
                if try await fingerprint(context) != baseline { return true }
            }
            return false
        }

        guard activeCount < 4 else { throw Failure("当前设备最多可同时运行 4 个监听，请先停止已有监听。") }
        let watch = Watch(args)
        switch name {
        case "watch_popup":
            guard let condition = watch.condition else { throw Failure("请指定需要处理的弹窗。") }
            try MCPService.validateSelector(condition)
            if let target = watch.target { try MCPService.validateSelector(target) }
        case "watch_ui":
            watch.previous = try await fingerprint(context)
        default: throw Failure("未知监听操作。")
        }
        try context.check()
        if entries.count >= 16, let index = entries.firstIndex(where: { !$0.active }) { entries.remove(at:index) }
        entries.append(watch)
        return watch.report()
    }

    func poll(_ context: Context) async {
        var snapshot: Int?
        for watch in entries where watch.active {
            // stop_watcher or expiration may occur between a lookup and the tap.
            let scoped = Context(client:context.client, check:{
                try context.check()
                guard watch.active else { throw CancellationError() }
            }, call:{ method, params in try await context.rpc(method, params) })
            do {
                if let condition = watch.condition {
                    if watch.latched || watch.target != nil {
                        guard try await MCPService.elementExists(condition, in:scoped) else {
                            watch.latched = false
                            continue
                        }
                        if watch.latched { continue }
                    }
                    let clicked = try await MCPService.runElement("click_if_exists", watch.target ?? condition, scoped)
                    if clicked as? Bool == true {
                        watch.latched = true
                        watch.record()
                    }
                } else {
                    if snapshot == nil { snapshot = try await fingerprint(scoped) }
                    if watch.previous != snapshot { watch.record() }
                    watch.previous = snapshot
                }
            } catch {
                // Never retry a tap after losing a reply.
                if watch.active {
                    watch.state = "failed"
                    watch.error = String(error.localizedDescription.prefix(240))
                }
            }
        }
    }
}
