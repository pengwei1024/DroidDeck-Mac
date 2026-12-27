import Foundation

struct APKExport: Equatable {
    let package: String
    let paths: [String]
    fileprivate let serial: String
    var fileExtension: String { paths.count == 1 ? "apk" : "zip" }
}

extension Client {
    func apkExport(_ package: String) async throws -> APKExport {
        guard Path.validPackage(package) else { throw Failure("Android 包名无效。") }
        let raw = try await text(["pm","path","--user","current",package])
        let lines = raw.split(whereSeparator: \.isNewline)
        guard !lines.isEmpty else { throw Failure("未找到安装包，请刷新应用列表。") }
        guard raw.utf8.count <= 100_000, lines.count <= 512 else { throw Failure("安装包路径过多或过长。") }
        var names = Set<String>()
        let paths = try lines.map { line -> String in
            let path = String(line.dropFirst("package:".count))
            let parts = path.dropFirst().components(separatedBy:"/")
            guard line.hasPrefix("package:/"), path.utf8.count <= 4096,
                  path.range(of:#"\A/(?:data/app|mnt/expand/[^/]+/app|system|system_ext|product|vendor|odm|oem|apex|cust|my_product|my_region)/"#,options:.regularExpression) != nil,
                  path.rangeOfCharacter(from:.controlCharacters) == nil, !path.contains("\\"),
                  parts.allSatisfy(Path.valid), let name = parts.last, name.lowercased().hasSuffix(".apk"),
                  names.insert(name.lowercased()).inserted else {
                throw Failure("设备返回了无效或重复的安装包路径。")
            }
            return path
        }
        return APKExport(package:package,paths:paths,serial:serial)
    }

    func exportAPK(_ plan: APKExport, to destination: URL,
                   progress: @escaping @Sendable (Int,Int) -> Void = { _,_ in }) async throws {
        guard serial == plan.serial else { throw Failure("设备已切换，请重新导出。") }
        guard destination.isFileURL else { throw Failure("请选择本地保存位置。") }
        let stats = try await text(["stat","-c","%f %s"] + plan.paths)
        let sizes = try stats.split(whereSeparator:\.isNewline).map { line -> Int64 in
            let fields = line.split(separator:" ")
            guard fields.count == 2, let mode = Int(fields[0],radix:16), mode & 0xf000 == 0x8000,
                  let bytes = Int64(fields[1]), bytes > 0 else { throw Failure("无法读取安装包大小或文件类型。") }
            return bytes
        }
        guard sizes.count == plan.paths.count else { throw Failure("安装包文件不完整，请刷新后重试。") }

        let fm = FileManager.default
        let stage = destination.deletingLastPathComponent().appendingPathComponent(".DroidDeck-\(UUID().uuidString)")
        try fm.createDirectory(at:stage,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:stage) }
        var files = [URL]()
        for (index,path) in plan.paths.enumerated() {
            let file = stage.appendingPathComponent((path as NSString).lastPathComponent)
            _ = try await shell(["cat",path],timeout:1800,output:file)
            guard let bytes = try fm.attributesOfItem(atPath:file.path)[.size] as? NSNumber,
                  bytes.int64Value == sizes[index] else { throw Failure("安装包传输不完整，请重新导出。") }
            // Verify the manifest entry and its CRC without extracting untrusted APK contents.
            do {
                _ = try await Runner.run(URL(fileURLWithPath:"/usr/bin/unzip"),["-tqq",file.path,"AndroidManifest.xml"],timeout:60)
            } catch is CancellationError { throw CancellationError() }
            catch { throw Failure("\(file.lastPathComponent) 不是有效的 APK 文件。") }
            files.append(file)
            progress(index+1,plan.paths.count)
        }
        var result = files[0]
        if files.count > 1 {
            result = stage.appendingPathComponent("packages.zip")
            _ = try await Runner.run(URL(fileURLWithPath:"/usr/bin/zip"),
                                     ["-0","-q","-j","-MM","-nw",result.path] + files.map(\.path),timeout:1800)
        }
        guard try await apkExport(plan.package) == plan else { throw Failure("应用已变更，请刷新后重新导出。") }
        try Task.checkCancellation()
        // Both paths are on the same volume. Only a completed export may replace the destination.
        guard Darwin.rename(result.path,destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
        }
    }
}
