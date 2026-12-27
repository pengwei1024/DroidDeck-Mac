import Foundation

@main @MainActor
struct WirelessFormTests {
    static func main() async throws {
        let first = WirelessEndpoint(host:"192.168.0.2",port:40101)
        let next = WirelessEndpoint(host:"192.168.0.3",port:nil)
        var form = WirelessForm()
        precondition(form.target == nil)
        form.suggest(first)
        precondition(form.target == "192.168.0.2:40101")
        form.pairing = true
        precondition(form.port.isEmpty && form.target == nil)
        form.setPort("39001")
        for invalid in ["1234","1234567","12345x","１２３４５６"] {
            form.code = invalid
            precondition(form.target == nil)
        }
        form.code = "012345"
        form.suggest(nil)
        form.suggest(next)
        precondition(form.target == "192.168.0.2:39001")
        form.paired()
        precondition(form.code.isEmpty && form.pairingPort.isEmpty && form.target == "192.168.0.2:40101")
        form.suggest(next)
        precondition(form.host == first.host)
        form.suggest(next,explicit:true)
        precondition(form.target == nil)
        form.setPort("41055")
        form.suggest(first)
        precondition(form.target == "192.168.0.3:41055")
        form.suggest(first,explicit:true)
        precondition(form.target == "192.168.0.2:40101")
        print("OK  separate connection and pairing ports, preserve edits on refresh or disconnect")

        form = WirelessForm()
        form.setPort("30201")
        for character in "10.0.0.7" { form.setHost(form.host + String(character)) }
        form.suggest(first)
        precondition(form.target == "10.0.0.7:30201")
        precondition(form.setHost("10.0.0.7:") && form.host == "10.0.0.7")
        form.setPort("01234")
        precondition(form.target == "10.0.0.7:1234")
        form.setHost(" 192.168.0.5:43210\n")
        precondition(form.host == "192.168.0.5" && form.port == "43210")
        form.setHost("[fd00::2]:5559")
        precondition(form.target == "[fd00::2]:5559")
        form.setHost("phone.local:5556")
        precondition(form.target == "phone.local:5556")
        for invalid in ["0","-1","65536","12x","５５５５"] {
            form.setPort(invalid)
            precondition(form.target == nil)
        }
        form.setPort("5555")
        for invalid in ["","999.1.0.1","1.2.3","-a","a..b","http://test","phone host"] {
            form.setHost(invalid)
            precondition(form.target == nil)
        }
        print("OK  manual entry, pasted endpoints, IPv6 and input validation")

        form = WirelessForm()
        let advertised = WirelessServices("""
        dev _adb-tls-connect._tcp 192.168.0.2:39387
        dev _adb-tls-pairing._tcp 192.168.0.2:38901
        """)
        form.setHost(first.host)
        form.discover(advertised,device:nil)
        precondition(form.target == "192.168.0.2:39387")
        form.setPort("44444")
        form.discover(advertised,device:first)
        precondition(form.target == "192.168.0.2:44444")
        form.discover(advertised,device:nil,reset:true)
        form.pairing = true
        form.code = "654321"
        precondition(form.target == "192.168.0.2:38901")
        form.discover(WirelessServices("dev _adb-tls-pairing._tcp 192.168.0.2:34001"),device:nil)
        precondition(form.code.isEmpty && form.pairingPort == "34001")
        form.setPort("33551")
        form.code = "654321"
        form.discover(advertised,device:nil)
        precondition(form.target == "192.168.0.2:33551")
        form.paired()
        precondition(form.target == "192.168.0.2:39387" && form.code.isEmpty)
        form.discover(WirelessServices(),device:nil)
        precondition(form.target == nil)
        print("OK  automatic port changes, expired pairing code, user overrides and reset")

        let directory = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("wireless")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let adb = directory.appendingPathComponent("adb")
        let fixture = #"""
        #!/bin/sh
        cd "$(dirname "$0")" || exit 1
        if [ "$1" = devices ]; then cat devices; exit; fi
        case "$5" in *service.adb.tls.port*) ;; *) exit 0 ;; esac
        echo "$2" >> invoked
        case "$2" in
          A) echo '7: wlan0 inet 192.168.0.2/24'; echo 'tls 40101' ;;
          B) echo '7: wlan0 inet 192.168.0.3/24' ;;
          slow) sleep 0.3; echo '7: wlan0 inet 192.168.0.4/24' ;;
          *) echo '7: rmnet0 inet 10.0.2.1/24' ;;
        esac
        """#
        try fixture.write(to:adb,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:adb.path)
        let store = Store(tools:Tools(adb:adb,scrcpy:directory,assets:directory))
        defer { store.shutdown() }
        func scan(_ text:String) async throws {
            try text.write(to:directory.appendingPathComponent("devices"),atomically:true,encoding:.utf8)
            await store.scan()
        }
        func waitForProbe() async throws {
            for _ in 0..<200 where store.readingAddress { try await Task.sleep(for:.milliseconds(10)) }
            precondition(!store.readingAddress)
        }
        try await scan("A unauthorized")
        precondition(!store.canReadAddress && store.wirelessAddress == nil)
        try await scan("A device\nB device\nslow device")
        try await waitForProbe()
        precondition(store.wirelessAddress == first && store.lastWirelessAddress == first)
        store.change("slow")
        try await Task.sleep(for:.milliseconds(60))
        store.change("B")
        try await waitForProbe()
        try await Task.sleep(for:.milliseconds(350))
        precondition(store.wirelessAddress == next && store.lastWirelessAddress == next)
        try await scan("")
        precondition(store.wirelessAddress == nil && store.lastWirelessAddress == next)
        try await scan("emulator-5554 device")
        precondition(!store.canReadAddress && !store.readingAddress)
        try await scan("cellular device")
        try await waitForProbe()
        precondition(store.wirelessAddress == nil && store.lastWirelessAddress == next)
        let calls = try String(contentsOf:directory.appendingPathComponent("invoked"),encoding:.utf8)
        precondition(!calls.contains("emulator") && calls.filter { $0 == "A" }.count == 1)
        print("PASS  wireless device selection, delayed result, unplug, no Wi-Fi and unavailable devices")
    }
}
