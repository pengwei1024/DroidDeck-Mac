import Foundation

struct Failure: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

struct Device: Identifiable, Hashable {
    let id: String
    let state: String
    let model: String
    var ready: Bool { state == "device" }
    var wireless: Bool { id.contains(":") || id.contains("_adb-tls-connect") }
    var transport: String { wireless ? "Wi-Fi" : (id.hasPrefix("emulator-") ? "模拟器" : "USB") }
    var status: String {
        switch state {
        case "device": return "已连接"
        case "unauthorized", "authorizing": return "等待授权"
        case "offline": return "设备离线"
        default: return state
        }
    }
    static func parse(_ input: String) -> [Device] {
        var seen = Set<String>()
        return input.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 2, !line.hasPrefix("List of devices"), !line.hasPrefix("*"),
                  ["device","unauthorized","authorizing","offline","recovery","sideload","bootloader","rescue"].contains(fields[1]),
                  seen.insert(fields[0]).inserted else { return nil }
            let name = fields.first(where: { $0.hasPrefix("model:") }).map { String($0.dropFirst(6)).replacingOccurrences(of: "_", with: " ") }
            return Device(id: fields[0], state: fields[1], model: name ?? fields[0])
        }
    }
}

struct Activity: Equatable {
    let package: String
    let name: String
    static func parse(_ input: String) -> Activity? {
        let lines = input.split(whereSeparator: \.isNewline)
        for key in ["topResumedActivity", "mResumedActivity", "ResumedActivity", "mCurrentFocus", "mFocusedApp"] {
            for line in lines where line.contains(key) {
                guard let r = line.range(of: #"[a-zA-Z][a-zA-Z0-9_.]*/[.a-zA-Z0-9_$]+"#, options: .regularExpression) else { continue }
                let parts = line[r].split(separator: "/").map(String.init)
                let full = parts[1].hasPrefix(".") ? parts[0] + parts[1] : parts[1]
                return Activity(package: parts[0], name: full)
            }
        }
        return nil
    }
}

struct Info {
    var release = "—", sdk = "—", size = "—", battery = "—", brand = ""
    init(_ raw: String = "") {
        let lines = raw.components(separatedBy: "\n")
        guard lines.count >= 3 else { return }
        release = lines[0]; sdk = lines[1]; brand = lines[2]
        for line in lines.dropFirst(3) {
            if line.contains("size:"), let s = line.split(separator: " ").last {
                size = s.replacingOccurrences(of: "x", with: " × ")
            }
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("level:"), let n = line.split(separator: " ").last {
                battery = "\(n)%"
            }
        }
    }
}

struct Property: Identifiable, Equatable {
    let id: String
    let value: String
    var readOnly: Bool { id.hasPrefix("ro.") }
    static func parse(_ input: String) -> [Property] {
        input.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.first == "[", line.last == "]", let r = line.range(of: "]: [") else { return nil }
            return Property(id: String(line[..<r.lowerBound].dropFirst()), value: String(line[r.upperBound...].dropLast()))
        }.sorted { $0.id < $1.id }
    }
}

struct Entry: Identifiable, Equatable {
    let id: String
    let kind: String
    let size: Int64
    let date: Date?
    var folder: Bool { kind == "d" }
    var link: Bool { kind == "l" }
    static func parse(_ raw: Data) throws -> [Entry] {
        let parts = raw.split(separator: 0, omittingEmptySubsequences: false)
        guard parts.count % 3 == 1, parts.last?.isEmpty == true else { throw Failure("无法解析文件列表。") }
        var result = [Entry]()
        for i in stride(from: 0, to: parts.count - 1, by: 3) {
            let kind = String(decoding: parts[i], as: UTF8.self)
            let values = String(decoding: parts[i+1], as: UTF8.self).split(separator: " ")
            guard let name = String(data: Data(parts[i+2]), encoding: .utf8), Path.valid(name), ["d","f","l"].contains(kind) else { continue }
            result.append(Entry(id: name, kind: kind, size: Int64(values.first ?? "") ?? 0,
                                date: values.count == 2 ? Double(values[1]).map(Date.init(timeIntervalSince1970:)) : nil))
        }
        return result.sorted { $0.folder != $1.folder ? $0.folder : $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

struct Path: Equatable {
    var package: String? = nil
    var components: [String] = []
    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
    static func validPackage(_ s: String) -> Bool {
        s.range(of: #"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)*$"#, options: .regularExpression) != nil
    }
    // Pass each component as a positional argument. No temporary data in /sdcard.
    func command(_ target: Entry? = nil) throws -> [String] {
        var argv = [String]()
        if let package {
            guard Self.validPackage(package) else { throw Failure("请输入有效的调试包名。") }
            argv = ["run-as", package]
        }
        guard components.allSatisfy(Self.valid), target.map({ Self.valid($0.id) && !$0.link }) ?? true else {
            throw Failure("无效路径或不支持的链接。")
        }
        var script = package == nil ? "cd /sdcard || exit 1\n" : ""
        script += #"""
        for dir do
          [ ! -L "./$dir" ] && cd "./$dir" || exit 1
        done

        """#
        if let target {
            script += "\n[ ! -L \"./$0\" ] || exit 1\n"
            script += target.folder ? #"exec tar -cf - "./$0""# : #"exec cat "./$0""#
        } else {
            script += #"""
            [ -r . ] && [ -x . ] || { echo "Permission denied" >&2; exit 1; }
            for f in ./* ./.[!.]* ./..?*; do
              if [ -L "$f" ]; then k=l
              elif [ -d "$f" ]; then k=d
              elif [ -f "$f" ]; then k=f
              else continue
              fi
              meta=$(stat -c '%s %Y' "$f" 2>/dev/null)
              printf '%s\000%s\000%s\000' "$k" "$meta" "${f#./}"
            done
            """#
        }
        return argv + ["sh", "-c", script, target?.id ?? "list"] + components
    }
}
