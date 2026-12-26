import Foundation

func checkStorage(_ client: Client, _ root: URL, _ check: (Bool, String) -> Void) async throws {
    let fm = FileManager.default
    @Sendable func local(_ name: String) -> URL { root.appendingPathComponent(name) }
    func mkdir(_ name: String) throws { try fm.createDirectory(at: local(name), withIntermediateDirectories: true) }
    func reject(_ label: String, _ work: () async throws -> Void) async {
        do { try await work(); fatalError(label) } catch { check(true, label) }
    }
    let shared = Path(), card = Path(root: "/storage/AC57-1EE4")
    try mkdir("sdcard")
    try mkdir("storage/AC57-1EE4")
    try mkdir("storage/not-a-card")
    let volumes = try await client.volumes()
    check(volumes.map(\.id) == [shared.root,card.root] && volumes.allSatisfy { ($0.total ?? 0) > 0 && $0.free != nil }, "shared and removable volumes, capacity and filtering")
    let odd = "-汉字 ' ;$(touch BAD) \n dir"
    try await client.createFolder(card, name: odd)
    let folder = try await client.list(card).first!
    try await client.rename(card, folder, to: "照片")
    let photos = Path(components:["照片"],root:card.root)
    check(folder.id == odd && folder.folder && !fm.fileExists(atPath:local("storage/AC57-1EE4/BAD").path) && photos.displayPath == "/storage/AC57-1EE4/照片", "safe folder creation and rename with unusual names")
    try mkdir("source/empty/child")
    let bytes = try Data(contentsOf:local("download.bin"))
    try bytes.write(to:local("source/" + odd))
    try Data().write(to:local("source/.hidden"))
    let signal = Progress(totalUnitCount:1)
    try await client.upload(local("source"), into: photos, as: "tree") { if $0 == 0.37 { signal.completedUnitCount = 1 } }
    let tree = try await client.list(photos).first!
    let target = local("restored")
    try await client.download(photos, tree, to:target)
    check(try Data(contentsOf:target.appendingPathComponent(odd)) == bytes && fm.fileExists(atPath:local("restored/empty/child").path)
          && fm.fileExists(atPath:local("restored/.hidden").path) && tree.folder, "folder transfer preserves binaries, hidden items and empty subdirectories")
    check(signal.isFinished, "adb sync progress via stderr terminal")
    await reject("upload collision") { try await client.upload(local("source"), into:photos, as:"tree") }
    await reject("download collision") { try await client.download(photos, tree, to:target) }
    try await client.upload(local("download.bin"), into:shared, as:odd)
    let file = try await client.list(shared).first!
    try await client.download(shared, file, to:local("saved.bin"))
    check(try Data(contentsOf:local("saved.bin")) == bytes, "binary file transfer with a custom name")
    try await client.paste(photos,tree,into:photos,move:false,as:"second")
    let second = try await client.list(photos).first { $0.id == "second" }!
    try await client.paste(photos,second,into:card,move:true)
    await reject("move collision") { try await client.paste(photos,tree,into:card,move:true,as:"second") }
    await reject("recursive copy") { try await client.paste(photos,tree,into:Path(components:["照片","tree"],root:card.root),move:false) }
    await reject("cross-volume move") { try await client.paste(photos,tree,into:shared,move:true) }
    try mkdir("sdcard/照片/tree")
    let onOtherVolume = Path(components:["照片","tree"])
    try await client.paste(photos,tree,into:onOtherVolume,move:false)
    try await client.paste(shared,file,into:photos,move:false,as:"copied.bin")
    check(try Data(contentsOf:local("sdcard/照片/tree/tree/" + odd)) == bytes &&
          Data(contentsOf:local("storage/AC57-1EE4/照片/copied.bin")) == bytes, "cross-volume directory and file copy")
    try fm.removeItem(at:local("sdcard/照片"))
    check(try Data(contentsOf:local("storage/AC57-1EE4/second/" + odd)) == bytes, "on-device copy and move")
    try await client.delete(card,second)
    try await client.delete(shared,file)
    check(try await client.list(card).count == 1, "delete populated folder and regular file")
    await reject("reject parent traversal") { try await client.createFolder(shared,name:"..") }
    await reject("reject lookalike storage root") { try await client.createFolder(Path(root:card.root+"/.."),name:"unsafe") }
    await reject("reject private writes") { try await client.createFolder(Path(package:"org.example"),name:"unsafe") }
    try fm.createSymbolicLink(atPath:local("sdcard/link").path, withDestinationPath:local("private").path)
    await reject("reject symlink as parent") { try await client.createFolder(Path(components:["link"]),name:"unsafe") }
    await reject("reject direct symlink upload") { try await client.upload(local("sdcard/link"),into:card) }
    await reject("reject nested symlink upload") { try await client.upload(local("sdcard"),into:card) }
    try fm.createSymbolicLink(atPath:local("storage/AC57-1EE4/照片/tree/link").path,withDestinationPath:"..")
    await reject("reject nested device link before pull") { try await client.download(photos,tree,to:local("unsafe")) }
    try Data().write(to:local("bad-transfer"))
    await reject("verify staged size") { try await client.upload(local("download.bin"),into:shared) }
    try fm.removeItem(at:local("bad-transfer"))
    try Data().write(to:local("slow-transfer"))
    let started = Progress(totalUnitCount:1)
    let task = Task { try await client.upload(local("download.bin"),into:shared) { if $0 > 0 { started.completedUnitCount = 1 } } }
    for _ in 0..<60 where !started.isFinished { try await Task.sleep(for:.milliseconds(50)) }
    check(started.isFinished, "receive progress during transfer")
    task.cancel()
    do { try await task.value; fatalError("cancel ignored") } catch is CancellationError {}
    try fm.removeItem(at:local("slow-transfer"))
    check(try await client.list(shared).map(\.id) == ["link"], "interrupted and cancelled uploads leave no partial files")
    for i in 0..<220 { try Data(repeating:7,count:i).write(to:local("sdcard/file\(i)")) }
    let batch = try await client.list(shared)
    check(batch.count == 221 && batch.first { $0.id == "file198" }?.size == 198, "batched metadata over multiple chunks")
    try fm.removeItem(at:local("sdcard/link"))
    try Data().write(to:local("corrupt-child"))
    await reject("verify each nested file size") { try await client.upload(local("sdcard"),into:card,as:"large") }
    try fm.removeItem(at:local("corrupt-child"))
    try await client.upload(local("sdcard"),into:card,as:"large")
    let large = try await client.list(card).first { $0.id == "large" }!
    try await client.download(card,large,to:local("saved-tree"))
    check(try Data(contentsOf:local("saved-tree/file198")).count == 198, "batched recursive transfer")
    try await client.upload(local("source/empty/child"),into:card,as:"empty")
    let empty = try await client.list(card).first { $0.id == "empty" }!
    try await client.download(card,empty,to:local("saved-empty"))
    check(try fm.contentsOfDirectory(atPath: local("saved-empty").path).isEmpty, "empty root directory in both directions")
    await reject("reject truncated metadata") { _ = try Entry.parse(Data("81a4 4 10\n81a4 3 11\0./a\0".utf8)) }
}
