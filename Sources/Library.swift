import Foundation

struct Book: Identifiable {
    static let transferFormats = ["azw3", "mobi"]
    let id = UUID()
    let url: URL
    let size: Int64
    let inode: UInt64

    #if os(iOS) || DIRECT_TRANSFER_ONLY
    static let formats = transferFormats
    var title: String { url.deletingPathExtension().lastPathComponent }
    var downloadLabel: String { format.uppercased() + " 原书" }
    #else
    static let formats = transferFormats + ["epub"]
    var epubTitle: String?
    var title: String { epubTitle ?? url.deletingPathExtension().lastPathComponent }
    var downloadLabel: String { epubTitle == nil ? format.uppercased() + " 原书" : "AZW3（由 EPUB 转换）" }
    #endif

    var format: String { url.pathExtension.lowercased() }
    var displaySize: String { ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }

    var path: String { Download(book: self).path }

    var downloads: [Download] {
        guard Self.transferFormats.contains(format) else { return [] }
        var links = [Download(book: self)]
        if format == "azw3" { links.append(Download(book: self, kpw3: true)) }
        return links
    }

    struct Download {
        let book: Book
        var kpw3 = false
        // The old Kindle type identifier is for KF8/AZW3. Never change the
        // extension or the payload to match a different reader.
        private var filename: String {
            let prefix = kpw3 ? "kpw3" : "book"
            return "\(prefix)-\(book.id.uuidString.prefix(8)).\(book.format)"
        }
        var path: String { "/books/\(book.id.uuidString)/\(filename)" }
        var label: String {
            kpw3 ? "KPW3 下载 AZW3" : "下载 \(book.downloadLabel) · \(book.displaySize)"
        }
        var headers: [String] {
            let mime: String
            if book.format == "mobi" { mime = "application/x-mobipocket-ebook" }
            else { mime = kpw3 ? "application/x-mobi8-ebook" : "application/vnd.amazon.mobi8-ebook" }
            return ["Content-Type: \(mime)", "Content-Disposition: attachment; filename=\"\(filename)\""]
        }
    }

    init?(_ url: URL) {
        guard url.isFileURL, Self.formats.contains(url.pathExtension.lowercased()),
              let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let length = info[.size] as? NSNumber, length.int64Value > 0,
              let number = info[.systemFileNumber] as? NSNumber,
              FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        self.url = url.standardizedFileURL
        size = length.int64Value
        inode = number.uint64Value
    }

    func openFile() -> FileHandle? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_ino == inode, info.st_size == size else { return nil }
        return file
    }
}

func libraryPage(_ books: [Book]) -> Data {
    let rows = books.map { book in
        let title = book.title.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let links = book.downloads.map { "<a href=\"\($0.path)\">\($0.label)</a>" }.joined(separator: "\n")
        return "<div><b>\(title)</b>\(links)</div>"
    }.joined(separator: "\n")
    // Older Kindle browsers can use this page with scripts and images disabled.
    return Data("""
    <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <title>传书到 Kindle</title><style>
    body{margin:5%;color:black;background:white;font:20px/1.5 sans-serif}
    h1{font-size:1.3em;margin:0;border-bottom:3px solid}
    div{padding:1.1em 0;border-bottom:1px solid;overflow:hidden}
    b{display:block;word-wrap:break-word}
    a{display:inline-block;color:black;text-decoration:none;border:2px solid;
    font-weight:bold;padding:.5em .75em;border-radius:.3em;margin:.7em .5em 0 0}
    /* The older Paperwhite browser lays out a 6-inch page at 1072 CSS px. */
    @media screen and (width:1072px), screen and (min-width:960px) and (max-width:1080px) and (min-height:1100px){
    body{font-size:42px}
    b{word-break:break-all}
    a{display:block;text-align:center;margin-right:0;border-width:3px}
    }
    </style></head><body><h1>待下载书籍 · \(books.count)</h1>\(rows)
    </body></html>
    """.utf8)
}

func localAddresses() -> [String] {
    var first: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&first) == 0 else { return [] }
    defer { freeifaddrs(first) }
    var result: [String] = []
    var cursor = first
    while let item = cursor?.pointee {
        cursor = item.ifa_next
        guard String(cString: item.ifa_name).hasPrefix("en"),
              item.ifa_flags & UInt32(IFF_UP) != 0,
              let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET else { continue }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer,
                          socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
        let ip = String(cString: buffer)
        let parts = ip.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { continue }
        if parts[0] == 10 || (parts[0] == 192 && parts[1] == 168) ||
            (parts[0] == 172 && (16...31).contains(parts[1])) {
            result.append(ip)
        }
    }
    return result
}
