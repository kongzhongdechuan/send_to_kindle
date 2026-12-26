import Foundation

@main
struct Tests {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let payload = Data(repeating: 0xFE, count: 16 * 1024 * 1024 + 137)
        let mobi = Data([0, 1, 2, 3])
        func sample(_ name: String, content: Data) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try content.write(to: url)
            return url
        }
        let a = try sample("三体 & <1> (中文, 含空格).AZW3", content: payload)
        let b = try sample("Sample.mobi", content: mobi)
        let c = try sample("Ignore.pdf", content: mobi)
        let original = try Data(contentsOf: URL(fileURLWithPath: "Tests/中文 测试.epub"))
        let epub = try sample("中文 测试.EPUB", content: original)
        let source = Book(epub)!
        let bad = try sample("Empty Book.epub", content: mobi)
        let link = dir.appendingPathComponent("link.mobi")
        try fm.createSymbolicLink(at: link, withDestinationURL: a)
        let books = [a, b, c, link, dir].compactMap(Book.init)
        precondition(books.count == 2)
        let session = EPUBSession(converter: URL(fileURLWithPath: ".build/converter/epub3-kindle"))
        defer { session.close() }
        do {
            _ = try await session.convert(Book(bad)!)
            fatalError("Invalid EPUB was converted")
        } catch EPUBSession.Failure.invalid {}
        // A warning alone is insufficient. Check that the tool sees an ordinary
        // private file and that a truncated output is never published.
        let stub = try sample("warning-tool", content: Data("""
        #!/bin/sh
        test -f "$1" && test ! -L "$1" || exit 2
        echo 'warning[W004]: unsupported CSS' >&2
        echo truncated > "$3"
        exit 1
        """.utf8))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let warning = EPUBSession(converter: stub)
        defer { warning.close() }
        do {
            _ = try await warning.convert(source)
            fatalError("Accepted truncated output after warning")
        } catch EPUBSession.Failure.output {}
        let output = try await session.convert(source)
        let converted = try Data(contentsOf: output.url)
        precondition(output.title == "中文 测试" && output.format == "azw3")
        precondition(converted != original && converted[60..<68] == Data("BOOKMOBI".utf8))
        precondition(converted.range(of: Data("一封来自书架的信".utf8)) != nil)
        precondition(EPUBSession.isKF8(output))
        let second = try await session.convert(Book(try sample("Second.epub", content: original))!)
        precondition(second.url != output.url && EPUBSession.isKF8(second))
        let markup = #"<a id="front" href="cover.JPG"><img src="cover.JPG"/>封面</a>"#
        let keep = #"<a href="chapter.xhtml">章节</a><a data-href="other.png" href="https://example.com/image.png">图</a>"#
        let clean = EPUBRepair.normalize(Data((markup + keep).utf8), path: "page.xhtml")
        precondition(clean == Data((#"<a id="front"><img src="cover.JPG"/>封面</a>"# + keep).utf8))
        let css = EPUBRepair.normalize(Data("src:url(' ');background:url(cover.png)".utf8), path: "style.css")
        precondition(css == Data("src:none;background:url(cover.png)".utf8))
        let valid = #"url(../Images/a.png),url('../../Fonts/b.ttf'),url(https://example.org/a.png)"#
        let paths = #"src:URL( "../../../Fonts/中文.ttf" ),url(../a/../../../b.ttf),"# + valid
        let repaired = EPUBRepair.normalize(Data(paths.utf8), path: "OEBPS/Styles/book.CSS")
        precondition(repaired == Data(("src:none,none," + valid).utf8))
        let inline = #"<style>p{background:url(../a)}</style><p style="font-family:&#39;Test&#39;;background:url()">&#39;</p>"#
        let expected = #"<style>p{background:none}</style><p style="font-family:'Test';background:none">&#39;</p>"#
        precondition(EPUBRepair.normalize(Data(inline.utf8), path: "page.html") == Data(expected.utf8))
        // The first attempt fails on an out-of-root font URL. After repair, the
        // sibling selector p + p produces a warning and a valid file (exit 1).
        let fonts = try Data(contentsOf: URL(fileURLWithPath: "Tests/越界字体与排版警告.epub"))
        let fontInput = try sample("Font fallback.epub", content: fonts)
        let fallback = try await session.convert(Book(fontInput)!)
        let fontOutput = try Data(contentsOf: fallback.url)
        let fontOriginal = try Data(contentsOf: fontInput)
        precondition(EPUBSession.isKF8(fallback) && fontOriginal == fonts)
        precondition(fontOutput.range(of: Data("一封来自书架的信".utf8)) != nil)
        print("PASS: out-of-root font repaired, valid KF8 retained after CSS warning")
        let broken = try Data(contentsOf: URL(fileURLWithPath: "Tests/封面链接与空样式.epub"))
        let input = try sample("Broken links.epub", content: broken)
        let corrected = try await session.convert(Book(input)!)
        let fixed = try Data(contentsOf: corrected.url)
        let preserved = try Data(contentsOf: input)
        precondition(EPUBSession.isKF8(corrected) && preserved == broken)
        // The converter stores the fixture’s only image (the PNG cover) as JPEG.
        precondition(fixed.range(of: Data([0xff, 0xd8, 0xff, 0xe0])) != nil)
        try await verifyRecovery(session, in: dir, original: original)
        let files = try fm.contentsOfDirectory(atPath: corrected.url.deletingLastPathComponent().path)
        precondition(files.allSatisfy { $0.hasSuffix(".azw3") })
        print("PASS: invalid image jumps and empty CSS URLs repaired, cover retained, input unchanged")
        let documents = dir.appendingPathComponent("documents", isDirectory: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: false)
        let direct = try sample("图文原书.AZW3", content: fixed)
        let usb = EPUBSession(converter: URL(fileURLWithPath: ".build/converter/epub3-kindle"))
        let first = try await usb.exportAZW3(Book(direct)!, to: documents)
        let again = try await usb.exportAZW3(Book(direct)!, to: documents)
        let generated = try await usb.exportAZW3(source, to: documents)
        do {
            _ = try await usb.exportAZW3(Book(b)!, to: documents)
            fatalError("Non-AZW3 file was renamed as AZW3")
        } catch EPUBSession.Failure.unreadable {}
        usb.close()
        let contents = try fm.contentsOfDirectory(atPath: documents.path)
        precondition(Set(contents) == ["图文原书.azw3", "图文原书 (2).azw3", "中文 测试.azw3"])
        for copy in [first, again] {
            let copied = try Data(contentsOf: copy)
            precondition(copied == fixed && EPUBSession.isKF8(Book(copy)!))
        }
        precondition(EPUBSession.isKF8(Book(generated)!))
        print("PASS: offline AZW3 export, byte equality, EPUB to KF8, no overwrites or partial files")
        try verifyDownloads(books + [output, corrected, fallback], source, [payload, mobi, converted, fixed, fontOutput])
        session.close()
        let unchanged = try Data(contentsOf: epub)
        precondition(unchanged == original && !fm.fileExists(atPath: output.url.deletingLastPathComponent().path))
        print("PASS: EPUB → KF8, invalid file, multiple books, source preserved, temporary files removed")
    }

    // Build variations of our own two-chapter book. No user books or keys
    // are needed and the converter runs against real ZIP files.
    @MainActor static func verifyRecovery(_ session: EPUBSession, in dir: URL, original: Data) async throws {
        let fm = FileManager.default
        func variant(removing: [String] = [], adding: [(String, String)] = []) throws -> Book {
            let path = dir.appendingPathComponent(UUID().uuidString + ".epub")
            try original.write(to: path)
            func zip(_ arguments: [String]) throws {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                process.currentDirectoryURL = dir
                process.arguments = ["-q"] + arguments
                try process.run()
                process.waitUntilExit()
                precondition(process.terminationStatus == 0)
            }
            if !removing.isEmpty { try zip(["-d", path.path] + removing) }
            for (name, content) in adding {
                let url = dir.appendingPathComponent(name)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(content.utf8).write(to: url)
            }
            if !adding.isEmpty { try zip([path.path] + adding.map { $0.0 }) }
            return Book(path)!
        }
        func expect(_ failure: EPUBSession.Failure, _ book: Book) async throws {
            do {
                _ = try await session.convert(book)
                fatalError("Unexpected conversion, expected \(failure)")
            } catch let actual as EPUBSession.Failure {
                precondition(actual == failure, "Expected \(failure), got \(actual)")
            }
        }
        func descriptor(_ paths: [String]) -> (String, String) {
            let entries = paths.map {
                #"<e:EncryptedData><e:CipherData><e:CipherReference URI="\#($0)"/></e:CipherData></e:EncryptedData>"#
            }.joined()
            return ("META-INF/encryption.xml", """
                <encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
                            xmlns:e="http://www.w3.org/2001/04/xmlenc#">
                <e:EncryptedKey Id="KEY"/>\(entries)</encryption>
                """)
        }
        let stale = descriptor(["EPUB/styles/obsolete.css", "EPUB/other.css"])
        let book = try variant(adding: [stale])
        let before = try Data(contentsOf: book.url)
        let shared = try await session.convert(book)
        let exported = try await session.exportAZW3(book, to: dir)
        let after = try Data(contentsOf: book.url)
        precondition(before == after && EPUBSession.isKF8(shared) && EPUBSession.isKF8(Book(exported)!))
        var damaged = try Data(contentsOf: exported)
        damaged.replaceSubrange(86..<90, with: damaged[78..<82])
        try damaged.write(to: exported)
        precondition(!EPUBSession.isKF8(Book(exported)!))
        let existing = ("EPUB/styles/current.css", "p { color: black }")
        try await expect(.protectedResources, variant(adding: [
            descriptor(["EPUB/obsolete.css", "EPUB/styles/%63urrent.css"]), existing
        ]))
        for paths in [[], ["EPUB/first.xhtml"], ["../absent.css"], ["https://example.com/a.css"]] {
            try await expect(.protectedResources, variant(adding: [descriptor(paths)]))
        }
        try await expect(.protectedResources, variant(adding: [(stale.0, String(stale.1.dropLast(3)))]))
        let container = "META-INF/container.xml"
        for input in [try variant(removing: ["mimetype", container], adding: [stale]),
                      try variant(adding: [("mimetype", "application/epub+zip\n")]),
                      try variant(removing: [container])] {
            let result = try await session.convert(input)
            precondition(EPUBSession.isKF8(result))
        }
        try await expect(.ambiguousPackage, variant(removing: [container], adding: [("other.opf", "<package/>")]))
        try await expect(.missingEntry, variant(removing: ["EPUB/second.xhtml"], adding: [stale]))
        print("PASS: stale stylesheet references, protection checks, package recovery, missing chapter, KF8 offsets")
    }

    static func verifyDownloads(_ books: [Book], _ source: Book, _ expected: [Data]) throws {
        let fm = FileManager.default
        let server = BookServer()
        let started = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        var updates: [TransferProgress] = []
        var url = ""
        server.start(address: "127.0.0.1", port: 0, books: books + [source]) { event in
            switch event {
            case .ready(let base): url = base; started.signal()
            case .failed(let message): print("Server failed: \(message)"); exit(1)
            case .transfer(let update):
                updates.append(update)
                if update.finished { finished.signal() }
            }
        }
        guard started.wait(timeout: .now() + 10) == .success else { print("Start timeout"); exit(1) }
        print("Testing \(url)")
        func fetch(_ path: String, method: String = "GET", status: Int = 200) throws -> Data {
            let proc = Process(), pipe = Pipe()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            proc.arguments = ["-q", "--noproxy", "*", "--max-time", "5", "-sS", "--path-as-is",
                              "-w", "%{http_code}"] + (method == "HEAD" ? ["-I"] : ["-X", method]) + [url + path]
            proc.standardOutput = pipe
            try proc.run()
            var data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0, data.suffix(3) == Data(String(status).utf8) else {
                print("Unexpected response for \(method) \(path): \(String(decoding: data.prefix(128), as: UTF8.self))")
                exit(1)
            }
            data.removeLast(3)
            return data
        }
        let html = String(decoding: try fetch("/"), as: UTF8.self)
        precondition(html.contains("三体 &amp; &lt;1&gt;") && !html.contains("Ignore"))
        let pageLinks = html.components(separatedBy: "href=\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
        let links = books.map(\.path)
        let routes = links.enumerated().flatMap { i, path -> [(Int, String)] in
            if path.hasSuffix(".azw3") { return [(i, path), (i, path.replacingOccurrences(of: "/book-", with: "/kpw3-"))] }
            return [(i, path)]
        }
        precondition(pageLinks == routes.map { $0.1 })
        precondition(pageLinks.filter { $0.hasSuffix(".mobi") } == [books[1].path])
        precondition(!pageLinks.contains { $0.hasSuffix(".azw") })
        precondition(html.contains("待下载书籍 · \(books.count)") && html.contains("KPW3 下载 AZW3"))
        precondition(html.contains("width:1072px") && html.contains("font-size:42px"))
        precondition(html.contains("中文 测试") && html.contains("由 EPUB 转换"))
        _ = try fetch(source.path, status: 404)
        _ = try fetch(source.path.replacingOccurrences(of: ".epub", with: ".azw"), status: 404)
        let slow = Process()
        slow.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        slow.arguments = ["-q", "--noproxy", "*", "--limit-rate", "64k", "--max-time", "1",
                          "-s", "-o", "/dev/null", url + links[0]]
        try slow.run()
        slow.waitUntilExit()
        precondition(slow.terminationStatus == 28 && finished.wait(timeout: .now() + 5) == .success)
        let interrupted = updates.last!
        precondition(interrupted.finished && interrupted.sent > 0 && interrupted.percent < 100)
        precondition(interrupted.result.contains("中断"))
        updates.removeAll()
        for (i, path) in routes {
            let content = expected[i]
            let ext = books[i].format
            precondition(path.hasSuffix("." + ext))
            let filename = String(path.split(separator: "/").last!)
            let headers = String(decoding: try fetch(path, method: "HEAD"), as: UTF8.self)
            let mime = ext == "mobi" ? "application/x-mobipocket-ebook" :
                (filename.hasPrefix("kpw3-") ? "application/x-mobi8-ebook" : "application/vnd.amazon.mobi8-ebook")
            precondition(headers.contains("Content-Length: \(content.count)") && headers.contains("Content-Type: \(mime)\r\n"))
            precondition(headers.contains("Content-Disposition: attachment; filename=\"\(filename)\"\r\n"))
            precondition(!headers.contains("filename*"))
            precondition(updates.isEmpty)
            let bytes = try fetch(path)
            precondition(bytes == content && finished.wait(timeout: .now() + 3) == .success)
            let last = updates.last!
            precondition(last.id != interrupted.id && last.finished && last.percent == 100)
            precondition(last.sent == content.count && updates.first?.sent == 0)
            precondition(updates.allSatisfy { $0.id == last.id && $0.book.id == books[i].id })
            precondition(zip(updates, updates.dropFirst()).allSatisfy { !$0.finished && $0.sent < $1.sent })
            if i == 0 { precondition(updates.contains { $0.sent > 0 && !$0.finished }) }
            updates.removeAll()
            print("Verified \(filename), \(bytes.count) bytes")
        }
        _ = try fetch(links[1].replacingOccurrences(of: ".mobi", with: ".azw"), status: 404)
        _ = try fetch("/../Sample.mobi", status: 404)
        _ = try fetch("/books/other.azw3", status: 404)
        _ = try fetch("/", method: "POST", status: 405)
        _ = try fetch(links[0].replacingOccurrences(of: ".azw3", with: ".mobi"), status: 404)
        let kpw3 = links[0].replacingOccurrences(of: "/book-", with: "/kpw3-")
        _ = try fetch(String(links[0].dropLast()), status: 404)
        _ = try fetch(kpw3.replacingOccurrences(of: ".azw3", with: ".mobi"), status: 404)
        _ = try fetch(links[1].replacingOccurrences(of: "/book-", with: "/kpw3-"), status: 404)
        try fm.removeItem(at: books[0].url)
        try fm.removeItem(at: books[1].url)
        _ = try fetch(links[0], status: 410)
        _ = try fetch(kpw3, status: 410)
        _ = try fetch(links[1], status: 410)
        precondition(updates.isEmpty)
        print("PASS: standard and KPW3 AZW3 downloads, progress, interruption, retry, no events for HEAD or errors")
        server.stop()
        Thread.sleep(forTimeInterval: 0.25)
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        check.arguments = ["-q", "-s", "--noproxy", "*", "--max-time", "2", url]
        try check.run()
        check.waitUntilExit()
        precondition(check.terminationStatus == 7)
        print("PASS: filtering, listing, headers, streaming, invalid requests, removed file, shutdown")
    }
}
