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
    // A quick reconnect may keep the same serial between two scans.
    var transportID: UInt64? = nil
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
            let transportID = fields.dropFirst(2).first { $0.hasPrefix("transport_id:") }
                .flatMap { UInt64($0.dropFirst("transport_id:".count)) }
            return Device(id: fields[0], state: fields[1], model: name ?? fields[0], transportID:transportID)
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
    // Each batch contains one stat line per item, then the same number of
    // NUL-delimited names. No splitting filenames on whitespace or newlines.
    static func parse(_ raw: Data, recursive: Bool = false) throws -> [Entry] {
        let malformed = Failure("无法解析文件列表。")
        guard raw.isEmpty || raw.last == 0 else { throw malformed }
        let fields = raw.split(separator: 0)
        var index = 0, result = [Entry]()
        var names = Set<String>()
        while index < fields.count {
            let stats = String(decoding: fields[index], as: UTF8.self).split(separator:"\n")
            index += 1
            guard !stats.isEmpty && index + stats.count <= fields.count else { throw malformed }
            for line in stats {
                defer { index += 1 }
                let values = line.split(separator:" ")
                guard values.count == 3, let mode = Int(values[0], radix:16),
                      let bytes = Int64(values[1]), bytes >= 0 else { throw malformed }
                let field = fields[index]
                guard field.starts(with:"./".utf8), let name = String(data:field.dropFirst(2), encoding:.utf8) else {
                    if recursive { throw malformed }
                    continue
                }
                guard recursive ? name.components(separatedBy:"/").allSatisfy(Path.valid) : Path.valid(name) else {
                    throw malformed
                }
                let kind: String
                switch mode & 0xf000 {
                case 0x4000: kind = "d"
                case 0x8000: kind = "f"
                case 0xa000 where !recursive: kind = "l"
                default:
                    if recursive { throw Failure("文件夹内含有链接或特殊文件：\(name)") }
                    continue
                }
                // A Swift String selection cannot distinguish canonically equivalent names.
                guard recursive || names.insert(name).inserted else { throw Failure("目录中有无法区分的同名项目。") }
                result.append(Entry(id:name, kind:kind, size:bytes, date:Double(values[2]).map(Date.init(timeIntervalSince1970:))))
            }
        }
        if recursive { return result }
        return result.sorted { $0.folder != $1.folder ? $0.folder : $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }
}

struct Path: Equatable {
    var package: String? = nil
    var components: [String] = []
    var root = "/sdcard"
    var displayPath: String { ([package ?? root] + components).joined(separator: "/") }
    static func validRoot(_ path: String) -> Bool {
        // Portable FAT/exFAT and UUID-style volumes only, never /storage/emulated or /storage/self.
        path == "/sdcard" || path.range(of: #"\A/storage/(?:[a-fA-F0-9]{4}-[a-fA-F0-9]{4}|[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12})\z"#, options: .regularExpression) != nil
    }
    static func valid(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(0x2f) && !name.utf8.contains(0)
    }
    static func validPackage(_ s: String) -> Bool {
        s.range(of: #"\A[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)*\z"#, options: .regularExpression) != nil
    }
    // Validate every component on-device as well as locally. Only /sdcard itself
    // may be a link, as it normally points at the active user's shared storage.
    func directoryScript() throws -> String {
        guard Self.validRoot(root), components.allSatisfy(Self.valid) else { throw Failure("无效的存储路径。") }
        var steps = [String]()
        if package == nil {
            if root != "/sdcard" { steps.append("[ ! -L \(Client.quoted(root)) ] || exit 1") }
            steps.append("cd \(Client.quoted(root)) || exit 1")
        }
        for component in components {
            let arg = Client.quoted("./" + component)
            steps.append("[ ! -L \(arg) ] && cd \(arg) || exit 1")
        }
        return steps.joined(separator: "\n") + "\n"
    }
    // One stat invocation per batch, including in directories with thousands of photos.
    static func listingScript(recursive: Bool) -> String {
        let paths = recursive ? #""$@""# : "./* ./.[!.]* ./..?*"
        let batches = #"""
        batch() {
          if stats=$(stat -c '%f %s %Y' "$@" 2>/dev/null); then
            printf '%s\000' "$stats" "$@" || exit 1
          else
            for file do
              if meta=$(stat -c '%f %s %Y' "$file" 2>/dev/null); then
                printf '%s\000' "$meta" "$file" || exit 1
              elif [ "$0" = tree ]; then
                printf 'error\000'
                exit 1
              fi
            done
          fi
        }
        # Expand the input before repurposing $@. Even find -exec {} + can pass
        # enough files to exceed the single-argument limit for printf's metadata.
        first=1
        for f in \#(paths); do
          if [ "$first" = 1 ]; then set --; first=0; fi
          if [ "$0" != tree ]; then [ -e "$f" ] || [ -L "$f" ] || continue; fi
          set -- "$@" "$f"
          if [ "$#" -eq 96 ]; then batch "$@"; set --; fi
        done
        [ "$#" -eq 0 ] || batch "$@"
        """#
        if recursive {
            return "exec find . -mindepth 1 -exec sh -c \(Client.quoted(batches)) tree '{}' +"
        }
        return "[ -r . ] && [ -x . ] || { echo 'Permission denied' >&2; exit 1; }\n" + batches
    }
    func command(_ target: Entry? = nil) throws -> [String] {
        var argv = [String]()
        if let package {
            guard Self.validPackage(package) else { throw Failure("请输入有效的调试包名。") }
            argv = ["run-as", package]
        }
        guard target.map({ Self.valid($0.id) && !$0.link }) ?? true else {
            throw Failure("无效路径或不支持的链接。")
        }
        var script = try directoryScript()
        if let target {
            script += "\n[ ! -L \"./$0\" ] || exit 1\n"
            script += target.folder ? #"exec tar -cf - "./$0""# : #"exec cat "./$0""#
        } else {
            script += Self.listingScript(recursive:false)
        }
        return argv + ["sh", "-c", script, target?.id ?? "list"]
    }
}
