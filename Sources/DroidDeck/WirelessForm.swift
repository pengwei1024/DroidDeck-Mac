import Foundation

/// Keep TLS pairing credentials separate from the address used by adb connect.
struct WirelessForm {
    var pairing = false
    var code = ""
    private(set) var host = ""
    private(set) var connectionPort = ""
    private(set) var pairingPort = ""
    private var editedHost = false
    private var editedPort = false
    private var editedPairingPort = false

    var port: String { pairing ? pairingPort : connectionPort }
    var hasManualPort: Bool { pairing ? editedPairingPort : editedPort }
    var validAddress: Bool { Self.validHost(host) != nil }
    var target: String? {
        guard let address = Self.validHost(host) else { return nil }
        let raw = port
        guard raw.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt16(raw), n > 0 else { return nil }
        if pairing && (code.utf8.count != 6 || !code.utf8.allSatisfy({ (48...57).contains($0) })) { return nil }
        return "\(address):\(n)"
    }

    /// Return true when a separator typed after an IP should move focus to the port.
    @discardableResult mutating func setHost(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
        editedHost = true
        if value == host + ":", (host.contains(".") || host.hasSuffix("]")), Self.validHost(host) != nil {
            setPort("")
            return true
        }
        // Accept a complete address pasted from Android, including [IPv6]:port.
        if !host.hasSuffix(":") || !value.hasPrefix(host),
           let split = value.lastIndex(of:":"), split != value.startIndex, !value.hasSuffix(":"),
           (value.firstIndex(of:":") == split || value[..<split].hasSuffix("]")),
           Self.validHost(String(value[..<split])) != nil {
            updateHost(String(value[..<split]))
            setPort(String(value[value.index(after:split)...]))
        } else {
            updateHost(value)
        }
        return false
    }

    mutating func setPort(_ text: String) {
        let digits = text.trimmingCharacters(in:.whitespacesAndNewlines)
        if pairing {
            if digits != pairingPort { code = "" }
            pairingPort = digits
            editedPairingPort = true
        } else {
            connectionPort = digits
            editedPort = true
        }
    }

    private mutating func updateHost(_ value: String) {
        guard value != host else { return }
        if !host.isEmpty {
            code = ""
            if !editedPort { connectionPort = "" }
            if !editedPairingPort { pairingPort = "" }
        }
        host = value
    }

    /// A slow lookup must never overwrite anything the user has typed.
    mutating func suggest(_ endpoint: WirelessEndpoint?, explicit: Bool = false) {
        if explicit {
            editedHost = false
            editedPort = false
            editedPairingPort = false
            if endpoint?.host != host { pairingPort = ""; code = "" }
        } else {
            guard !editedHost else { return }
            if !host.isEmpty, host != endpoint?.host,
               editedPort || editedPairingPort || !code.isEmpty { return }
        }
        updateHost(endpoint?.host ?? "")
        if !editedPort { connectionPort = endpoint?.port.map(String.init) ?? "" }
    }

    mutating func discover(_ services: WirelessServices, device: WirelessEndpoint?, reset: Bool = false) {
        if reset {
            if pairing { editedPairingPort = false } else { editedPort = false }
        }
        let detected = services.resolve(host:host,device:device)
        if !editedPort { connectionPort = detected.connection.map(String.init) ?? "" }
        if !editedPairingPort {
            let value = detected.pairing.map(String.init) ?? ""
            if !pairingPort.isEmpty && pairingPort != value { code = "" }
            pairingPort = value
        }
    }

    mutating func paired() {
        pairing = false
        pairingPort = ""
        editedPairingPort = false
        editedHost = true
        code = ""
    }

    private static func validHost(_ text: String) -> String? {
        guard !text.isEmpty, text.utf8.count <= 253, !text.utf8.contains(0) else { return nil }
        let unwrapped = text.first == "[" && text.last == "]" ? String(text.dropFirst().dropLast()) : text
        if unwrapped.contains(":") {
            var address = in6_addr()
            return inet_pton(AF_INET6,unwrapped,&address) == 1 ? "[\(unwrapped)]" : nil
        }
        if text.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) {
            var address = in_addr()
            return inet_pton(AF_INET,text,&address) == 1 ? text : nil
        }
        let pattern = #"\A[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\z"#
        return text.split(separator:".",omittingEmptySubsequences:false).allSatisfy {
            $0.range(of:pattern, options:.regularExpression) != nil
        } ? text : nil
    }
}
