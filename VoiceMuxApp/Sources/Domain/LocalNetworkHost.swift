import Foundation

/// Whether a server's address is on the local network, which iOS lets the app reach only once the user allows it:
/// a private or link-local IP, a `.local` name, or a bare name with no domain.
enum LocalNetworkHost {
    static func contains(_ host: String) -> Bool {
        let host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).lowercased()
        // Loopback needs no permission.
        if host == "localhost" || host == "::1" { return false }
        if host.contains(":") { return ["fe8", "fe9", "fea", "feb", "fc", "fd"].contains { host.hasPrefix($0) } }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        if octets.count == 4, let first = octets[0], let second = octets[1], !octets.contains(nil) {
            return first == 10 || (first == 172 && (16...31).contains(second))
                || (first == 192 && second == 168) || (first == 169 && second == 254)
        }
        return host.hasSuffix(".local") || (!host.isEmpty && !host.contains("."))
    }
}
