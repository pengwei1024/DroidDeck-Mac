import Foundation

struct InstalledApp: Identifiable {
    let id: String
    let label: String?

    func matches(_ query: String) -> Bool {
        query.isEmpty || id.localizedCaseInsensitiveContains(query) || label?.localizedCaseInsensitiveContains(query) == true
    }

    static func list(_ packages: String, labels: [String:String]) -> [Self] {
        var seen = Set<String>()
        return packages.split(whereSeparator:\.isNewline).compactMap { line -> Self? in
            let id = String(line.dropFirst(8))
            guard line.hasPrefix("package:"), Path.validPackage(id), seen.insert(id).inserted else { return nil }
            return Self(id:id,label:labels[id])
        }.sorted { $0.id < $1.id }
    }
}

extension Client {
    /// Resolve labels in one pass on the device. The separate pm list remains
    /// authoritative for filtering, selection and all package operations.
    func appLabels() async throws -> [String:String] {
        let dex = tools.assets.deletingLastPathComponent().appendingPathComponent("app-labels.dex")
        guard !serial.isEmpty, FileManager.default.isReadableFile(atPath:dex.path) else {
            throw Failure("无法读取应用名称。")
        }
        let path = "/data/local/tmp/droiddeck-apps-\(UUID().uuidString).dex"
        let command = "user=$(am get-current-user) && chmod 0444 \(path) && "
            + "CLASSPATH=\(path) exec app_process / com.apkfuns.droiddeck.AppLabels \"$user\""
        func removeHelper() async {
            // A cancelled view task must still remove its own temporary copy.
            _ = await Task { try? await shell(["rm","-f",path],timeout:3) }.value
        }
        let raw: Data
        do {
            _ = try await tools.run(["-s",serial,"push",dex.path,path],timeout:15)
            raw = try await tools.run(["-s",serial,"shell","-T",command],timeout:30)
        } catch {
            await removeHelper()
            try Task.checkCancellation()
            throw Failure("读取应用名称失败。")
        }
        await removeHelper()
        try Task.checkCancellation()
        return Self.parseAppLabels(String(decoding:raw,as:UTF8.self))
    }

    static func parseAppLabels(_ output: String) -> [String:String] {
        var labels = [String:String](), seen = Set<String>()
        for line in output.split(whereSeparator:\.isNewline) {
            // Base64 keeps tabs and line breaks in an app's localized label from
            // creating more rows. Only the package ID may identify an app.
            let fields = line.split(separator:"\t",maxSplits:1,omittingEmptySubsequences:false)
            guard fields.count == 2, fields[0].utf8.count <= 255, fields[1].utf8.count <= 4096 else { continue }
            let id = String(fields[0])
            guard Path.validPackage(id), let bytes = Data(base64Encoded:String(fields[1])),
                  let name = String(data:bytes,encoding:.utf8), name.utf16.count <= 1024 else { continue }
            guard seen.insert(id).inserted else { labels[id] = nil; continue }
            let label = name.split(whereSeparator:\.isWhitespace).joined(separator:" ")
            guard !label.isEmpty, label != id,
                  !label.unicodeScalars.contains(where:{ $0.properties.isBidiControl || $0.properties.generalCategory == .control })
            else { continue }
            labels[id] = label
        }
        return labels
    }
}
