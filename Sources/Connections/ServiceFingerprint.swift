import Foundation

enum ServiceFingerprint {
    static func ftp(_ data: Data) -> Bool {
        let line = String(decoding: data.prefix(1024), as: UTF8.self).uppercased()
        return (line.hasPrefix("220 ") || line.hasPrefix("220-")) && !line.contains("SMTP")
    }

    static func smb(_ data: Data) -> Bool {
        let b = Array(data.prefix(74))
        guard b.count == 74, b[0] == 0, b[4..<8].elementsEqual([0xfe, 0x53, 0x4d, 0x42]),
              b[8..<10].elementsEqual([64, 0]), b[12..<18].allSatisfy({ $0 == 0 }),
              b[20] & 1 == 1, b[68..<70].elementsEqual([65, 0]) else { return false }
        let length = (Int(b[1]) << 16) | (Int(b[2]) << 8) | Int(b[3])
        let dialect = Int(b[72]) | (Int(b[73]) << 8)
        return length >= 128 && [0x0202, 0x0210].contains(dialect)
    }

    static func subsonic(_ data: Data) -> ConnectionKind? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let envelope = json["subsonic-response"] as? [String: Any],
              let status = envelope["status"] as? String, ["ok", "failed"].contains(status) else { return nil }
        let type = (envelope["type"] as? String)?.lowercased()
        return type == "navidrome" ? .navidrome : .subsonic
    }

    static func feiniu(_ data: Data) -> Bool {
        let html = String(decoding: data, as: UTF8.self).lowercased()
        // Match product identity in the page title, not a mention on an unrelated NAS page.
        return html.range(of: #"<title[^>]*>[^<]{0,120}(飞牛音乐|fn\s*music|feiniu\s*music|fnos\s*音乐)[^<]{0,120}</title>"#,
                          options: .regularExpression) != nil
    }

    static func webDAV(_ response: HTTPURLResponse, body: Data) -> Bool {
        guard (200...299).contains(response.statusCode) || [401, 403, 405].contains(response.statusCode) else { return false }
        let dav = response.value(forHTTPHeaderField: "DAV") ?? ""
        if !dav.isEmpty || response.value(forHTTPHeaderField: "MS-Author-Via")?.uppercased() == "DAV" { return true }
        let methods = (response.value(forHTTPHeaderField: "Allow") ?? "")
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        if methods.contains("PROPFIND") { return true }
        if response.statusCode == 401 {
            return response.value(forHTTPHeaderField: "WWW-Authenticate")?.range(of: "webdav", options: .caseInsensitive) != nil
        }
        guard response.statusCode == 207, !WebDAVFileProvider.containsDocumentType(body) else { return false }
        let reader = DAVRootReader()
        let parser = XMLParser(data: body)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        _ = parser.parse()
        return reader.matches
    }
}

private final class DAVRootReader: NSObject, XMLParserDelegate {
    var matches = false
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        matches = elementName.lowercased() == "multistatus" && namespaceURI == "DAV:"
        parser.abortParsing()
    }
}
