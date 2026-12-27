import Foundation

@main
struct APKExportTests {
    static func mustFail(_ message: String, _ operation: () async throws -> Void) async {
        do { try await operation(); fatalError("Unexpected success: \(message)") }
        catch {}
    }

    static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("APK test \(UUID().uuidString)")
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:dir) }
        let adb = dir.appendingPathComponent("adb")
        let fixture = #"""
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")"
        [ "$#" = 5 ] && [ "$1" = -s ] && [ "$2" = ABC ] && [ "$3" = shell ] && [ "$4" = -T ] || exit 1
        base='/data/app/~~hash==/org.example-123==/base.apk'
        split='/data/app/~~hash==/org.example-123==/split_config.arm64_v8a.apk'
        case "$5" in
          "'pm' 'path' '--user' 'current' 'org.example'") cat paths ;;
          "'stat' '-c' '%f %s' '$base'") stat -f '81a4 %z' base.apk ;;
          "'stat' '-c' '%f %s' '$base' '$split'") stat -f '81a4 %z' base.apk split.apk ;;
          "'cat' '$base'") cat base.apk ;;
          "'cat' '$split'")
            case "$(cat mode)" in
              truncated) head -c 10 split.apk ;;
              failed) cat split.apk; exit 1 ;;
              changed) echo "package:$base" > paths; cat split.apk ;;
              *) cat split.apk ;;
            esac ;;
          *) exit 2 ;;
        esac
        """#
        try fixture.write(to:adb,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:adb.path)
        let client = Client(tools:Tools(adb:adb,scrcpy:dir,assets:dir),serial:"ABC")
        let package = "org.example"
        let base = "package:/data/app/~~hash==/org.example-123==/base.apk"
        let split = "\(base)\npackage:/data/app/~~hash==/org.example-123==/split_config.arm64_v8a.apk"
        func write(_ text: String, to name: String) throws {
            try Data(text.utf8).write(to:dir.appendingPathComponent(name))
        }
        let manifest = dir.appendingPathComponent("AndroidManifest.xml")
        for name in ["base.apk","split.apk"] {
            try write("\0\(name)\r\n测试",to:manifest.lastPathComponent)
            _ = try await Runner.run(URL(fileURLWithPath:"/usr/bin/zip"),["-qj",dir.appendingPathComponent(name).path,manifest.path],timeout:10)
        }
        let output = dir.appendingPathComponent("输出 [1]")
        try write(base,to:"paths")
        let one = try await client.apkExport(package)
        precondition(one.fileExtension == "apk" && one.package == package && one.paths.count == 1)
        try write("old",to:output.lastPathComponent)
        try await client.exportAPK(one,to:output)
        let data = try Data(contentsOf:output)
        let original = try Data(contentsOf:dir.appendingPathComponent("base.apk"))
        precondition(data == original)
        print("OK  APK export is byte-identical and replaces an existing file")

        try write(split,to:"paths")
        try write("ok",to:"mode")
        let plan = try await client.apkExport(package)
        precondition(plan.fileExtension == "zip" && plan.paths.count == 2)
        try await client.exportAPK(plan,to:output)
        let unzip = URL(fileURLWithPath:"/usr/bin/unzip")
        let list = try await Runner.run(unzip,["-Z1",output.path],timeout:10)
        precondition(String(decoding:list,as:UTF8.self) == "base.apk\nsplit_config.arm64_v8a.apk\n")
        let extracted = try await Runner.run(unzip,["-p",output.path,"split_config.arm64_v8a.apk"],timeout:10)
        let part = try Data(contentsOf:dir.appendingPathComponent("split.apk"))
        precondition(extracted == part)
        print("OK  split archive preserves original filenames and bytes without nested folders")

        let saved = try Data(contentsOf:output)
        let other = Client(tools:client.tools,serial:"XYZ")
        await mustFail("device change") { try await other.exportAPK(plan,to:output) }
        await mustFail("cancel during transfer") {
            try await Task {
                try await client.exportAPK(plan,to:output) { done,total in
                    precondition(done == 1 && total == 2)
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }.value
        }
        for mode in ["truncated","failed","changed","invalid"] {
            try write(split,to:"paths")
            try write(mode,to:"mode")
            if mode == "invalid" { try write("fake apk",to:"split.apk") }
            await mustFail(mode) { try await client.exportAPK(plan,to:output) }
            let current = try Data(contentsOf:output)
            let contents = try fm.contentsOfDirectory(atPath:dir.path)
            precondition(current == saved && !contents.contains { $0.hasPrefix(".DroidDeck-") })
        }
        print("OK  cancellation, device change, transfer failure and invalid APK preserve the destination")
        await mustFail("bad package") { _ = try await client.apkExport("org.example;ls") }
        for bad in ["","error",base + "\n" + base,base + "\npackage:/data/app/BASE.apk",
                    "package:/data/user/0/org.example/private.apk","package:/data/app/../private.apk",
                    "package:foo.apk",base + ".txt",base + "\nwarning"] {
            try write(bad,to:"paths")
            await mustFail(bad) { _ = try await client.apkExport(package) }
        }
        print("PASS  APK paths fail closed on unexpected, duplicate or unsafe input")
    }
}
