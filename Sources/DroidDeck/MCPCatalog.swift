import Foundation

/// The catalog reads the same tool objects as tools/list. Browsing it never
/// starts an agent or makes a request to a connected device.
enum MCPCatalog {
    enum Category: String, CaseIterable {
        case device = "设备与应用", elements = "控件定位", touch = "触控手势", scroll = "列表滚动"
        case input = "输入与按键", system = "系统操作", watch = "界面监听", adb = "ADB 调试"

        init(tool: MCPService.Tool) {
            switch tool.group {
            case .core: self = .device
            case .element:
                self = ["scroll","scroll_to","fling"].contains(tool.name) ? .scroll : .elements
            case .touch: self = .touch
            case .watcher: self = .watch
            case .shell: self = .adb
            case .device:
                switch tool.name {
                case "app_start","app_stop","app_wait": self = .device
                case "open_notification","open_quick_settings","screen_on","screen_off",
                     "set_orientation","freeze_rotation","get_toast": self = .system
                default: self = .input
                }
            }
        }
    }

    struct Entry: Identifiable {
        let tool: MCPService.Tool
        let category: Category
        let guide: MCPService.ToolGuide
        var id: String { tool.name }
        var example: String {
            // A tools/call params object, matching the examples in MCP.md.
            let args = guide.example.isEmpty ? "{}" : MCPCatalog.json(guide.example)
                .replacingOccurrences(of:"\n",with:"\n  ")
            return """
            {
              "name": "\(id)",
              "arguments": \(args)
            }
            """
        }

        @MainActor var parameters: [String] {
            let rest = tool.fields.keys.filter { !tool.required.contains($0) && $0 != "serial" }
            // Put tool-specific options before the shared selector fields.
            func rank(_ name: String) -> Int {
                if MCPService.selectorFields[name] == nil { return 0 }
                return guide.example[name] == nil ? 2 : 1
            }
            let sorted = rest.sorted { (rank($0), $0) < (rank($1), $1) }
            return tool.required + sorted + (tool.fields["serial"] == nil ? [] : ["serial"])
        }

        func matches(_ words: [String]) -> Bool {
            if words.isEmpty { return true }
            let terms = [id, guide.title, guide.summary, category.rawValue, tool.description] + tool.fields.keys
            return words.allSatisfy { word in
                terms.contains { $0.localizedCaseInsensitiveContains(word) }
            }
        }
    }

    @MainActor static let entries: [Entry] = {
        let entries = MCPService.tools.map { tool in
            Entry(tool:tool, category:Category(tool:tool),
                  guide:MCPService.toolGuides[tool.name] ?? .init(tool.name, tool.description))
        }
        let groups = Dictionary(grouping:entries,by:\.category)
        return Category.allCases.flatMap { groups[$0] ?? [] }
    }()

    @MainActor static func results(query: String, category: Category?, readOnly: Bool) -> [Entry] {
        let words = query.replacingOccurrences(of:"截图",with:"截屏").split(whereSeparator:\.isWhitespace).map(String.init)
        return entries.filter { entry in
            (category == nil || entry.category == category) && (!readOnly || entry.tool.readOnly) && entry.matches(words)
        }
    }

    static func json(_ object: MCPService.Object) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject:object,
                                                      options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) else { return "" }
        return String(decoding:data,as:UTF8.self)
    }

    static func fieldType(_ field: MCPService.Object) -> String {
        switch field["type"] as? String {
        case "array": return fieldType(field["items"] as? MCPService.Object ?? [:]) + "[]"
        case "integer": return "整数"
        case "number": return "数值"
        case "string": return "字符串"
        case "boolean": return "布尔值"
        case "object": return "对象"
        default: return ""
        }
    }

    static func constraints(_ field: MCPService.Object) -> String {
        var parts = [String]()
        if let values = field["enum"] as? [String] { parts.append(values.joined(separator:" / ")) }
        if let min = field["minimum"], let max = field["maximum"] { parts.append("\(min) – \(max)") }
        if let min = field["minItems"], let max = field["maxItems"] { parts.append("\(min) – \(max) 项") }
        if let limit = field["maxLength"] { parts.append("最长 \(limit) 个字符") }
        if let value = field["default"] { parts.append("默认 \(value)") }
        return parts.joined(separator:"  ·  ")
    }
}
