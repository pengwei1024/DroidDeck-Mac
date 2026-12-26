import Foundation

@main @MainActor
struct FileBrowserTests {
    static func main() async throws {
        let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let root = fixtures.appendingPathComponent("browser-" + UUID().uuidString)
        let fm = FileManager.default
        func local(_ name: String) -> URL { root.appendingPathComponent(name) }
        func mkdir(_ name: String) throws { try fm.createDirectory(at: local(name), withIntermediateDirectories: true) }
        func write(_ name: String, _ value: String) throws { try Data(value.utf8).write(to: local(name)) }
        func read(_ name: String) throws -> String { try String(contentsOf: local(name), encoding: .utf8) }

        // Give this suite an independent Android tree and its own transfer switches.
        try mkdir("sdcard/Download")
        defer { try? fm.removeItem(at: root) }
        for item in ["adb", "bin"] {
            try fm.copyItem(at: fixtures.appendingPathComponent(item), to: local(item))
        }
        let card = Path(root: "/storage/DEAD-BEEF")
        let remote = "storage/DEAD-BEEF"
        try mkdir(remote + "/Album.v1")
        try mkdir("private")
        try write("private/db", "private")
        try write(remote + "/.hidden", "hidden")
        try write(remote + "/photo.jpg", "original")
        try write(remote + "/Album.v1/info", "folder")

        let store = Store(tools: Tools(adb: local("adb"), scrcpy: root, assets: root))
        store.devices = [Device(id: "ABC", state: "device", model: "fixture")]
        store.selected = "ABC"
        let files = store.files, client = store.client
        defer { files.invalidate() }
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw Failure("文件管理测试超时 \(store.operation ?? "") \(store.error ?? files.message)")
        }
        func settled() async throws {
            try await wait { !store.busy && !files.loading }
            if let error = store.error { throw Failure(error) }
            if !files.message.isEmpty { throw Failure(files.message) }
            precondition(files.progress == nil && !store.locked)
        }
        func entry(_ name: String) throws -> Entry {
            guard let result = files.entries.first(where: { $0.id == name }) else { throw Failure("找不到 \(name)") }
            return result
        }

        var taken: Set<String> = ["a.txt", "a (2).txt", ".hidden", "album.v1"]
        precondition(FileBrowser.available("A.txt", folder: false, taken: &taken) == "A (3).txt")
        precondition(FileBrowser.available(".hidden", folder: false, taken: &taken) == ".hidden (2)")
        precondition(FileBrowser.available("Album.v1", folder: true, taken: &taken) == "Album.v1 (2)")
        files.refresh(client)
        try await wait { files.volumes.contains { $0.id == card.root } }
        try await settled()
        precondition(files.writable && !files.canBack && files.path == Path())
        let downloads = Path(components: ["Download"])
        files.go(downloads, client)
        files.go(card, client)
        try await settled()
        precondition(files.volume?.id == card.root && files.visible.count == 2)
        files.selection = ["Album.v1", "photo.jpg"]
        precondition(files.selected.count == 2)
        files.query = "PHOTO"
        precondition(files.selected.isEmpty && files.visible.map(\.id) == ["photo.jpg"])
        files.query = ""
        files.showHidden = true
        files.selection = [".hidden"]
        precondition(files.visible.count == 3 && files.selected.count == 1)
        files.showHidden = false
        precondition(files.selected.isEmpty)
        files.step(back: true, client)
        try await settled()
        precondition(files.path == downloads && files.canForward)
        files.step(back: false, client)
        try await settled()
        precondition(files.path == card && !files.canForward)
        store.openFiles("org.example")
        files.refresh(client)
        try await settled()
        precondition(files.isPrivate && !files.writable && files.visible.map(\.id) == ["db"])
        files.resumeShared(client)
        try await settled()
        precondition(files.path == card && !files.canBack && !files.canForward)
        print("OK  storage history, private/shared switch, filters and selection")

        try mkdir("A/Album.v1")
        try mkdir("B")
        try write("A/photo.jpg", "first")
        try write("B/photo.jpg", "second")
        try write("A/Album.v1/nested", "nested")
        let inputs = [local("A/photo.jpg"), local("B/photo.jpg"), local("A/Album.v1")]
        files.upload(inputs, store)
        precondition(store.busy && files.progress?.count == 3 && files.progress?.overall == 0)
        try await settled()
        precondition(files.selection == ["photo (2).jpg","photo (3).jpg","Album.v1 (2)"])
        files.go(Path(components:["Album.v1"],root:card.root),client)
        try await settled()
        files.step(back:true,client)
        try await settled()
        precondition(files.selection == ["Album.v1"])
        let uploaded = try ["photo.jpg", "photo (2).jpg", "photo (3).jpg", "Album.v1 (2)/nested"].map { try read(remote + "/" + $0) }
        precondition(uploaded == ["original", "first", "second", "nested"])
        files.upload([inputs[0], inputs[1]],store,to:try entry("Album.v1"))
        try await settled()
        let drops = try ["photo.jpg", "photo (2).jpg"].map { try read(remote + "/Album.v1/" + $0) }
        precondition(drops == ["first", "second"])
        print("OK  drop onto a subfolder reserves distinct names in the target")
        try mkdir("out/Album.v1")
        try write("out/photo.jpg", "Mac original")
        files.download(try [entry("photo.jpg"), entry("photo (3).jpg"), entry("Album.v1")], into: local("out"), store: store)
        try await settled()
        let downloaded = try ["photo.jpg", "photo (2).jpg", "photo (3).jpg", "Album.v1 (2)/info"].map { try read("out/" + $0) }
        precondition(downloaded == ["Mac original", "original", "second", "folder"])
        files.upload([local("missing"), inputs[0]], store)
        try await wait { !store.busy && !files.loading }
        precondition(store.error?.contains("missing") == true && files.progress == nil)
        store.error = nil
        _ = try entry("photo (4).jpg")
        print("OK  batch transfers keep both copies, including folders, and continue after individual failures")

        files.saveName("New", original: nil, store: store)
        try await settled()
        files.saveName("Renamed", original: try entry("New"), store: store)
        try await settled()
        files.selection = ["Renamed", "photo (4).jpg"]
        files.remove(files.selected, store)
        try await settled()
        precondition(files.selection.isEmpty && files.entries.allSatisfy { !["New","Renamed","photo (4).jpg"].contains($0.id) })
        let before = files.entries.map(\.id)
        try write("slow-transfer", "")
        files.upload(inputs, store)
        try await wait { files.progress?.fraction == 0.37 }
        precondition(files.progress?.overall == 0.37 / 3)
        files.cancel()
        precondition(files.progress?.cancelled == true)
        try await settled()
        precondition(files.entries.map(\.id) == before)
        print("OK  new folder, rename, batch delete, progress, cancellation and staging cleanup")

        var callbacks = [Bool]()
        for i in 0..<2 {
            files.promise(try entry("photo.jpg"), path: card, url: local("out/drag-\(i)"), store: store) {
                callbacks.append($0 is CancellationError)
            }
        }
        precondition(files.progress?.finder == true && files.progress?.count == 2)
        try await wait { files.progress?.fraction == 0.37 }
        files.cancel()
        try await settled()
        let names = try fm.contentsOfDirectory(atPath: local("out").path)
        precondition(callbacks == [true, true] && !names.contains { $0.hasPrefix("drag-") || $0.hasSuffix(".partial") })
        print("PASS  Finder queue resolves active and pending promises on cancellation")
    }
}
