import Foundation

@main
struct WirelessProbeTests {
    static func main() async throws {
        let multiple = """
        wifi wlan0
        tls 38361
        enabled 1
        tcp 5555
        1: lo inet 127.0.0.1/8 scope host lo
        4: rmnet_data0 inet 10.6.1.1/24 scope global rmnet_data0
        5: wlan0 inet 192.168.43.1/24 scope global wlan0
        8: wlan1 inet 192.168.8.20/24 brd 192.168.8.255 scope global wlan1
        default via 10.6.1.2 dev rmnet_data0
        default via 192.168.8.1 dev wlan1 table wlan1 proto static
        192.168.8.0/24 dev wlan1 src 192.168.8.99
        """
        let expected = WirelessEndpoint(host:"192.168.8.20",port:38361,wirelessEnabled:true)
        precondition(WirelessEndpoint.parse(multiple) == expected)
        precondition(WirelessEndpoint.parse(multiple + "\nenabled 0")?.port == 5555)
        precondition(WirelessEndpoint.parse(multiple + "\ntls 65536\ntcp -1")?.port == nil)
        precondition(WirelessEndpoint.parse(multiple + "\ndefault dev wlan0")?.host == "192.168.43.1")
        precondition(WirelessEndpoint.parse("wifi wifi0\n10.0.0.0/24 dev wifi0 scope link src 10.0.0.3")
                     == WirelessEndpoint(host:"10.0.0.3",port:nil))
        print("OK  wireless probe prefers active Wi-Fi, separates TLS and TCP, route-only fallback")

        for name in ["lo","rmnet0","usb0","eth0","tun0","rndis0","p2p0","ccmni0","wlan0.1"] {
            precondition(WirelessEndpoint.parse("wifi \(name)\ndefault dev \(name) src 10.1.2.3") == nil)
        }
        for ip in ["0.0.0.0","127.0.0.2","169.254.2.1","234.0.1.3","255.255.255.255","10.1.2.259","::1","1.2.3"] {
            precondition(WirelessEndpoint.parse("7: wlan0 inet \(ip)/24 scope global wlan0") == nil)
        }
        precondition(WirelessEndpoint.parse("dhcp.wlan0.ipaddress 10.1.2.3\ndefault dev wlan0 src 10.1.2.3 linkdown") == nil)
        print("OK  ignores non-Wi-Fi, invalid and stale addresses")

        let advertisements = """
        List of discovered mdns services
        adb-phonex _adb-tls-connect._tcp.  192.168.8.20:39387
        adb-phonex _adb-tls-connect._tcp  192.168.8.20:39387
        adb-phonex _adb-tls-pairing._tcp.local.  192.168.8.20:37029
        adb-other  _adb-tls-connect._tcp 192.168.8.2:43110
        adb-legacy _adb._tcp 10.0.1.5:5555
        bad _adb-tls-connect._tcp 192.168.8.20:65536
        bad _adb-tls-pairing._tcp 192.168.8.20:0
        bad _http._tcp 192.168.8.20:80
        bad _adb-tls-connect._tcp 192.168.8.200:38911
        """
        let services = WirelessServices(advertisements)
        let host = expected.host
        precondition(services.resolve(host:host,device:nil) == (39387,37029))
        precondition(services.resolve(host:host,device:expected) == (38361,37029))
        precondition(services.resolve(host:"192.168.8.2",device:expected) == (43110,nil))
        precondition(services.resolve(host:"10.0.1.5",device:nil) == (5555,nil))
        precondition(services.resolve(host:"10.0.1.55",device:nil) == (nil,nil))
        let off = WirelessEndpoint(host:host,port:nil,wirelessEnabled:false)
        precondition(services.resolve(host:host,device:off) == (nil,nil))
        let changing = WirelessServices(advertisements + "\nX _adb-tls-connect._tcp 192.168.8.20:38213")
        precondition(changing.resolve(host:host,device:nil) == (nil,37029))
        print("OK  mDNS discovery matches IP, rejects ambiguous ports and separates pairing from connect")

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:dir) }
        let adb = dir.appendingPathComponent("adb")
        let fixture = #"""
        #!/bin/sh
        set -eu
        cd "$(dirname "$0")"
        if [ "$*" = "mdns services" ]; then cat advertisements; exit; fi
        [ "$#" = 5 ] && [ "$1" = -s ] && [ "$2" = ABC ] && [ "$3" = shell ] && [ "$4" = -T ] || exit 1
        case "$5" in
          *service.adb.tls.port*service.adb.tcp.port*"ip -o -4 addr"*"ip -4 route"*) ;;
          *) exit 2 ;;
        esac
        mkdir invoked
        cat fixture
        """#
        try fixture.write(to:adb,atomically:true,encoding:.utf8)
        try multiple.write(to:dir.appendingPathComponent("fixture"),atomically:true,encoding:.utf8)
        try advertisements.write(to:dir.appendingPathComponent("advertisements"),atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions:0o755], ofItemAtPath:adb.path)
        let client = Client(tools:Tools(adb:adb,scrcpy:dir,assets:dir),serial:"ABC")
        let found = try await client.wirelessEndpoint()
        precondition(found == expected)
        let result = try await client.tools.wirelessServices()
        precondition(result == services)
        print("PASS  single read-only request pinned to selected serial")
    }
}
