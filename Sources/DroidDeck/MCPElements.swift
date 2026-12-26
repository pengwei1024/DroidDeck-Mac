import Foundation

extension MCPService {
    // Bits in com.wetest.uia2.stub.Selector of the bundled u2.jar.
    private static let selectorBits = [
        "text":0x1, "textContains":0x2, "textMatches":0x4, "textStartsWith":0x8,
        "className":0x10, "classNameMatches":0x20,
        "description":0x40, "descriptionContains":0x80, "descriptionMatches":0x100, "descriptionStartsWith":0x200,
        "checkable":0x400, "checked":0x800, "clickable":0x1000, "longClickable":0x2000,
        "scrollable":0x4000, "enabled":0x8000, "focusable":0x10000, "focused":0x20000, "selected":0x40000,
        "packageName":0x80000, "packageNameMatches":0x100000,
        "resourceId":0x200000, "resourceIdMatches":0x400000,
        "index":0x800000, "instance":0x1000000
    ]
    private static let baseSelectorFields: [String:Object] = selectorBits.mapValues { bit in
        switch bit {
        case 0x400...0x40000: return ["type":"boolean"]
        case 0x800000, 0x1000000: return ["type":"integer","minimum":0,"maximum":4096]
        default: return ["type":"string"]
        }
    }
    static let nativeSelectorFields: [String:Object] = {
        var fields = baseSelectorFields
        for key in ["child", "sibling"] {
            fields[key] = ["type":"object","properties":baseSelectorFields,"required":[String](),
                           "additionalProperties":false,"description":"Select a \(key) of the matched node."]
        }
        return fields
    }()
    static let selectorFields: [String:Object] = {
        var fields = nativeSelectorFields
        fields["xpath"] = ["type":"string","maxLength":1024,
                           "description":"XPath on dump_hierarchy XML, e.g. //node[@text='OK']. Use alone."]
        return fields
    }()

    static let elementTools: [Tool] = {
        var timed = selectorFields
        timed["timeoutMs"] = ["type":"integer","minimum":0,"maximum":15000]
        var hold = selectorFields
        hold["durationMs"] = ["type":"integer","minimum":10,"maximum":5000,"default":800]
        let container: Object = ["type":"object","properties":nativeSelectorFields,"required":[String](),
                                 "additionalProperties":false,"description":"Defaults to the first scrollable element."]
        let common: [String:Object] = ["container":container,"vertical":["type":"boolean","default":true]]
        var fling = common
        fling["direction"] = ["type":"string","enum":["forward","backward","beginning","end"],"default":"forward"]
        fling["maxSwipes"] = ["type":"integer","minimum":1,"maximum":30,
                               "description":"Only for beginning or end. Defaults to 10."]
        var scroll = fling
        scroll["steps"] = ["type":"integer","minimum":1,"maximum":200,"default":55]
        return [
            Tool("find_element","Read the first matching control. Supply native fields or xpath. instance is zero-based.",selectorFields,readOnly:true),
            Tool("find_elements","List all matching controls in the current hierarchy.",selectorFields,readOnly:true),
            Tool("count_elements","Count matching controls in the current hierarchy.",selectorFields,readOnly:true),
            Tool("click_element","Tap the visible center of a matching control.",selectorFields),
            Tool("long_click_element","Hold the visible center of a matching control for 800 ms by default.",hold),
            Tool("element_exists","Check once whether the control exists. Returns a boolean.",selectorFields,readOnly:true),
            Tool("wait_for_element","Wait for a control to appear. Defaults to 5000 ms. Returns false on timeout.",timed,readOnly:true),
            Tool("wait_until_gone","Wait for a control to disappear. Defaults to 5000 ms. Returns false on timeout.",timed,readOnly:true),
            Tool("click_if_exists","Tap once if present, returning false if absent. No waiting by default.",timed),
            Tool("scroll_to","Find a target by scrolling the specified container. Pass target fields at the top level. Returns whether found.",
                 nativeSelectorFields.merging(common) { _, value in value }),
            Tool("scroll","Scroll a container in the given direction. Set vertical=false for horizontal lists.",scroll),
            Tool("fling","Fling a container in the given direction. Set vertical=false for horizontal lists.",fling)
        ]
    }()

    enum SelectorFallback { case required, textField, root }

    static func selector(_ args: Object, fallback: SelectorFallback = .required, allInstances: Bool = false) throws -> Object {
        guard args["xpath"] == nil else { throw Failure("此操作需要原生控件选择条件，不支持 XPath。") }
        var mask = 0, result = Object()
        for (key, bit) in selectorBits {
            if let value = args[key] {
                if key.hasSuffix("Matches"), let pattern = value as? String, pattern.utf8.count > 1024 {
                    throw Failure("控件匹配正则表达式过长。")
                }
                result[key] = value
                mask |= bit
            }
        }
        let relations = ["child","sibling"].filter { args[$0] != nil }
        guard relations.count <= 1 else { throw Failure("请只指定一种控件关系，复杂的层级查找可使用 XPath。") }
        if mask & ~0x1000000 == 0 {
            guard mask == 0, relations.isEmpty, fallback != .required else {
                throw Failure("请提供控件选择条件，不能只指定 instance 或相对关系。")
            }
            if fallback == .textField { mask = 0x20000; result["focused"] = true }
        }
        // Use UiSelector for checked+checkable (u2.jar otherwise sets checkable
        // twice). Never limit native enumeration or override an explicit index.
        let checkedPair = args["checked"] != nil && args["checkable"] != nil
        // UiObject2.setText in u2.jar first clicks the target (even a button)
        // and reports success unconditionally. UiSelector uses ACTION_SET_TEXT
        // directly and returns its result. Relations and index already use it.
        let editing = fallback == .textField && relations.isEmpty && args["index"] == nil
        if !allInstances, editing || checkedPair, args["instance"] == nil {
            result["instance"] = 0
            mask |= 0x1000000
        }
        result["mask"] = mask
        result["childOrSibling"] = relations
        result["childOrSiblingSelector"] = try relations.map { key -> Object in
            guard let relative = args[key] as? Object else { throw Failure("无效的相对控件。") }
            return try selector(relative, allInstances: true)
        }
        return result
    }

    static func validateSelector(_ args: Object) throws {
        if let query = try xpath(args) {
            _ = try XPathHierarchy.matches("<hierarchy/>", query: query)
        } else {
            _ = try selector(args)
        }
    }

    private static func xpath(_ args: Object) throws -> String? {
        guard let value = args["xpath"] as? String else { return nil }
        guard !nativeSelectorFields.keys.contains(where: { args[$0] != nil }) else {
            throw Failure("XPath 不能和原生控件选择条件混用。")
        }
        let query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.utf8.count <= 1024, query.hasPrefix("/") || query.hasPrefix("(") || query.hasPrefix(".") else {
            throw Failure("请输入有效的 XPath 路径，最长 1024 字节。")
        }
        return query
    }

    private static func xpathMatches(_ query: String, in context: ActionContext) async throws -> [Object] {
        guard let xml = try await context.rpc("dumpWindowHierarchy", [false, 50]) as? String else {
            throw Failure("设备未返回 UI 层级。")
        }
        let items = try await Task.detached { try XPathHierarchy.matches(xml, query: query) }.value
        try context.check()
        return items
    }

    private static func elementInfo(_ args: Object, in context: ActionContext) async throws -> Object {
        if let query = try xpath(args) {
            guard let first = try await xpathMatches(query, in: context).first else { throw Failure("未找到匹配的控件。") }
            return first
        }
        guard let item = try await context.rpc("objInfo", [selector(args)]) as? Object else { throw Failure("未找到匹配的控件。") }
        return item
    }

    static func visibleGeometry(_ item: Object) throws -> (center: TouchPoint, width: Int) {
        guard let rect = (item["visibleBounds"] ?? item["bounds"]) as? [String:Int],
              let left = rect["left"], let right = rect["right"], let top = rect["top"], let bottom = rect["bottom"],
              left >= 0, top >= 0, left < right, top < bottom, right <= 65536, bottom <= 65536 else {
            throw Failure("没有可点击的可见控件。")
        }
        return (TouchPoint(x:(left + right) / 2, y:(top + bottom) / 2), right - left)
    }

    static func elementCenter(_ args: Object, in context: ActionContext) async throws -> TouchPoint {
        try await visibleGeometry(elementInfo(args, in: context)).center
    }

    static func elementExists(_ args: Object, in context: ActionContext) async throws -> Bool {
        if let query = try xpath(args) { return try await !xpathMatches(query, in: context).isEmpty }
        let target = try selector(args)
        // In this u2.jar, exist() uses BySelector and ignores instance. waitForExists
        // checks the instance bit and switches to UiSelector, even at zero timeout.
        if target["instance"] != nil { return try await boolean("waitForExists", [target, 0], context) }
        return try await boolean("exist", [target], context)
    }

    private static func boolean(_ method: String, _ params: [Any], _ context: ActionContext) async throws -> Bool {
        guard let value = try await context.rpc(method, params) as? Bool else {
            throw Failure("UIAutomator2 未返回有效的控件操作结果。")
        }
        return value
    }

    private static func tap(_ point: TouchPoint, duration: Int? = nil, in context: ActionContext) async throws {
        var params = [point.x, point.y]
        if let duration { params.append(duration) }
        guard try await boolean("click", params, context) else { throw Failure("控件点击失败。") }
    }

    private static func waitForMatch(_ name: String, _ args: Object, _ context: ActionContext) async throws -> Bool {
        let click = name == "click_if_exists", gone = name == "wait_until_gone"
        let timeout = args["timeoutMs"] as? Int ?? (click ? 0 : 5000)
        let query = try xpath(args)
        if query == nil && (!context.monitoring || timeout == 0) {
            let ready: Bool
            if timeout == 0 {
                ready = try await elementExists(args, in: context) != gone
            } else {
                ready = try await boolean(gone ? "waitUntilGone" : "waitForExists", [selector(args), timeout], context)
            }
            if click && ready { try await tap(elementCenter(args, in: context), in: context) }
            return ready
        }
        let deadline = ContinuousClock.now + .milliseconds(timeout)
        while true {
            let first: Object?
            let exists: Bool
            if let query {
                first = try await xpathMatches(query, in: context).first
                exists = first != nil
            } else {
                first = nil
                exists = try await elementExists(args, in: context)
            }
            if exists != gone {
                if click {
                    let point: TouchPoint
                    if let first { point = try visibleGeometry(first).center }
                    else { point = try await elementCenter(args, in: context) }
                    try await tap(point, in: context)
                }
                return true
            }
            guard ContinuousClock.now < deadline else { return false }
            if context.monitoring { try await context.pollWatchers() }
            try await Task.sleep(until: min(deadline, ContinuousClock.now + .milliseconds(400)), clock: .continuous)
            try context.check()
        }
    }

    private static func scroll(_ name: String, _ args: Object, _ context: ActionContext) async throws -> Bool {
        let container = try selector(args["container"] as? Object ?? ["scrollable":true])
        let vertical = args["vertical"] as? Bool ?? true
        if name == "scroll_to" { return try await boolean("scrollTo", [container, selector(args), vertical], context) }
        let direction = args["direction"] as? String ?? "forward"
        let edge = direction == "beginning" || direction == "end"
        guard edge || args["maxSwipes"] == nil else { throw Failure("maxSwipes 只用于滚动到开头或末尾。") }
        var params: [Any] = [container, vertical]
        if edge { params.append(args["maxSwipes"] as? Int ?? 10) }
        if name == "scroll" { params.append(args["steps"] as? Int ?? 55) }
        let method = name + (edge ? "To" : "") + direction.capitalized
        return try await boolean(method, params, context)
    }

    static func runElement(_ name: String, _ args: Object, _ context: ActionContext) async throws -> Any {
        switch name {
        case "find_element": return try await elementInfo(args, in: context)
        case "find_elements", "count_elements":
            let count = name == "count_elements"
            if let query = try xpath(args) {
                let matches = try await xpathMatches(query, in: context)
                if count { return matches.count }
                return matches
            }
            let target = try selector(args, allInstances: true)
            if count { return try await context.rpc("count", [target]) }
            guard let items = try await context.rpc("objInfoOfAllInstances", [target]) as? [Any] else {
                throw Failure("设备未返回控件列表。")
            }
            // The native result can contain nulls when a control disappears during enumeration.
            return items.compactMap { $0 as? Object }
        case "element_exists": return try await elementExists(args, in: context)
        case "wait_for_element", "wait_until_gone", "click_if_exists":
            return try await waitForMatch(name, args, context)
        case "click_element", "long_click_element":
            let duration = name == "long_click_element" ? (args["durationMs"] as? Int ?? 800) : nil
            try await tap(elementCenter(args, in: context), duration: duration, in: context)
            return "OK"
        case "scroll_to", "scroll", "fling": return try await scroll(name, args, context)
        default: throw Failure("未知控件操作。")
        }
    }
}

/// Read only the XML returned by dumpWindowHierarchy. Never resolve device-supplied
/// entities or use the XPath string as an XML source.
private enum XPathHierarchy {
    typealias Object = [String:Any]

    static func matches(_ xml: String, query: String) throws -> [Object] {
        guard xml.utf8.count <= 8 * 1024 * 1024, !xml.contains("\0"),
              !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else {
            throw Failure("设备返回的 UI 层级过大或含有不支持的 XML 声明。")
        }
        let doc = try XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever)
        guard doc.dtd == nil, doc.rootElement()?.name == "hierarchy" else { throw Failure("无效的 UI 层级。") }
        let nodes = try doc.nodes(forXPath: query)
        return try nodes.map { node in
            guard let element = node as? XMLElement else { throw Failure("XPath 必须选中控件节点。") }
            return info(element)
        }
    }

    private static func info(_ node: XMLElement) -> Object {
        var item: Object = ["childCount":node.childCount]
        for attribute in node.attributes ?? [] {
            guard let key = attribute.name, let value = attribute.stringValue else { continue }
            switch key {
            case "class": item["className"] = value
            case "package": item["packageName"] = value
            case "resource-id": item["resourceName"] = value
            case "content-desc": item["contentDescription"] = value
            case "long-clickable": item["longClickable"] = value == "true"
            case "checkable", "checked", "clickable", "enabled", "focusable", "focused", "selected", "scrollable", "password":
                item[key] = value == "true"
            case "index": item[key] = Int(value)
            case "bounds":
                let values = value.split(whereSeparator: { "[],".contains($0) }).compactMap { Int($0) }
                if values.count == 4, value == "[\(values[0]),\(values[1])][\(values[2]),\(values[3])]" {
                    item[key] = ["left":values[0],"top":values[1],"right":values[2],"bottom":values[3]]
                }
            default: item[key] = value
            }
        }
        return item
    }
}
