import CArchive
import Foundation

/// Retry only recognized conversion errors, without ever extracting paths from the ZIP.
enum EPUBRepair {
    enum Problem: Error { case unsupported, tooLarge }

    static func recognizes(_ diagnostic: String) -> Bool {
        diagnostic.contains("internal link target does not resolve to a generated document") ||
        diagnostic.contains("inline style declaration has no property separator") ||
        (diagnostic.contains("CSS resource path ") && diagnostic.contains(" escapes the EPUB root"))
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

        var changed = false
        var remaining = 512 * 1024 * 1024
        var buffer = [UInt8](repeating: 0, count: 65536)
        var entryCount = 0
        while true {
            try Task.checkCancellation()
            var raw: OpaquePointer?
            let status = archive_read_next_header(reader, &raw)
            if status == 1 { break } // ARCHIVE_EOF
            guard status == 0, let entry = raw, archive_entry_is_encrypted(entry) == 0,
                  let path = archive_entry_pathname(entry) else { throw Problem.unsupported }
            entryCount += 1
            guard entryCount <= 20000 else { throw Problem.tooLarge }
            if archive_entry_filetype(entry) == S_IFDIR { continue }
            guard archive_entry_filetype(entry) == S_IFREG else { throw Problem.unsupported }
            let name = String(cString: path)
            var bytes = Data()
            while true {
                try Task.checkCancellation()
                let length = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                guard length >= 0 else { throw Problem.unsupported }
                if length == 0 { break }
                remaining -= length
                guard remaining >= 0, bytes.count + length <= 64 * 1024 * 1024 else { throw Problem.tooLarge }
                bytes.append(buffer, count: length)
            }

            let fixed = normalize(bytes, path: name)
            if fixed != bytes { changed = true }
            archive_entry_set_size(entry, Int64(fixed.count))
            guard archive_write_header(writer, entry) == 0 else { throw Problem.unsupported }
            let length = fixed.withUnsafeBytes { archive_write_data(writer, $0.baseAddress, $0.count) }
            guard length == fixed.count, archive_write_finish_entry(writer) == 0 else { throw Problem.unsupported }
        }
        guard archive_write_close(writer) == 0 else { throw Problem.unsupported }
        return changed
    }
}
