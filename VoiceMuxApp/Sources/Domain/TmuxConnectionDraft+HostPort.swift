import Foundation

/// A host typed the way an address is written in a URL or an ssh command: with its port after a colon
/// ("example.com:2222") or an IPv6 address in brackets ("[::1]", "[::1]:2222"). The connection looks the host up by
/// name, and the lookup knows none of these forms, so the host is saved as the bare name or address and the port
/// goes to the port. A bare IPv6 address ("fe80::1") has several colons and is left as it is.
extension TmuxConnectionDraft {
    /// The host the server is saved with: `typed` without spaces at its ends, a port after it or brackets around it.
    static func savedHost(_ typed: String) -> String {
        let host = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let split = splitPort(host) { return split.host }
        return unbracketed(host) ?? host
    }

    /// The port typed after the host, if the host has one.
    var portTypedInHost: String? {
        Self.splitPort(host.trimmingCharacters(in: .whitespacesAndNewlines))?.port
    }

    /// Moves a port typed after the host to the port field, as the host field is left.
    mutating func movePortOutOfHost() {
        guard let port = portTypedInHost else { return }
        host = Self.savedHost(host)
        self.port = port
    }

    /// "name:digits" with one colon, or "[address]:digits".
    private static func splitPort(_ host: String) -> (host: String, port: String)? {
        guard let colon = host.lastIndex(of: ":") else { return nil }
        let port = String(host[host.index(after: colon)...])
        let name = String(host[..<colon])
        guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }), !name.isEmpty else { return nil }
        if let address = unbracketed(name) { return (address, port) }
        return name.contains(":") || name.contains("[") || name.contains("]") ? nil : (name, port)
    }

    /// The address inside "[address]", for an IPv6 address (one with a colon).
    private static func unbracketed(_ host: String) -> String? {
        guard host.hasPrefix("["), host.hasSuffix("]"), host.count > 2 else { return nil }
        let address = String(host.dropFirst().dropLast())
        return address.contains(":") && !address.contains("[") && !address.contains("]") ? address : nil
    }
}
