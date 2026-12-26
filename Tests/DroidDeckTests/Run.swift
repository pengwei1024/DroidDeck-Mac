import Foundation

@main struct Run {
    static func main() async throws {
        var count = 0
        func check(_ condition: Bool,_ description: String) {
            precondition(condition,description)
            count += 1
            print("OK  \(description)")
        }
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let tools = Tools(adb:root.appendingPathComponent("adb"),scrcpy:root,assets:root)
        let client = Client(tools:tools,serial:"ABC")
        let devices = Device.parse(String(decoding:try await tools.run(["devices","-l"]),as:UTF8.self))
        check(devices.count == 2 && devices[0].model == "Pixel 8" && devices[0].ready && !devices[1].ready, "device selection + unauthorized")
        let reconnected = Device.parse("ABC device model:Pixel_8 transport_id:2")
        check(devices[0].transportID == 1 && devices[0] != reconnected.first, "detect reconnect with same serial")
        check(Device.parse("List of devices attached\n").isEmpty,"empty device list")
        check(Activity.parse("topResumedActivity=ActivityRecord{213 u0 org.example/.MainActivity t4}")?.name == "org.example.MainActivity","relative activity")
        check(Activity.parse("mCurrentFocus=Window{ff u0 org.example/org.example.Test$Inner}")?.name == "org.example.Test$Inner","window fallback")
        check(Activity.parse("mResumedActivity=null") == nil,"no foreground")
        let info = Info("14\n34\nGoogle\nPhysical size: 1080x2400\nOverride size: 900x2000\n  level: 86\n")
        check(info.release == "14" && info.size == "900 × 2000" && info.battery == "86%","device details")
        check(try await client.activity()?.name == "org.example.MainActivity","dumpsys integration")
        let props = try await client.properties()
        check(props.count == 2 && props.last?.readOnly == true && props.first?.value == "value [z]","getprop parsing")
        check(!Client.writable("ro.boot.foo","x") && !Client.writable("ctl.start","x") && !Client.writable("x;echo","x"),"protected keys")
        let value = "value ' with \"quotes\", $HOME and $(echo fail)!"
        try await client.set("debug.abc",value:value)
        check(try await client.text(["getprop","debug.abc"]) == value,"setprop exact quoting and read-back")
        do { try await client.set("debug.reject",value:"rejected"); fatalError("accepted failed set") }
        catch { check(error.localizedDescription.contains("未生效"),"read-back mismatch") }
        let path = Path(package:"org.example")
        let list = try await client.list(path)
        check(list.count == 4 && list.first?.folder == true && list.contains(where:\.link),"debug run-as listing incl. hidden files and links")
        guard let item = list.first(where:{$0.id.hasPrefix("file")}) else { fatalError("bad file list") }
        let output = root.appendingPathComponent("download.bin")
        try await client.export(path,item,to:output)
        let bytes = try Data(contentsOf:output)
        check(try bytes.count == 1048576 && bytes == (try Data(contentsOf:root.appendingPathComponent("private").appendingPathComponent(item.id))),"streaming 1 MiB binary export with quoted filename")
        let child = Path(package:path.package,components:[list[0].id])
        let nested = try await client.list(child)
        check(nested.count == 1 && nested[0].id == "db.sqlite","nested folder")
        let tar = root.appendingPathComponent("export.tar")
        try await client.export(path,list[0],to:tar)
        let names = try await Runner.run(URL(fileURLWithPath:"/usr/bin/tar"),["-tf",tar.path],timeout:5)
        check(String(decoding:names,as:UTF8.self).contains("db.sqlite"),"directory archive")
        do { _ = try await client.list(Path(package:"org.release")); fatalError("release accepted") }
        catch { check(error.localizedDescription.contains("debuggable"),"release access denied") }
        do { _ = try Path(package:"org.example",components:[".."]).command(); fatalError("traversal allowed") }
        catch { check(true,"reject traversal") }
        do { _ = try path.command(list.first(where:\.link)); fatalError("link followed") }
        catch { check(true,"reject symlinks") }
        check(try Entry.parse(Data()).isEmpty,"empty directory")
        let binary = try await client.shell(["screencap","-p"])
        check(binary.starts(with:[137,80,78,71,13,10,26,10]),"PNG stream")
        do { _ = try await Runner.run(URL(fileURLWithPath:"/bin/sleep"),["5"],timeout:0.15); fatalError("timeout failed") }
        catch { check(error.localizedDescription.contains("超时"),"process timeout") }
        try await checkStorage(client, root, check)
        print("PASS  \(count) checks")
    }
}
