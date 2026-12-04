import CryptoKit
import Foundation
import Security

struct ServerCertificatePin: Codable, Hashable, Sendable {
    let host: String
    let port: Int
    let sha256: String

    func matchesOrigin(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && host == Self.host(url) && port == (url.port ?? 443)
    }

    static func host(_ url: URL) -> String {
        RemoteFilePaths.host(url).lowercased()
    }
}

struct ServerCertificateInfo: Hashable, Sendable {
    let subject: String
    let issuer: String
    let validFrom: Date?
    let validUntil: Date?
    let sha256: String

    init?(trust: SecTrust) {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        let issuerName = SecCertificateCopyNormalizedIssuerSequence(leaf) as Data?
        let signer = chain.first { certificate in
            guard let name = SecCertificateCopyNormalizedSubjectSequence(certificate) as Data? else { return false }
            return name == issuerName
        }
        let unknown = L10n.text("Unavailable", "未知")
        subject = Self.cleanName(SecCertificateCopySubjectSummary(leaf) as String?) ?? unknown
        issuer = signer.flatMap { Self.cleanName(SecCertificateCopySubjectSummary($0) as String?) }
            ?? issuerName.flatMap(Self.issuerDisplayName) ?? unknown
        validFrom = SecCertificateCopyNotValidBeforeDate(leaf) as Date?
        validUntil = SecCertificateCopyNotValidAfterDate(leaf) as Date?
        sha256 = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    var displayDetails: String {
        let unknown = L10n.text("Unavailable", "未知")
        let start = validFrom?.formatted(date: .abbreviated, time: .shortened) ?? unknown
        let end = validUntil?.formatted(date: .abbreviated, time: .shortened) ?? unknown
        return [
            L10n.text("Subject: \(subject)", "主题：\(subject)"),
            L10n.text("Issuer: \(issuer)", "颁发者：\(issuer)"),
            L10n.text("Valid: \(start) – \(end)", "有效期：\(start) 至 \(end)"),
            "SHA-256\n\(sha256)"
        ].joined(separator: "\n")
    }

    func pin(for origin: URL) -> ServerCertificatePin {
        ServerCertificatePin(host: ServerCertificatePin.host(origin), port: origin.port ?? 443, sha256: sha256)
    }

    private static func cleanName(_ value: String?) -> String? {
        guard let value else { return nil }
        let name = value.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : String(name.prefix(256))
    }

    // A server can omit the issuer certificate. iOS exposes the signed issuer name as DER.
    private static func issuerDisplayName(_ encoded: Data) -> String? {
        var sequence = encoded[...]
        if sequence.first == 0x30, let wrapper = field(&sequence) { sequence = wrapper.value }
        var names: [String] = []
        while let set = field(&sequence), set.tag == 0x31 {
            var attributes = set.value
            while let entry = field(&attributes), entry.tag == 0x30 {
                var pair = entry.value
                guard let oid = field(&pair), oid.tag == 0x06, let string = field(&pair) else { continue }
                let encoding: String.Encoding = string.tag == 0x1E ? .utf16BigEndian : .utf8
                guard let name = cleanName(String(data: string.value, encoding: encoding)) else { continue }
                if oid.value.elementsEqual([0x55, 0x04, 0x03]) { return name }
                names.append(name)
            }
        }
        return names.isEmpty ? nil : names.joined(separator: ", ")
    }

    private static func field(_ input: inout Data.SubSequence) -> (tag: UInt8, value: Data.SubSequence)? {
        guard input.count >= 2, let tag = input.popFirst(), let first = input.popFirst() else { return nil }
        var length = Int(first)
        if first >= 0x80 {
            let bytes = Int(first & 0x7f)
            guard (1...4).contains(bytes), input.count >= bytes else { return nil }
            length = input.prefix(bytes).reduce(0) { $0 * 256 + Int($1) }
            input = input.dropFirst(bytes)
        }
        guard input.count >= length else { return nil }
        let content = input.prefix(length)
        input = input.dropFirst(length)
        return (tag, content)
    }
}

enum ServerCertificateError: LocalizedError, Equatable {
    case untrusted(ServerCertificateInfo)
    case changed(ServerCertificateInfo)

    var errorDescription: String? {
        switch self {
        case .untrusted: L10n.text("The server certificate needs your approval. Review it in connection settings.",
                                   "服务器证书尚未受信任。请在连接设置中核验。")
        case .changed: L10n.text("The server certificate changed. Edit this connection to verify the new fingerprint.",
                                 "服务器证书已更换。请编辑此连接，重新核验指纹。")
        }
    }
}

/// One policy per provider and configured HTTPS origin, shared by its listing and download delegates.
final class ServerTrustPolicy: @unchecked Sendable {
    private let origin: URL
    private let pin: ServerCertificatePin?
    private let lock = NSLock()
    private var failure: ServerCertificateError?

    init(origin: URL, pin: ServerCertificatePin?) throws {
        guard pin?.matchesOrigin(origin) != false else { throw RemoteTransportError.invalidAddress }
        self.origin = origin
        self.pin = pin
    }

    var certificateFailure: ServerCertificateError? { lock.withLock { failure } }

    func checkSession() throws {
        if let certificateFailure { throw certificateFailure }
    }

    func check(_ info: ServerCertificateInfo, systemTrusted: Bool) throws {
        if let pin {
            guard pin.sha256 == info.sha256 else { throw ServerCertificateError.changed(info) }
        } else if !systemTrusted {
            throw ServerCertificateError.untrusted(info)
        }
    }

    /// Only a server-trust challenge is handled here. HTTP authentication stays with its own delegate.
    @discardableResult
    func handle(_ challenge: URLAuthenticationChallenge,
                completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) -> Bool {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust else { return false }
        if certificateFailure != nil {
            completion(.cancelAuthenticationChallenge, nil)
            return true
        }
        let host = space.host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        guard origin.scheme?.lowercased() == "https", !space.isProxy(), host == ServerCertificatePin.host(origin),
              space.port == (origin.port ?? 443), let trust = space.serverTrust else {
            completion(.cancelAuthenticationChallenge, nil)
            return true
        }
        let trusted = SecTrustEvaluateWithError(trust, nil)
        guard let info = ServerCertificateInfo(trust: trust) else {
            completion(.cancelAuthenticationChallenge, nil)
            return true
        }
        do {
            try check(info, systemTrusted: trusted)
            if pin != nil { completion(.useCredential, URLCredential(trust: trust)) }
            else { completion(.performDefaultHandling, nil) }
        } catch let error as ServerCertificateError {
            // Foundation maps a rejected challenge to URLError. Keep the certificate for explicit review.
            lock.withLock { if failure == nil { failure = error } }
            completion(.cancelAuthenticationChallenge, nil)
        } catch {
            completion(.cancelAuthenticationChallenge, nil)
        }
        return true
    }
}
