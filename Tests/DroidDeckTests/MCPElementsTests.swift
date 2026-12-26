import Foundation

@main @MainActor
struct MCPElementsTests {
    typealias JSON = [String:Any]
    static func main() async throws {
        let xml = """
        <hierarchy rotation="0">
          <node text="操作" class="android.widget.LinearLayout" package="org.example" bounds="[0,0][200,150]">
            <node index="0" text="取消" class="android.widget.Button" enabled="false" bounds="[0,10][80,100]"/>
            <node index="1" text="确定" class="android.widget.Button" enabled="true" resource-id="app:id/ok"
                  clickable="true" content-desc="提交操作" bounds="[100,10][180,100]"/>
          </node>
        </hierarchy>
        """
        var hierarchy = xml
        var queries = [(String,[Any])]()
        var present = true, allowTap = true, stopped = false
        let item: JSON = ["visibleBounds":["left":10,"right":30,"top":0,"bottom":40]]
        let client = Client(tools: .bundled, serial:"ELEMENT_TESTS")
        let context = MCPService.ActionContext(client:client, check:{
            if stopped { throw CancellationError() }
        }, call:{ method, params in
            queries.append((method,params))
            switch method {
            case "dumpWindowHierarchy": return hierarchy
            case "objInfo": return item
            case "objInfoOfAllInstances": return [item,NSNull(),item] as [Any]
            case "count": return 2
            case "exist","waitForExists": return present
            case "waitUntilGone": return !present
            case "click": return allowTap
            case "scrollForward","scrollBackward","scrollToBeginning","scrollToEnd","scrollTo",
                 "flingForward","flingBackward","flingToBeginning","flingToEnd": return true
            default: throw Failure("unexpected RPC \(method)")
            }
        })
        func run(_ name: String, _ args: JSON) async throws -> Any {
            try await MCPService.runElement(name, args, context)
        }
        func rejects(_ name: String, _ args: JSON) async {
            do {
                _ = try await run(name, args)
                fatalError("Expected \(name) to reject \(args)")
            } catch {}
        }
        func last(_ method: String) -> [Any] {
            precondition(queries.last?.0 == method, "Expected \(method), got \(String(describing:queries.last?.0))")
            return queries.last!.1
        }
        func check(_ value: Bool) { precondition(value) }

        let states = ["checkable","checked","clickable","longClickable","scrollable","enabled","focusable","focused","selected"]
        for (i, key) in states.enumerated() {
            let target = try MCPService.selector([key:false])
            precondition(target["mask"] as? Int == (0x400 << i) && target[key] as? Bool == false)
        }
        let nested: JSON = ["packageName":"org.example","textMatches":"确.*","clickable":true,
                            "sibling":["resourceIdMatches":"app:id/.*","checked":false]]
        _ = try await run("find_element",nested)
        let target = last("objInfo")[0] as! JSON
        precondition(target["mask"] as? Int == 0x81004 && target["childOrSibling"] as? [String] == ["sibling"])
        let sibling = (target["childOrSiblingSelector"] as! [JSON])[0]
        precondition(sibling["mask"] as? Int == 0x400800 && sibling["checked"] as? Bool == false)
        let parent = try MCPService.selector(["resourceId":"app:id/list","child":["descriptionContains":"选项"]])
        precondition(parent["childOrSibling"] as? [String] == ["child"])
        let unchecked = ["checkable":true, "checked":false]
        _ = try await run("find_element",unchecked)
        check((last("objInfo")[0] as? JSON)?["instance"] as? Int == 0)
        _ = try await run("count_elements",unchecked)
        check((last("count")[0] as? JSON)?["instance"] == nil)
        check(try await run("count_elements", nested) as? Int == 2)
        check(last("count").count == 1)
        check(try await (run("find_elements",nested) as? [JSON])?.count == 2)
        check(last("objInfoOfAllInstances").count == 1)
        let beforeInvalid = queries.count
        for invalid in [[:], ["instance":1], ["child":["text":"确定"]], ["text":"确定","sibling":[:]],
                        ["text":"确定","child":["enabled":true],"sibling":["text":"取消"]],
                        ["xpath":"//node","text":"确定"]] as [JSON] {
            await rejects("click_element",invalid)
        }
        precondition(queries.count == beforeInvalid)
        print("OK  UIAutomator2 selector masks, child and sibling, all instances and count")

        let ok: JSON = ["text":"确定"]
        check(try await run("element_exists",ok) as? Bool == true)
        _ = last("exist")
        check(try await run("element_exists",["text":"确定","instance":3]) as? Bool == true)
        check(last("waitForExists")[1] as? Int == 0)
        check(try await run("wait_for_element",ok) as? Bool == true)
        check(last("waitForExists")[1] as? Int == 5000)
        present = false
        check(try await run("wait_until_gone",["text":"确定","timeoutMs":780]) as? Bool == true)
        check(last("waitUntilGone")[1] as? Int == 780)
        check(try await run("click_if_exists",ok) as? Bool == false)
        precondition(!queries.contains { $0.0 == "click" })
        present = true
        check(try await run("click_if_exists",["text":"确定","timeoutMs":100]) as? Bool == true)
        precondition(last("click") as? [Int] == [20,20])
        _ = try await run("long_click_element",ok)
        precondition(last("click") as? [Int] == [20,20,800])
        allowTap = false
        await rejects("click_if_exists",ok)
        check(queries.filter { $0.0 == "click" }.count == 3)
        allowTap = true
        print("OK  waits, absence without tap, instance checks, long press and no replay on failure")

        var polls = 0
        present = false
        let monitored = MCPService.ActionContext(client:client, check:{}, call:{ method, params in
            try await context.rpc(method, params)
        }, poll:{ polls += 1; present = true })
        check(try await MCPService.runElement("click_if_exists",ok,monitored) as? Bool == false)
        precondition(polls == 0)
        let waiting: JSON = ["text":"确定","timeoutMs":250]
        check(try await MCPService.runElement("wait_for_element",waiting,monitored) as? Bool == true)
        precondition(polls == 1)
        print("OK  foreground wait yields to popup monitoring without recursive polling")

        let list: JSON = ["resourceId":"app:id/list"]
        _ = try await run("scroll_to",["text":"条目","container":list,"vertical":false])
        let scroll = last("scrollTo")
        precondition((scroll[0] as? JSON)?["resourceId"] as? String == "app:id/list")
        precondition((scroll[1] as? JSON)?["text"] as? String == "条目" && scroll[2] as? Bool == false)
        _ = try await run("scroll",["steps":33])
        let forward = last("scrollForward")
        precondition((forward[0] as? JSON)?["scrollable"] as? Bool == true && forward[2] as? Int == 33)
        _ = try await run("scroll",["direction":"end","maxSwipes":2])
        precondition(Array(last("scrollToEnd").dropFirst(2)) as? [Int] == [2,55])
        _ = try await run("fling",["direction":"backward","vertical":false])
        precondition(last("flingBackward").count == 2)
        _ = try await run("fling",["direction":"beginning"])
        precondition(last("flingToBeginning")[2] as? Int == 10)
        await rejects("scroll_to",["container":list])
        await rejects("fling",["maxSwipes":4])
        print("OK  scroll and fling container, axis, target and endpoints")

        let path: JSON = ["xpath":"//node[@text='取消']/following-sibling::node[@enabled='true']"]
        try MCPService.validateSelector(path)
        let info = try await run("find_element",path) as! JSON
        precondition(info["resourceName"] as? String == "app:id/ok" && info["index"] as? Int == 1)
        precondition(info["clickable"] as? Bool == true && info["contentDescription"] as? String == "提交操作")
        check(try await run("count_elements",["xpath":"//node[@class='android.widget.Button']"]) as? Int == 2)
        check(try await (run("find_elements",["xpath":"//node[@text='操作']/node"]) as? [JSON])?.count == 2)
        let beforeTap = queries.count
        check(try await run("click_if_exists",path) as? Bool == true)
        precondition(queries.count == beforeTap + 2 && last("click") as? [Int] == [140,55])
        hierarchy = "<hierarchy/>"
        check(try await run("wait_until_gone",path) as? Bool == true)
        check(try await run("wait_for_element",["xpath":"//node","timeoutMs":0]) as? Bool == false)
        await rejects("find_element",path)
        hierarchy = xml
        await rejects("click_element",["xpath":"//node/@text"])
        await rejects("click_element",["xpath":"//node["])
        hierarchy = #"<!DOCTYPE hierarchy [<!ENTITY bad SYSTEM "file:///nonexistent">]><hierarchy/>"#
        await rejects("find_elements",path)
        hierarchy = "<hierarchy><node bounds='[5,5][5,10]'/></hierarchy>"
        await rejects("click_element",["xpath":"//node"])
        hierarchy = "<hierarchy><node bounds='[5,5][15,15]bad'/></hierarchy>"
        await rejects("click_element",["xpath":"//node"])
        hierarchy = xml
        stopped = true
        await rejects("click_element",path)
        check(queries.filter { $0.0 == "click" }.count == 4)
        print("PASS  XPath, XML hierarchy bounds and rejection of unsafe or malformed input")
    }
}
