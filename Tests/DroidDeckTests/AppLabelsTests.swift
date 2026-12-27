import Foundation

@main
struct AppLabelsTests {
    static func main() async throws {
        func row(_ id:String, _ name:String) -> String {
            id + "\t" + Data(name.utf8).base64EncodedString()
        }
        let output = [
            "diagnostic line", row("com.android.settings","设置"), row("android","Android OS"),
            row("org.example.gallery","Gallery 2 Beta"), row("org.example.long",String(repeating:"中",count:1024)),
            row("org.example.multiline"," \t应用 📷\r\n名称\norg.example.fake\tZmFrZQ== "),
            row("bad;id","Bad"), row("org.example.none"," \t"), row("org.example.zero","A\0B"),
            row("org.example.duplicate","Name"), row("org.example.duplicate","Other Name"),
            row("org.example.noLabel","org.example.noLabel"), row("org.example.bidi","Name\u{202E}fake"),
            row("org.example.tooLong",String(repeating:"A",count:1025)),
            "org.example.badUTF8\t/w==", "org.example.badBase64\t@!"
        ].joined(separator:"\r\n")
        let labels = Client.parseAppLabels(output)
        precondition(labels == [
            "com.android.settings":"设置", "android":"Android OS", "org.example.gallery":"Gallery 2 Beta",
            "org.example.long":String(repeating:"中",count:1024),
            "org.example.multiline":"应用 📷 名称 org.example.fake ZmFrZQ=="
        ])
        print("OK  localized and multiline names, invalid and ambiguous entries")
        let packages = """
        package:org.example.gallery
        package:org.example.gallery
        package:com.android.settings
        package:org.example.unlabeled
        package:invalid;name
        """
        let apps = InstalledApp.list(packages,labels:labels)
        precondition(apps.map(\.id) == ["com.android.settings","org.example.gallery","org.example.unlabeled"])
        precondition(apps.filter { $0.matches("设置") }.map(\.id) == ["com.android.settings"])
        precondition(apps.filter { $0.matches("2 beta") }.map(\.id) == ["org.example.gallery"])
        precondition(apps.filter { $0.matches("EXAMPLE.") }.count == 2)
        precondition(apps.last?.label == nil && apps.allSatisfy { $0.matches("") })
        print("OK  name and package filters, duplicate lines, package fallback")

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:dir) }
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        let adb = file("adb")
        try #"""
        #!/bin/bash
        set -eu
        cd "$(dirname "$0")"
        [[ $# == 5 && $1 == '-s' && $2 == ABC ]]
        if [[ $3 == push ]]; then
            [[ "$4" == */app-labels.dex && "$5" =~ ^/data/local/tmp/droiddeck-apps-[0-9A-F-]+\.dex$ ]]
            echo "$5" > remote
            if [[ "$(cat mode)" == push-fail ]]; then exit 4; fi
            exit 0
        fi
        dex="$(cat remote)"
        [[ $3 == shell && $4 == -T ]]
        if [[ "$5" == "'rm' '-f' '$dex'" ]]; then
            rm remote
            exit 0
        fi
        [[ "$5" == "user=\$(am get-current-user) && chmod 0444 $dex && CLASSPATH=$dex exec app_process / com.apkfuns.droiddeck.AppLabels \"\$user\"" ]]
        case "$(cat mode)" in
            ok) cat output ;;
            fail) exit 7 ;;
            slow) touch started; exec sleep 15 ;;
        esac
        """#.write(to:adb,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:adb.path)
        try Data().write(to:file("app-labels.dex"))
        try Data(output.utf8).write(to:file("output"))
        let client = Client(tools:Tools(adb:adb,scrcpy:dir,assets:file("scrcpy")),serial:"ABC")
        try Data("ok".utf8).write(to:file("mode"))
        let fetched = try await client.appLabels()
        precondition(fetched == labels && !fm.fileExists(atPath:file("remote").path))
        for mode in ["push-fail","fail"] {
            try Data(mode.utf8).write(to:file("mode"))
            do { _ = try await client.appLabels(); fatalError("accepted failed request") } catch is Failure {}
            precondition(!fm.fileExists(atPath:file("remote").path))
        }
        try Data("slow".utf8).write(to:file("mode"))
        let task = Task { try await client.appLabels() }
        for _ in 0..<150 where !fm.fileExists(atPath:file("started").path) {
            try await Task.sleep(for:.milliseconds(20))
        }
        precondition(fm.fileExists(atPath:file("started").path))
        task.cancel()
        do { _ = try await task.value; fatalError("accepted cancelled request") } catch is CancellationError {}
        precondition(!fm.fileExists(atPath:file("remote").path))
        print("PASS  names use selected device, current Android user and cleanup on success, failure and cancellation")
    }
}
