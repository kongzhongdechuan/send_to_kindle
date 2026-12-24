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
        let clean = EPUBRepair.normalize(Data((markup + keep).utf8), ext: "xhtml")
        precondition(clean == Data((#"<a id="front"><img src="cover.JPG"/>封面</a>"# + keep).utf8))
        let css = EPUBRepair.normalize(Data("src:url(' ');background:url(cover.png)".utf8), ext: "css")
        precondition(css == Data("src:none;background:url(cover.png)".utf8))
        let broken = try Data(contentsOf: URL(fileURLWithPath: "Tests/封面链接与空样式.epub"))
        let input = try sample("Broken links.epub", content: broken)
        let corrected = try await session.convert(Book(input)!)
        let fixed = try Data(contentsOf: corrected.url)
        let preserved = try Data(contentsOf: input)
        precondition(EPUBSession.isKF8(corrected) && preserved == broken)
        // The converter stores the fixture’s only image (the PNG cover) as JPEG.
        precondition(fixed.range(of: Data([0xff, 0xd8, 0xff, 0xe0])) != nil)
        let files = try fm.contentsOfDirectory(atPath: corrected.url.deletingLastPathComponent().path)
        precondition(files.allSatisfy { $0 == "input.epub" || $0.hasSuffix(".azw3") })
        print("PASS: invalid image jumps and empty CSS URLs repaired, cover retained, input unchanged")
        try verifyDownloads(books + [output, corrected], source, [payload, mobi, converted, fixed])
        session.close()
        let unchanged = try Data(contentsOf: epub)
        precondition(unchanged == original && !fm.fileExists(atPath: output.url.deletingLastPathComponent().path))
        print("PASS: EPUB → KF8, invalid file, multiple books, source preserved, temporary files removed")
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
        let links = html.components(separatedBy: "href=\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
        precondition(links == books.map(\.path))
        precondition(html.contains("中文 测试") && html.contains("由 EPUB 转换"))
        _ = try fetch(source.path, status: 404)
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
        for (i, path) in links.enumerated() {
            let content = expected[i]
            let ext = i == 1 ? "mobi" : "azw3"
            precondition(path.hasSuffix("." + ext))
            let filename = String(path.split(separator: "/").last!)
            let headers = String(decoding: try fetch(path, method: "HEAD"), as: UTF8.self)
            let mime = ext == "mobi" ? "application/x-mobipocket-ebook" : "application/vnd.amazon.mobi8-ebook"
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
        try fm.removeItem(at: books[0].url)
        try fm.removeItem(at: books[1].url)
        _ = try fetch(links[0], status: 410)
        _ = try fetch(links[1], status: 410)
        precondition(updates.isEmpty)
        print("PASS: progress, interruption, retry, converted sizes, no events for HEAD or errors")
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
