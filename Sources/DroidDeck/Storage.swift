import Foundation

struct StorageVolume: Identifiable, Hashable {
    let id: String
    let total: Int64?
    let free: Int64?
    var name: String { id == "/sdcard" ? "内部存储" : "SD 卡 · " + String(id.dropFirst("/storage/".count)) }
}

private extension Path {
    func shared() throws -> String {
        guard package == nil else { throw Failure("应用私有目录仅支持浏览和导出。") }
        return try directoryScript()
    }
    func existing(_ entry: Entry) throws -> String {
        guard Self.valid(entry.id), !entry.link else { throw Failure("无效名称或不支持的链接。") }
        let file = Client.quoted("./" + entry.id)
        return try shared() + """
        [ ! -L \(file) ] && [ \(entry.folder ? "-d" : "-f") \(file) ] || { echo '项目已变更，请刷新后重试。' >&2; exit 1; }

        """
    }
    func available(_ name: String) throws -> String {
        guard Self.valid(name) else { throw Failure("文件名无效。") }
        let file = Client.quoted("./" + name)
        return try shared() + """
        [ ! -e \(file) ] && [ ! -L \(file) ] || { echo '目标位置已有同名项目。' >&2; exit 1; }

        """
    }
}

extension Client {
    func volumes() async throws -> [StorageVolume] {
        let data = try await shell(["sh", "-c", #"""
        for d in /sdcard /storage/*-*; do
          [ -d "$d" ] && [ -r "$d" ] || continue
          [ "$d" = /sdcard ] || [ ! -L "$d" ] || continue
          printf '%s\000' "${d##*/}"
          df -k "$d" 2>/dev/null | tail -n 1
          printf '\000'
        done
        """#])
        let fields = String(decoding: data, as: UTF8.self).components(separatedBy: "\0")
        var volumes = [StorageVolume]()
        for i in stride(from: 0, to: fields.count - 1, by: 2) {
            let root = fields[i] == "sdcard" ? "/sdcard" : "/storage/" + fields[i]
            guard Path.validRoot(root) else { continue }
            let stats = fields[i+1].split(whereSeparator: \.isWhitespace)
            func bytes(_ n: Int) -> Int64? {
                guard stats.indices.contains(n), let kb = Int64(stats[n]), kb >= 0, kb <= Int64.max / 1024 else { return nil }
                return kb * 1024
            }
            volumes.append(StorageVolume(id: root, total: bytes(1), free: bytes(3)))
        }
        if !volumes.contains(where: { $0.id == "/sdcard" }) {
            volumes.insert(StorageVolume(id: "/sdcard", total: nil, free: nil), at: 0)
        }
        return volumes
    }

    func createFolder(_ path: Path, name: String) async throws {
        try await text(["sh", "-c", try path.available(name) + #"exec mkdir "./$0""#, name])
    }

    func rename(_ path: Path, _ entry: Entry, to name: String) async throws {
        try await paste(path, entry, into: path, move: true, as: name)
    }

    func delete(_ path: Path, _ entry: Entry) async throws {
        let command = entry.folder ? #"exec rm -r "./$0""# : #"exec rm "./$0""#
        _ = try await shell(["sh", "-c", try path.existing(entry) + command, entry.id], timeout: 600)
    }

    func paste(_ source: Path, _ entry: Entry, into destination: Path, move: Bool, as name: String? = nil) async throws {
        let sameVolume = source.root == destination.root
        guard sameVolume || !move else { throw Failure("跨存储卷仅支持复制。") }
        let folders = source.components + [entry.id]
        if sameVolume && entry.folder && destination.components.map({ $0.lowercased() }).starts(with: folders.map({ $0.lowercased() })) {
            throw Failure("不能放到自身或子文件夹内。")
        }
        let original = source.displayPath + "/" + entry.id
        let target = name ?? entry.id
        if move {
            let script = try source.existing(entry) + destination.available(target) + Self.moveScript
            try await text(["sh", "-c", script, original, target])
        } else {
            let expected = try await remoteTree(source, entry)
            try await staged(destination, name: target, expected: expected) { temp in
                let script = try source.existing(entry) + #"exec cp -RP "./$0" "$1""#
                _ = try await shell(["sh", "-c", script, entry.id, temp.displayPath + "/item"], timeout: 3600)
            }
        }
    }

    // Staging on the destination volume avoids both partial results and directory merges.
    // mv -n can exit successfully after skipping a conflict, so check that the source disappeared.
    private static let moveScript = #"""
    mv -n "$0" "./$1" || exit 1
    [ ! -e "$0" ] || { echo '目标位置已有同名项目。' >&2; exit 1; }
    """#

    private func staged(_ path: Path, name: String, expected: Tree, work: (Path) async throws -> Void) async throws {
        let stage = ".DroidDeck-\(UUID().uuidString).partial"
        var temp = path
        temp.components.append(stage)
        let check = try path.available(name)
        try await text(["sh", "-c", check + #"exec mkdir "./$0""#, stage])
        do {
            try await work(temp)
            let item = Entry(id:"item", kind:expected.isFolder ? "d" : "f", size:0, date:nil)
            try await expected.verify(remoteTree(temp, item))
            try Task.checkCancellation()
            let commit = try temp.shared() + check + Self.moveScript + "\nrmdir " + Self.quoted("./" + stage)
            try await text(["sh", "-c", commit, "./\(stage)/item", name])
        } catch {
            // A cancelled task still needs to remove its own staging directory.
            _ = await Task.detached {
                try? await text(["sh", "-c", try path.shared() + #"exec rm -rf "./$0""#, stage])
            }.value
            throw error
        }
    }

    func upload(_ url: URL, into path: Path, as name: String? = nil,
                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard url.isFileURL, Path.valid(url.lastPathComponent) else { throw Failure("请选取本地文件或文件夹。") }
        let local = try Self.localTree(url)
        progress(0)
        try await staged(path, name: name ?? url.lastPathComponent, expected:local) { temp in
            let remote = temp.displayPath + "/item"
            _ = try await Runner.run(tools.adb, ["-s", serial, "push", url.path, remote], timeout: 86400, progress: progress)
            // Some ADB versions create directories only as a side effect of writing a file.
            let empty = local.emptyFolders
            for index in stride(from: 0, to: empty.count, by: 32) {
                let args = empty[index..<min(index+32, empty.count)].map { $0.isEmpty ? "./item" : "./item/" + $0 }
                try await text(["sh", "-c", try temp.shared() + #"exec mkdir -p "$@""#, "folders"] + args)
            }
        }
        progress(1)
    }

    func download(_ path: Path, _ entry: Entry, to url: URL,
                  progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        guard url.isFileURL, Path.valid(url.lastPathComponent), !FileManager.default.fileExists(atPath: url.path) else {
            throw Failure("目标位置无效或已有同名项目。")
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".DroidDeck-\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: temp) }
        progress(0)
        let remote = try await remoteTree(path, entry)
        let source = path.displayPath + "/" + entry.id
        _ = try await Runner.run(tools.adb, ["-s", serial, "pull", source, temp.path], timeout: 86400, progress: progress)
        try remote.verify(Self.localTree(temp))
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temp, to: url)
        progress(1)
    }

    private struct Tree {
        var isFolder = false
        var fileSize: Int64?
        // -1 denotes a directory. A regular file always has a nonnegative size.
        var paths = [String:Int64]()
        var emptyFolders = [String]()

        func verify(_ other: Tree) throws {
            guard isFolder == other.isFolder, fileSize == other.fileSize, paths == other.paths else {
                throw Failure("传输结果与源文件不符。请检查权限、空间、同名文件或源文件变化。")
            }
        }
    }

    private static func localTree(_ root: URL) throws -> Tree {
        let fm = FileManager.default
        var tree = Tree()
        func visit(_ url: URL, relative: String) throws {
            try Task.checkCancellation()
            let info = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            guard info.isSymbolicLink != true, info.isDirectory == true || info.isRegularFile == true else {
                throw Failure("不支持链接或特殊文件：\(url.lastPathComponent)")
            }
            if relative.isEmpty {
                tree.isFolder = info.isDirectory == true
                if !tree.isFolder { tree.fileSize = info.fileSize.map { Int64($0) } }
            } else {
                guard Path.valid(url.lastPathComponent), tree.paths[relative] == nil else {
                    throw Failure("文件夹中包含无法区分的名称。")
                }
                tree.paths[relative] = info.isDirectory == true ? -1 : Int64(info.fileSize ?? 0)
            }
            guard info.isDirectory == true else { return }
            let children = try fm.contentsOfDirectory(at: url, includingPropertiesForKeys:nil)
            if children.isEmpty { tree.emptyFolders.append(relative) }
            for child in children {
                try visit(child, relative: relative.isEmpty ? child.lastPathComponent : relative + "/" + child.lastPathComponent)
            }
        }
        try visit(root, relative:"")
        return tree
    }

    private func remoteTree(_ path: Path, _ entry: Entry) async throws -> Tree {
        let check = try path.existing(entry)
        if !entry.folder {
            let value = try await text(["sh", "-c", check + #"exec stat -c '%f %s %Y' "./$0""#, entry.id])
            let fields = value.split(separator:" ")
            guard fields.count == 3, let size = Int64(fields[1]) else { throw Failure("无法读取文件大小。") }
            return Tree(fileSize: size)
        }
        // adb pull dereferences links. Reject them before handing the directory to adb.
        let script = check + "cd \"./$0\" || exit 1\n" + Path.listingScript(recursive:true)
        let raw = try await shell(["sh", "-c", script, entry.id], timeout: 180)
        var tree = Tree(isFolder: true)
        for item in try Entry.parse(raw, recursive:true) {
            guard tree.paths[item.id] == nil else { throw Failure("文件夹中包含无法区分的名称。") }
            tree.paths[item.id] = item.folder ? -1 : item.size
        }
        return tree
    }
}
