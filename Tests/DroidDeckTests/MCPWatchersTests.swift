import Foundation

@main @MainActor
struct MCPWatchersTests {
    typealias Object = MCPService.Object

    static func main() async throws {
        let watchers = MCPWatchers()
        let client = Client(tools:.bundled, serial:"WatcherFixture")
        var title = false, button = true, stopped = false, failClick = false
        var taps = 0, dumps = 0
        var page = "Home"
        var beforeTap: (() -> Void)?
        let context = MCPService.ActionContext(client:client, check:{
            if stopped { throw CancellationError() }
        }, call:{ method, params in
            switch method {
            case "exist":
                let match = params[0] as! Object
                return match["text"] as? String == "Title" ? title : button
            case "objInfo":
                beforeTap?()
                return ["visibleBounds":["left":2,"right":28,"top":4,"bottom":30]]
            case "click":
                precondition(params as? [Int] == [15,17])
                taps += 1
                if failClick { throw Failure("lost click reply") }
                return true
            case "dumpWindowHierarchy":
                dumps += 1
                return "<hierarchy><node text='\(page)' bounds='[2,4][28,30]'/></hierarchy>"
            default: throw Failure("unexpected RPC \(method)")
            }
        })
        func start(_ name: String, _ args: Object = [:]) async throws -> String {
            let result = try await watchers.run(name, args, context) as! Object
            precondition(result["state"] as? String == "active")
            return result["id"] as! String
        }
        func report(_ id: String) -> Object { watchers.list().first { $0["id"] as? String == id }! }
        func check(_ value: Bool) { precondition(value) }

        let condition = ["text":"Title"]
        let target = ["text":"Dismiss"]
        let a = try await start("watch_popup",["when":condition,"target":target,"maxTriggers":2])
        await watchers.poll(context)
        precondition(taps == 0)
        title = true
        button = false
        await watchers.poll(context)
        precondition(taps == 0)
        button = true
        await watchers.poll(context)
        await watchers.poll(context)
        precondition(taps == 1 && watchers.activeCount == 1)
        title = false
        await watchers.poll(context)
        title = true
        await watchers.poll(context)
        precondition(taps == 2 && watchers.activeCount == 0)
        precondition(report(a)["state"] as? String == "completed" && report(a)["count"] as? Int == 2)
        precondition(!watchers.stop(a))
        print("OK  popup condition and target, no repeat until dismissal, bounded triggers")

        let b = try await start("watch_popup",["when":target])
        beforeTap = { precondition(watchers.stop(b)) }
        await watchers.poll(context)
        beforeTap = nil
        precondition(taps == 2 && report(b)["state"] as? String == "stopped")
        let c = try await start("watch_popup",["when":["xpath":"//node[@text='Home']"]])
        failClick = true
        await watchers.poll(context)
        failClick = false
        await watchers.poll(context)
        precondition(taps == 3 && report(c)["state"] as? String == "failed")
        precondition(report(c)["error"] as? String == "lost click reply")
        do { _ = try await start("watch_popup", ["when":Object()]); fatalError("empty selector") } catch {}
        print("OK  watcher revocation during lookup, XPath, failed clicks never replayed")

        let ui = try await start("watch_ui")
        let other = try await start("watch_ui")
        let previous = dumps
        page = "Changed"
        await watchers.poll(context)
        precondition(dumps == previous + 1 && report(ui)["count"] as? Int == 1 && report(other)["count"] as? Int == 1)
        precondition(report(ui)["lastEvent"] != nil && report(ui)["text"] == nil)
        await watchers.poll(context)
        precondition(report(ui)["count"] as? Int == 1)
        let waiting = Task { try await watchers.run("wait_for_change", ["timeoutMs":750], context) }
        try await Task.sleep(for:.milliseconds(70))
        page = "Next"
        check(try await waiting.value as? Bool == true)
        check(try await watchers.run("wait_for_change", ["timeoutMs":0], context) as? Bool == false)
        precondition(watchers.stop(ui))
        watchers.reset()
        precondition(watchers.list().isEmpty)
        print("OK  hierarchy changes, shared sampling, status and bounded waiting")

        let expiring = try await start("watch_popup", ["when":target,"timeoutMs":1000])
        try await Task.sleep(for:.milliseconds(1050))
        await watchers.poll(context)
        precondition(report(expiring)["state"] as? String == "expired" && taps == 3)
        for _ in 0..<4 { _ = try await start("watch_popup", ["when":target]) }
        do { _ = try await start("watch_ui"); fatalError("missing watcher limit") } catch {}
        stopped = true
        await watchers.poll(context)
        precondition(taps == 3)
        watchers.reset()
        print("PASS  no watcher input on expiry or target change")
    }
}
