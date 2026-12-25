import Darwin
import Foundation

/// A user-entered endpoint. The host has no IPv6 brackets and the path is decoded once.
/// An absent scheme or port is significant when deciding which services to look for.
struct ConnectionAddress: Equatable, Sendable {
    let host: String
    var port: Int? = nil
    var scheme: String? = nil
    var path: String = ""

    var isLocal: Bool { Self.isLocalHost(host) }

    // A Windows share is a user input format, not a valid network URL.
    static func parseInput(_ input: String) throws -> Self {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("\\\\") else { return try parse(value) }
        let parts = value.dropFirst(2).components(separatedBy: "\\")
        guard let host = parts.first, !host.isEmpty, !value.contains("/") else {
            throw RemoteTransportError.invalidAddress
        }
        var address = try parse("smb://" + host)
        address.path = parts.count > 1 ? "/" + parts.dropFirst().joined(separator: "/") : ""
        _ = try RemoteFilePaths.components(address.path)
        return address
    }

    var groupingHost: String {
        host.hasSuffix(".") ? String(host.dropLast()) : host
    }

    func matches(_ connection: RemoteConnection) -> Bool {
        guard let saved = try? ServerParameters(connection: connection),
              groupingHost == connection.deviceID else { return false }
        // A fully specified URL must not silently select a different port or mount.
        let expectedPort = port ?? Self.standardPort(for: scheme)
        return (scheme == nil || scheme == saved.scheme)
            && (expectedPort == nil || expectedPort == (Int(saved.port) ?? saved.defaultPort))
            && ((scheme == nil && path.isEmpty) || (path.isEmpty ? "/" : path) == (saved.path.isEmpty ? "/" : saved.path))
    }

    static func parse(_ input: String) throws -> Self {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw RemoteTransportError.invalidAddress }
        var remainder = value[...]
        var scheme: String?
        if let colon = remainder.firstIndex(of: ":"), remainder[colon...].hasPrefix("://") {
            let candidate = remainder[..<colon].lowercased()
            guard knownSchemes.contains(candidate) else { throw RemoteTransportError.invalidAddress }
            scheme = candidate
            remainder = remainder[colon...].dropFirst(3)
        }
        let authority = remainder.prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        guard !authority.contains("@"), !remainder.contains("?"), !remainder.contains("#") else {
            throw MusTagError.message(L10n.text(
                "Remove credentials, query parameters and fragments. Enter your account details in the next step.",
                "请移除地址中的账号、密码、查询参数和片段。账号密码可在下一步单独填写。"))
        }
        let (host, port) = try splitAuthority(authority)
        let rawPath = String(remainder.dropFirst(authority.count))
        let parts = try rawPath.components(separatedBy: "/").map { component -> String in
            guard let decoded = component.removingPercentEncoding, !decoded.contains("/") else {
                throw RemoteTransportError.invalidPath
            }
            return decoded
        }
        let path = parts.joined(separator: "/")
        _ = try RemoteFilePaths.components(path)
        return Self(host: host, port: port, scheme: scheme, path: path)
    }

    func url(scheme: String, port: Int?, path: String) throws -> URL {
        guard Self.knownSchemes.contains(scheme),
              port.map({ (1...65535).contains($0) }) ?? true else { throw RemoteTransportError.invalidAddress }
        let host = try Self.validatedHost(host)
        _ = try RemoteFilePaths.components(path)
        var components = URLComponents()
        components.scheme = scheme
        components.host = host.contains(":") ? "[\(host)]" : host
        components.port = port
        components.path = path.isEmpty || path.hasPrefix("/") ? path : "/" + path
        guard let url = components.url else { throw RemoteTransportError.invalidAddress }
        return url
    }

    static func isLocalHost(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.first == "[", name.last == "]" { name = String(name.dropFirst().dropLast()) }
        if name.last == "." { name.removeLast() }
        if name == "localhost" || name.hasSuffix(".local") { return true }

        var ipv4 = in_addr()
        if inet_pton(AF_INET, name, &ipv4) == 1 {
            return withUnsafeBytes(of: ipv4) { localIPv4($0[0], $0[1]) }
        }
        let literal = String(name.prefix { $0 != "%" })
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, literal, &ipv6) == 1 else { return false }
        return withUnsafeBytes(of: ipv6) { bytes in
            if bytes.prefix(15).allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }
            if bytes[0] & 0xfe == 0xfc { return true }
            if bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80 { return true }
            // IPv4-mapped IPv6 addresses use the same scope as their embedded IPv4 address.
            return bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff
                && localIPv4(bytes[12], bytes[13])
        }
    }

    private static let knownSchemes: Set<String> = ["http", "https", "smb", "ftp"]

    static func standardPort(for scheme: String?) -> Int? {
        switch scheme {
        case "http": 80
        case "https": 443
        case "ftp": 21
        case "smb": 445
        default: nil
        }
    }

    private static func localIPv4(_ first: UInt8, _ second: UInt8) -> Bool {
        first == 10 || first == 127 || (first == 172 && (16...31).contains(second))
            || (first == 192 && second == 168) || (first == 169 && second == 254)
    }

    private static func splitAuthority(_ authority: Substring) throws -> (String, Int?) {
        if authority.first == "[" {
            guard let end = authority.firstIndex(of: "]") else { throw RemoteTransportError.invalidAddress }
            // In a URL the IPv6 zone delimiter is encoded as %25 (RFC 6874).
            let literal = authority[authority.index(after: authority.startIndex)..<end]
                .replacingOccurrences(of: "%25", with: "%")
            guard literal.contains(":") else { throw RemoteTransportError.invalidAddress }
            let suffix = authority[authority.index(after: end)...]
            guard suffix.isEmpty || suffix.first == ":" else { throw RemoteTransportError.invalidAddress }
            let port = suffix.isEmpty ? nil : try parsePort(suffix.dropFirst())
            return (try validatedHost(literal), port)
        }
        if let colon = authority.firstIndex(of: ":"), colon == authority.lastIndex(of: ":") {
            return (try validatedHost(String(authority[..<colon])), try parsePort(authority[authority.index(after: colon)...]))
        }
        // A bare IPv6 literal always denotes the entire host. Ports on IPv6 use [host]:port.
        return (try validatedHost(String(authority)), nil)
    }

    fileprivate static func parsePort(_ raw: Substring) throws -> Int {
        guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = Int(raw), (1...65535).contains(port) else { throw RemoteTransportError.invalidAddress }
        return port
    }

    private static func validatedHost(_ raw: String) throws -> String {
        if raw.contains(":") {
            let pieces = raw.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(pieces[0]), &address) == 1 else { throw RemoteTransportError.invalidAddress }
            if pieces.count == 2 {
                let zone = pieces[1]
                guard !zone.isEmpty, zone.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) })
                else { throw RemoteTransportError.invalidAddress }
            }
            return raw
        }
        guard let decoded = raw.removingPercentEncoding, !decoded.isEmpty,
              decoded.allSatisfy({ $0.isLetter || $0.isNumber || "-._".contains($0) })
        else { throw RemoteTransportError.invalidAddress }
        var components = URLComponents()
        components.scheme = "http"
        components.host = decoded
        guard let ascii = components.url?.host(percentEncoded: false)?.lowercased() else { throw RemoteTransportError.invalidAddress }
        let name = ascii.hasSuffix(".") ? ascii.dropLast() : ascii[...]
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard !name.isEmpty, name.utf8.count <= 253,
              labels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 && $0.first != "-" && $0.last != "-" })
        else { throw RemoteTransportError.invalidAddress }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, String(name), &ipv4) == 1 {
            guard labels.allSatisfy({ $0.count == 1 || $0.first != "0" }) else { throw RemoteTransportError.invalidAddress }
            return String(name)
        }
        // Reject abbreviated, octal and malformed dotted IPs instead of interpreting them as DNS names.
        guard !name.allSatisfy({ $0 == "." || $0.isNumber }), inet_aton(String(name), &ipv4) == 0
        else { throw RemoteTransportError.invalidAddress }
        return ascii
    }
}

/// Editable server parameters. The endpoint path and a file connection's separate
/// starting folder are kept distinct, as they are in existing saved connections.
struct ServerParameters: Equatable, Sendable {
    var kind: ConnectionKind {
        didSet {
            switch kind {
            case .smb: scheme = "smb"
            case .ftp: scheme = "ftp"
            default: if scheme != "http" && scheme != "https" { scheme = "https" }
            }
        }
    }
    var scheme: String
    var host = ""
    var port = ""
    var path = ""

    init(kind: ConnectionKind = .webDAV, address: ConnectionAddress? = nil) {
        self.kind = kind
        scheme = kind == .smb ? "smb" : kind == .ftp ? "ftp" : "https"
        if let address { apply(address) }
    }

    init(connection: RemoteConnection) throws {
        // Existing providers use Foundation's URL encoding, including for literal percent
        // characters in legacy paths. Read the same resolved URL before splitting its fields.
        let fileScheme = connection.kind == .smb ? "smb" : connection.kind == .ftp ? "ftp" : nil
        let url = try RemoteFilePaths.endpoint(connection.address, defaultScheme: fileScheme ?? "https",
                                               schemes: fileScheme.map { [$0] } ?? ["https", "http"])
        let address = try ConnectionAddress.parse(url.absoluteString)
        self.init(kind: connection.kind, address: address)
    }

    var defaultPort: Int {
        if scheme == "http" {
            switch kind {
            case .navidrome: return 4533
            case .subsonic: return 4040
            case .feiniu: return 5666
            default: break
            }
        }
        if scheme == "https", kind == .feiniu { return 5667 }
        return ConnectionAddress.standardPort(for: scheme) ?? 443
    }

    mutating func apply(_ address: ConnectionAddress) {
        if let scheme = address.scheme {
            switch scheme {
            case "smb": kind = .smb
            case "ftp": kind = .ftp
            default: if kind == .smb || kind == .ftp { kind = .webDAV }
            }
            self.scheme = scheme
        }
        host = address.host
        port = address.port.map(String.init) ?? ""
        path = address.path
        if address.scheme != nil && address.port == nil { preserveStandardPort() }
    }

    func endpoint() throws -> String {
        let address = try ConnectionAddress.parse(host)
        guard address.scheme == nil, address.port == nil, address.path.isEmpty else { throw RemoteTransportError.invalidAddress }
        let rawPort = port.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpointPort = rawPort.isEmpty
            ? (defaultPort == ConnectionAddress.standardPort(for: scheme) ? nil : defaultPort)
            : try ConnectionAddress.parsePort(rawPort[...])
        return try address.url(scheme: scheme, port: endpointPort, path: path).absoluteString
    }

    private mutating func preserveStandardPort() {
        if let standard = ConnectionAddress.standardPort(for: scheme), defaultPort != standard {
            port = String(standard)
        }
    }
}

extension RemoteConnection {
    /// Download manifests hash the stored address and starting folder verbatim.
    /// A settings edit for the same location must keep those existing keys usable.
    mutating func preserveEquivalentLocation(from saved: RemoteConnection) {
        guard kind == saved.kind else { return }
        if let original = try? ServerParameters(connection: saved),
           let edited = try? ServerParameters(connection: self),
           original.scheme == edited.scheme, original.host == edited.host,
           (Int(original.port) ?? original.defaultPort) == (Int(edited.port) ?? edited.defaultPort),
           original.path == edited.path {
            address = saved.address
        }
        let savedFolder = try? RemoteFilePaths.logical(saved.rootPath)
        if kind.isMusicServer || (savedFolder != nil && savedFolder == (try? RemoteFilePaths.logical(rootPath))) {
            rootPath = saved.rootPath
        }
        if kind != .smb { domain = saved.domain }
    }
}
