import AppKit
import Combine

@MainActor
final class FileBrowser: ObservableObject {
    @Published private(set) var path: Path? = Path()
    @Published private(set) var volumes = [StorageVolume(id:"/sdcard",total:nil,free:nil)]
    @Published private(set) var entries: [Entry] = [] { didSet { filterEntries() } }
    @Published private(set) var loading = false
    @Published private(set) var message = ""
    @Published var query = "" { didSet { if query != oldValue { selection.removeAll(); filterEntries() } } }
    @Published var showHidden = false { didSet { selection.removeAll(); filterEntries() } }
    @Published var selection = Set<String>() { didSet { updateSelected() } }
    private(set) var visible: [Entry] = []
    private(set) var selected: [Entry] = []
    @Published var package = ""
    @Published var preview: URL?
    @Published private(set) var clipboard: Clipboard?
    @Published private(set) var progress: TransferProgress?
    @Published private(set) var topFolders = [String:Set<String>]()
    private var previous = [Path]()
    private var next = [Path]()
    private var shared = Path()
    private var listing: Task<Void,Never>?
    private var capacity: Task<Void,Never>?
    private var task: Task<Void,Never>?
    private var previewDirectory: URL?
    private var queue = ArraySlice<Job>()

    var isPrivate: Bool { path == nil || path?.package != nil }
    var canBack: Bool { !previous.isEmpty }
    var canForward: Bool { !next.isEmpty }
    var volume: StorageVolume? { volumes.first { $0.id == path?.root } }
    var writable: Bool { !isPrivate && !loading && message.isEmpty }
    private func filterEntries() {
        visible = entries.filter { (showHidden || !$0.id.hasPrefix(".")) && (query.isEmpty || $0.id.localizedCaseInsensitiveContains(query)) }
    }
    private func updateSelected() {
        selected = selection.isEmpty ? [] : visible.filter { selection.contains($0.id) }
    }

    func invalidate() {
        listing?.cancel()
        capacity?.cancel()
        task?.cancel()
        clearPreview()
    }

    func setPrivate(_ name: String) {
        if let path, path.package == nil { shared = path }
        package = name
        previous.removeAll()
        next.removeAll()
        reset(Path.validPackage(name) ? Path(package:name) : nil)
    }

    func resumeShared(_ client: Client) {
        previous.removeAll()
        next.removeAll()
        reset(shared)
        refresh(client)
    }

    func go(_ location: Path, _ client: Client) {
        if let path, location != path {
            previous.append(path)
            next.removeAll()
        }
        let reveal = childReturningFrom(to:location)
        reset(location)
        load(client,selecting:reveal)
    }

    func step(back: Bool, _ client: Client) {
        guard let path else { return }
        guard let target = back ? previous.popLast() : next.popLast() else { return }
        if back { next.append(path) } else { previous.append(path) }
        let reveal = childReturningFrom(to:target)
        reset(target)
        load(client,selecting:reveal)
    }

    private func childReturningFrom(to target: Path) -> Set<String>? {
        guard let path, target.root == path.root, target.package == path.package,
              path.components.count > target.components.count, path.components.starts(with:target.components) else { return nil }
        return [path.components[target.components.count]]
    }

    func refresh(_ client: Client, selecting names: Set<String>? = nil) {
        if !isPrivate {
            capacity?.cancel()
            capacity = Task {
                guard let result = try? await client.volumes(), !Task.isCancelled else { return }
                volumes = result
            }
        }
        load(client,selecting:names)
    }

    private func reset(_ target: Path?) {
        listing?.cancel()
        if target != path { entries = []; query = ""; selection.removeAll() }
        path = target
        message = ""
        loading = false
    }

    private func load(_ client: Client, selecting names: Set<String>?) {
        listing?.cancel()
        guard let path else { return }
        loading = true
        message = ""
        listing = Task {
            defer { if !Task.isCancelled { loading = false } }
            do {
                let result = try await client.list(path)
                guard !Task.isCancelled else { return }
                if path.package == nil && path.components.isEmpty {
                    topFolders[path.root] = Set(result.filter(\.folder).map(\.id))
                }
                entries = result
                selection = (names ?? selection).intersection(visible.map(\.id))
            } catch {
                guard !Task.isCancelled else { return }
                entries = []
                selection.removeAll()
                message = error.localizedDescription
            }
        }
    }

    struct Clipboard {
        let source: Path
        let items: [Entry]
        let move: Bool
        let change: Int
    }

    func copy(_ items: [Entry], move: Bool, store: Store) {
        guard let path, writable, !items.isEmpty, !items.contains(where:\.link) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(items.map { path.displayPath + "/" + $0.id }.joined(separator:"\n"),forType:.string)
        clipboard = Clipboard(source:path,items:items,move:move,change:board.changeCount)
        store.toast("已选择 \(items.count) 项，请进入目标目录粘贴")
    }

    func clearClipboard() { clipboard = nil }

    func checkClipboard() {
        if let clipboard, clipboard.change != NSPasteboard.general.changeCount { clearClipboard() }
    }

    func paste(_ store: Store) {
        guard let path, writable else { return }
        let board = NSPasteboard.general
        guard let clip = clipboard, clip.change == board.changeCount else {
            clipboard = nil
            let files = board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
            if files.isEmpty { store.toast("剪贴板中没有可粘贴的文件") }
            else { upload(files,store) }
            return
        }
        guard !clip.move || clip.source.root == path.root else { store.error = "不同存储卷之间请使用复制，确认文件完整后再删除原件。"; return }
        guard !clip.move || path != clip.source else { store.toast("项目已在当前目录"); return }
        var taken = Set(entries.map { $0.id.lowercased() })
        let jobs = clip.items.map { item in
            let name = Self.available(item.id, folder:item.folder, taken:&taken)
            return Job(name:name) { c,_ in try await c.paste(clip.source,item,into:path,move:clip.move,as:name) }
        }
        if clip.move { clipboard = nil }
        submit(jobs, title:clip.move ? "移动" : "复制", store:store, reload:true, reveal:true)
    }

    // Reserve names across the entire selection, including two files picked from
    // different Finder folders. The final write still checks for races.
    static func available(_ original: String, folder: Bool, taken: inout Set<String>) -> String {
        let suffix = folder ? "" : (original as NSString).pathExtension
        let stem = suffix.isEmpty ? original : (original as NSString).deletingPathExtension
        var candidate = original, count = 2
        while !taken.insert(candidate.lowercased()).inserted {
            candidate = stem + " (\(count))" + (suffix.isEmpty ? "" : "." + suffix)
            count += 1
        }
        return candidate
    }

    func upload(_ urls: [URL], _ store: Store, to folder: Entry? = nil) {
        guard var destination = path, writable, !urls.isEmpty else { return }
        if let folder {
            guard folder.folder && !folder.link else { return }
            destination.components.append(folder.id)
        }
        let target = destination
        // When dropping onto a subfolder, fetch its names once, inside the
        // device-locked batch. All subsequent jobs share the reservations.
        var readNames = folder == nil
        var taken = readNames ? Set(entries.map { $0.id.lowercased() }) : Set<String>()
        let jobs = urls.map { url in
            Job(name:url.lastPathComponent) { c,report in
                if !readNames {
                    taken = Set(try await c.list(target).map { $0.id.lowercased() })
                    readNames = true
                }
                let name = Self.available(url.lastPathComponent,folder:url.hasDirectoryPath,taken:&taken)
                self.progress?.name = name
                try await c.upload(url,into:target,as:name,progress:report)
            }
        }
        submit(jobs,title:"上传",store:store,reload:true,reveal:folder == nil)
    }

    func download(_ items: [Entry], into directory: URL, store: Store) {
        guard let path, !isPrivate else { return }
        var taken = Set<String>()
        let jobs = items.map { entry -> Job in
            var name = Self.available(entry.id,folder:entry.folder,taken:&taken)
            while FileManager.default.fileExists(atPath:directory.appendingPathComponent(name).path) {
                name = Self.available(entry.id,folder:entry.folder,taken:&taken)
            }
            let url = directory.appendingPathComponent(name)
            return Job(name:name, output:url) { c,report in try await c.download(path,entry,to:url,progress:report) }
        }
        submit(jobs,title:"下载",store:store)
    }

    func promise(_ entry: Entry, path: Path, url: URL, store: Store, done: @escaping (Error?) -> Void) {
        let job = Job(name:entry.id, output:url, done:done) { c,report in
            try await c.download(path,entry,to:url,progress:report)
        }
        if let task, progress?.finder == true, !task.isCancelled {
            queue.append(job)
            progress?.count += 1
        } else { submit([job],title:"下载",store:store) }
    }

    func remove(_ items: [Entry], _ store: Store) {
        guard let path, writable else { return }
        let jobs = items.map { item in Job(name:item.id) { c,_ in try await c.delete(path,item) } }
        submit(jobs,title:"删除",store:store,reload:true)
    }

    func saveName(_ name: String, original: Entry?, store: Store) {
        guard let path, writable else { return }
        let job = Job(name:name) { c,_ in
            if let original { try await c.rename(path,original,to:name) }
            else { try await c.createFolder(path,name:name) }
        }
        submit([job],title:original == nil ? "新建文件夹" : "重命名",store:store,reload:true,reveal:true)
    }

    func clearPreview() {
        preview = nil
        if let url = previewDirectory { try? FileManager.default.removeItem(at:url) }
        previewDirectory = nil
    }

    func quickLook(_ entry: Entry, store: Store) {
        guard let path, !entry.folder, !entry.link, Path.valid(entry.id) else { return }
        clearPreview()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DroidDeck-\(UUID().uuidString)")
        let file = folder.appendingPathComponent(entry.id)
        let job = Job(name:entry.id) { [weak self] c,report in
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            do {
                if path.package == nil { try await c.download(path,entry,to:file,progress:report) }
                else { try await c.export(path,entry,to:file) }
                try Task.checkCancellation()
                guard let self, store.page == .files else { throw CancellationError() }
                self.previewDirectory = folder
                self.preview = file
            } catch {
                try? FileManager.default.removeItem(at:folder)
                throw error
            }
        }
        submit([job],title:"预览",store:store)
    }

    struct TransferProgress {
        let id = UUID()
        var name: String
        var index: Int
        var count: Int
        var fraction = 0.0
        let finder: Bool
        var cancelled = false
        var overall: Double { (Double(index) + fraction) / Double(count) }
    }
    typealias Report = @Sendable (Double) -> Void
    private struct Job {
        let name: String
        var output: URL? = nil
        var done: ((Error?) -> Void)? = nil
        let run: @MainActor (Client, @escaping Report) async throws -> Void
    }

    func cancel() {
        progress?.cancelled = true
        task?.cancel()
    }

    private func submit(_ jobs: [Job], title: String, store: Store, reload: Bool = false, reveal: Bool = false) {
        guard let first = jobs.first else { return }
        guard store.files === self, !store.busy, store.ready else {
            jobs.forEach { $0.done?(Failure("设备已切换或正在忙。")) }
            return
        }
        let client = store.client, origin = path
        store.operation = "正在" + title
        queue = jobs[...]
        let finder = first.done != nil
        progress = TransferProgress(name:first.name,index:0,count:jobs.count,finder:finder)
        task = Task {
            var completed = 0, errors = [String](), names = Set<String>()
            defer {
                for job in queue { job.done?(CancellationError()) }
                queue = []
                progress = nil
                task = nil
                store.operation = nil
                if reload && store.files === self {
                    refresh(client,selecting:path == origin && !names.isEmpty ? names : nil)
                }
            }
            while !queue.isEmpty && !Task.isCancelled {
                let item = queue.removeFirst(), index = completed + errors.count
                progress = TransferProgress(name:item.name,index:index,count:index+1+queue.count,finder:finder)
                do {
                    let current = progress?.id
                    try await item.run(client) { value in
                        Task { @MainActor [weak self] in
                            if self?.progress?.id == current { self?.progress?.fraction = value }
                        }
                    }
                    if reveal { names.insert(progress?.name ?? item.name) }
                    completed += 1
                    item.done?(nil)
                } catch {
                    item.done?(error)
                    if error is CancellationError { break }
                    errors.append("\(item.name)  ·  \(error.localizedDescription)")
                }
            }
            if !errors.isEmpty {
                store.error = "\(title)完成 \(completed) 项，失败 \(errors.count) 项\n" + errors.prefix(4).joined(separator:"\n")
            } else if Task.isCancelled { store.toast("已取消\(title)，已完成 \(completed) 项") }
            else if title != "预览" {
                let destination = completed > 1 ? first.output?.deletingLastPathComponent() : first.output
                store.toast(completed == 1 ? "\(title)完成 · \(progress?.name ?? first.name)" : "\(title)完成 · \(completed) 项",file:finder ? nil : destination)
            }
        }
    }
}
