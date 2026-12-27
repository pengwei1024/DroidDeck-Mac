import Foundation

struct WirelessEndpoint: Equatable {
    let host: String
    let port: Int?
    var wirelessEnabled: Bool? = nil

    static func parse(_ output: String) -> Self? {
        var properties = [String:String]()
        var defaults = Set<String>()
        var addresses = [(device:String, ip:String)](), routes = [(device:String, ip:String)]()
        for line in output.split(whereSeparator:\.isNewline) {
            let fields = line.split(whereSeparator:\.isWhitespace).map(String.init)
            guard let first = fields.first else { continue }
            if ["wifi","tls","enabled","tcp"].contains(first) {
                if fields.count == 2 { properties[first] = fields[1] }
                continue
            }
            func after(_ key: String) -> String? {
                guard let index = fields.firstIndex(of:key), index + 1 < fields.count else { return nil }
                return fields[index + 1]
            }
            // The kernel lists live addresses as "7: wlan0 inet 192.168.1.9/24 ...".
            if fields.count >= 4, first.hasSuffix(":"), fields[2] == "inet",
               !fields.contains("tentative"), !fields.contains("deprecated"),
               let host = fields[3].split(separator:"/").first {
                let name = String(fields[1].prefix { $0 != "@" })
                addresses.append((name, String(host)))
            } else if let name = after("dev"), !fields.contains("linkdown"),
                      !["local","broadcast","unreachable"].contains(first) {
                if first == "default" { defaults.insert(name) }
                if let ip = after("src") { routes.append((name, ip)) }
            }
        }
        // Prefer the default Wi-Fi network on dual-STA phones. Some builds expose
        // only the connected route's src. Do not use cached dhcp.* properties.
        func preferred(_ name: String) -> Int {
            (defaults.contains(name) ? 2 : 0) + (properties["wifi"] == name ? 1 : 0)
        }
        let candidates = addresses + routes.filter { route in !addresses.contains { $0.device == route.device } }
        let wifi = candidates.filter { candidate in
            let name = candidate.device
            return name.range(of:#"\A(?:wlan|swlan|wifi|mlan|ath|wl|ra)[0-9]+\z"#, options:.regularExpression) != nil
                && validIPv4(candidate.ip)
        }
        guard let target = wifi.max(by:{ preferred($0.device) < preferred($1.device) }) else { return nil }
        func port(_ name: String) -> Int? {
            guard let text = properties[name], let n = UInt16(text), n > 0 else { return nil }
            return Int(n)
        }
        let enabled = ["0":false,"1":true][properties["enabled"] ?? ""]
        let tls = enabled == false ? nil : port("tls")
        return Self(host:target.ip, port:tls ?? port("tcp"), wirelessEnabled:enabled)
    }

    fileprivate static func validIPv4(_ ip: String) -> Bool {
        var address = in_addr()
        guard !ip.utf8.contains(0), inet_pton(AF_INET, ip, &address) == 1 else { return false }
        let value = UInt32(bigEndian:address.s_addr)
        let first = value >> 24
        return first > 0 && first != 127 && first < 224 && value >> 16 != 0xA9FE
    }
}

/// Only trust services advertised for the Wi-Fi IP the user selected or entered.
struct WirelessServices: Equatable {
    private enum Kind: String {
        case connection = "_adb-tls-connect._tcp"
        case pairing = "_adb-tls-pairing._tcp"
        case legacy = "_adb._tcp"
    }
    private var ports: [String:[Kind:Set<Int>]] = [:]

    init(_ output: String = "") {
        for line in output.split(whereSeparator:\.isNewline) {
            let parts = line.split(whereSeparator:\.isWhitespace)
            guard parts.count >= 3 else { continue }
            var type = String(parts[parts.count-2]).lowercased()
            if type.hasSuffix(".") { type.removeLast() }
            if type.hasSuffix(".local") { type.removeLast(6) }
            guard let kind = Kind(rawValue:type), let value = parts.last,
                  let separator = value.lastIndex(of:":") else { continue }
            let host = String(value[..<separator]), port = value[value.index(after:separator)...]
            guard WirelessEndpoint.validIPv4(host), port.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = UInt16(port), number > 0 else { continue }
            ports[host,default:[:]][kind,default:[]].insert(Int(number))
        }
    }

    func resolve(host: String, device: WirelessEndpoint?) -> (connection:Int?, pairing:Int?) {
        let phone = device?.host == host ? device : nil
        let match = ports[host]
        // After a restart, mDNS may briefly advertise both old and new ports.
        func unique(_ kind: Kind) -> Int? {
            guard let values = match?[kind], values.count == 1 else { return nil }
            return values.first
        }
        let tls = phone?.wirelessEnabled != false
        let connection = tls && match?[.connection] != nil ? unique(.connection) : unique(.legacy)
        return (phone?.port ?? connection, tls ? unique(.pairing) : nil)
    }
}

extension Tools {
    func wirelessServices() async throws -> WirelessServices {
        let data = try await run(["mdns","services"],timeout:4)
        return WirelessServices(String(decoding:data,as:UTF8.self))
    }
}

extension Client {
    func wirelessEndpoint() async throws -> WirelessEndpoint? {
        // A single read-only ADB request. Pairing ports are unrelated to the
        // connection port, and this never enables debugging or changes networks.
        let script = #"""
        printf 'wifi %s\ntls %s\nenabled %s\ntcp %s\n' "$(getprop wifi.interface)" \
          "$(getprop service.adb.tls.port)" "$(settings get global adb_wifi_enabled)" "$(getprop service.adb.tcp.port)"
        ip -o -4 addr show up scope global 2>/dev/null
        ip -4 route show table all 2>/dev/null || ip -4 route 2>/dev/null || true
        """#
        let raw = try await shell(["sh","-c",script],timeout:4)
        return WirelessEndpoint.parse(String(decoding:raw,as:UTF8.self))
    }
}
