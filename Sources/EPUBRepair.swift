import CArchive
import Foundation

/// Repair a private copy based on archive contents, independent of converter diagnostics.
enum EPUBRepair {
    enum Problem: Error { case unsupported, tooLarge, protectedResources, ambiguousPackage }

    private static let mimetype = Data("application/epub+zip".utf8)
    private static let container = "META-INF/container.xml"
    private static let encryption = "META-INF/encryption.xml"

    // A stale descriptor may name a stylesheet no longer in the ZIP. Only
    // accept explicit, local CSS references, one per EncryptedData. Never
    // interpret key material or discard a descriptor for an existing entry.
    private final class EncryptionIndex: NSObject, XMLParserDelegate {
        private let enc = "http://www.w3.org/2001/04/xmlenc#"
        private let ocf = "urn:oasis:names:tc:opendocument:xmlns:container"
        private var stack = [String]()
        private var references = [String]()
        private var inResource = false
        private var hasCipherData = false
        private var hasReference = false
        private var invalid = false

        func onlyMissingStylesheets(_ bytes: Data, files: Set<String>) -> Bool {
            guard let xml = String(data: bytes, encoding: .utf8),
                  !xml.contains("\0"), !xml.contains("<!DOCTYPE") else { return false }
            let parser = XMLParser(data: bytes)
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            parser.delegate = self
            guard parser.parse(), parser.parserError == nil, !invalid, stack.isEmpty,
                  !references.isEmpty else { return false }
            let names = Set(files.map { $0.lowercased() })
            return references.allSatisfy { uri in
                guard let path = uri.removingPercentEncoding, path.lowercased().hasSuffix(".css"),
                      path.rangeOfCharacter(from: CharacterSet(charactersIn: "\\:#?%").union(.controlCharacters)) == nil,
                      path.split(separator: "/", omittingEmptySubsequences: false)
                          .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
                return !names.contains(path.lowercased()) && !names.contains(uri.lowercased())
            }
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI ns: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            defer { stack.append(name) }
            if attributes["xml:base"] != nil || stack.count > 32 { invalid = true }
            if stack.isEmpty {
                if name != "encryption" || ns != ocf { invalid = true }
            } else if stack.count == 1 {
                if ns != enc || (name != "EncryptedKey" && name != "EncryptedData") { invalid = true }
                inResource = name == "EncryptedData"
                hasReference = false
                hasCipherData = false
            } else if name == "CipherData" && inResource {
                if stack.count != 2 || hasCipherData || ns != enc { invalid = true }
                hasCipherData = true
            } else if name == "CipherReference" {
                guard ns == enc, inResource, !hasReference, stack == ["encryption", "EncryptedData", "CipherData"],
                      let uri = attributes["URI"] else { invalid = true; return }
                references.append(uri)
                hasReference = true
            } else if name == "EncryptedData" || (inResource && (name == "CipherValue" ||
                        stack.last == "CipherData" || stack.last == "CipherReference")) {
                invalid = true
            }
            if invalid { parser.abortParsing() }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?,
                    qualifiedName: String?) {
            if stack.count == 2 && inResource && !hasReference { invalid = true }
            _ = stack.popLast()
        }
    }

    private static func write(_ data: Data, named path: String, to writer: OpaquePointer) throws {
        guard let entry = archive_entry_new() else { throw Problem.unsupported }
        defer { archive_entry_free(entry) }
        archive_entry_set_pathname(entry, path)
        archive_entry_set_filetype(entry, UInt32(S_IFREG))
        archive_entry_set_perm(entry, 0o644)
        archive_entry_set_size(entry, Int64(data.count))
        guard archive_write_header(writer, entry) == 0 else { throw Problem.unsupported }
        let length = data.withUnsafeBytes { archive_write_data(writer, $0.baseAddress, $0.count) }
        guard length == data.count, archive_write_finish_entry(writer) == 0 else { throw Problem.unsupported }
    }

    // Resolve only the directory depth inside the ZIP. A path like ../Images/a.png
    // can be valid even when ../../../Fonts/a.ttf in the same stylesheet is not.
    private static func escapesRoot(_ url: String, depth: Int) -> Bool {
        guard !url.hasPrefix("//"), !url.contains(":") else { return false }
        let path = url.prefix { $0 != "?" && $0 != "#" }
        var level = path.hasPrefix("/") ? 0 : depth
        for part in path.split(separator: "/") {
            if part == "." { continue }
            level += part == ".." ? -1 : 1
            if level < 0 { return true }
        }
        return false
    }

    // Skip CSS comments and string literals. Only the url(...) branch captures a path.
    private static func normalizeCSS(_ css: String, depth: Int) -> String {
        let token = #/(?is)/\*.*?\*/|"[^"]*"|'[^']*'|\burl\(\s*+(?:"([^"]*)"\s*|'([^']*)'\s*|([^"')]*))\)/#
        return css.replacing(token.wordBoundaryKind(.simple)) { match in
            guard let path = match.1 ?? match.2 ?? match.3 else { return String(match.0) }
            let url = path.trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty || escapesRoot(url, depth: depth) ? "none" : String(match.0)
        }
    }

    static func normalize(_ data: Data, path: String) -> Data {
        let ext = (path as NSString).pathExtension.lowercased()
        guard ["html", "xhtml", "htm", "css"].contains(ext),
              var text = String(data: data, encoding: .utf8) else { return data }
        let depth = path.split(separator: "/").dropLast().count
        if ext == "css" {
            text = normalizeCSS(text, depth: depth)
        } else {
            let hasURL = text.range(of: "url(", options: .caseInsensitive) != nil
            if hasURL {
                text = text.replacing(#/(?is)(<style\b[^>]*>)(.*?)(</style\s*>)/#) { match in
                    String(match.1) + normalizeCSS(String(match.2), depth: depth) + String(match.3)
                }
            }
            // The converter splits CSS declarations at the semicolon in &#39;.
            // A literal apostrophe is safe inside a double-quoted style attribute.
            if hasURL || text.contains("&#39;") {
                text = text.replacing(#/(?i)(\sstyle\s*=\s*")([^"<>]*)"/#) { match in
                    let css = match.2.replacingOccurrences(of: "&#39;", with: "'")
                    return String(match.1) + normalizeCSS(css, depth: depth) + "\""
                }
            }
            // Keep the anchor's content and image, removing just the invalid jump.
            text = text.replacingOccurrences(
                of: #"(?i)(<a(?=\s)[^<>]*?)\s+href\s*=\s*(["'])(?![a-z][a-z0-9+.\-]*:|//)[^"'<>?#]+\.(?:jpe?g|png|gif|webp|svg)(?:[?#][^"'<>]*)?\2"#,
                with: "$1", options: .regularExpression)
        }
        return Data(text.utf8)
    }

    // The temporary ZIP is stored uncompressed and consumed only by the converter.
    // Bound both per-entry memory and total disk use. No archive paths touch disk.
    static func writeCopy(of source: Book, to output: URL) async throws -> Bool {
        guard let input = source.openFile() else { throw Problem.unsupported }
        defer { try? input.close() }
        guard let reader = archive_read_new() else { throw Problem.unsupported }
        defer { archive_read_free(reader) }
        guard let writer = archive_write_new() else { throw Problem.unsupported }
        defer { archive_write_free(writer) }
        guard archive_read_support_format_zip(reader) == 0,
              archive_read_open_fd(reader, input.fileDescriptor, 65536) == 0,
              archive_write_set_format_zip(writer) == 0,
              archive_write_zip_set_compression_store(writer) == 0,
              archive_write_open_filename(writer, output.path) == 0 else { throw Problem.unsupported }

        try write(mimetype, named: "mimetype", to: writer)
        var files = Set<String>()
        var descriptor: Data?
        var changed = false
        var remaining = 512 * 1024 * 1024
        var buffer = [UInt8](repeating: 0, count: 65536)
        var entryCount = 0
        while true {
            try Task.checkCancellation()
            var raw: OpaquePointer?
            let status = archive_read_next_header(reader, &raw)
            if status == 1 { break } // ARCHIVE_EOF
            guard status == 0, let entry = raw,
                  let path = archive_entry_pathname(entry) else { throw Problem.unsupported }
            guard archive_entry_is_encrypted(entry) == 0 else { throw Problem.protectedResources }
            entryCount += 1
            guard entryCount <= 20000 else { throw Problem.tooLarge }
            if archive_entry_filetype(entry) == S_IFDIR { continue }
            guard archive_entry_filetype(entry) == S_IFREG else { throw Problem.unsupported }
            guard let name = String(validatingUTF8: path), name.utf8.count <= 4096, !name.contains("\\"),
                  name.split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  files.insert(name).inserted else { throw Problem.unsupported }
            let limit = name == encryption ? 1024 * 1024 : 64 * 1024 * 1024
            var bytes = Data()
            while true {
                try Task.checkCancellation()
                let length = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                guard length >= 0 else { throw Problem.unsupported }
                if length == 0 { break }
                remaining -= length
                guard remaining >= 0, bytes.count + length <= limit else { throw Problem.tooLarge }
                bytes.append(buffer, count: length)
            }

            switch name {
            case "mimetype":
                if bytes != mimetype { changed = true }
            case encryption:
                descriptor = bytes
            default:
                let fixed = normalize(bytes, path: name)
                if fixed != bytes { changed = true }
                try write(fixed, named: name, to: writer)
            }
        }

        // The descriptor can precede or follow its targets. Decide only after
        // reading the entire archive, before allowing any retry.
        if let descriptor {
            guard EncryptionIndex().onlyMissingStylesheets(descriptor, files: files) else {
                throw Problem.protectedResources
            }
            changed = true
        }
        let packages = files.filter { $0.lowercased().hasSuffix(".opf") }
        guard !packages.isEmpty else { throw Problem.unsupported }
        if !files.contains(container) {
            guard packages.count == 1, let package = packages.first else { throw Problem.ambiguousPackage }
            let escaped = package.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;")
            let xml = """
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
            <rootfiles><rootfile full-path="\(escaped)" media-type="application/oebps-package+xml"/></rootfiles>
            </container>
            """
            try write(Data(xml.utf8), named: container, to: writer)
            changed = true
        }
        guard archive_write_close(writer) == 0 else { throw Problem.unsupported }
        return changed || !files.contains("mimetype")
    }
}
