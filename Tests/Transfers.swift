import Foundation

@main
struct Tests {
    static func main() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let payload = Data(repeating: 0xFE, count: 4013446)
        let mobi = Data([0, 1, 2, 3])
        func sample(_ name: String, content: Data) throws -> URL {
            let url = dir.appendingPathComponent(name)
            try content.write(to: url)
            return url
        }
        let a = try sample("三体 & <1> (中文, 含空格).AZW3", content: payload)
        let b = try sample("Sample.mobi", content: mobi)
        let c = try sample("Ignore.epub", content: mobi)
        let link = dir.appendingPathComponent("link.mobi")
        try fm.createSymbolicLink(at: link, withDestinationURL: a)
        let books = [a, b, c, link, dir].compactMap(Book.init)
        precondition(books.count == 2)
        let server = BookServer()
        let started = DispatchSemaphore(value: 0)
        let sent = DispatchSemaphore(value: 0)
        var url = ""
        server.start(address: "127.0.0.1", port: 0, books: books) { event in
            switch event {
            case .ready(let base): url = base; started.signal()
            case .failed(let message): print("Server failed: \(message)"); exit(1)
            case .sent(let name): print("Sent \(name)"); sent.signal()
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
        for (path, ext, content) in [(links[0], "azw3", payload), (links[1], "mobi", mobi)] {
            precondition(path.hasSuffix("." + ext))
            let filename = String(path.split(separator: "/").last!)
            let headers = String(decoding: try fetch(path, method: "HEAD"), as: UTF8.self)
            let mime = ext == "mobi" ? "application/x-mobipocket-ebook" : "application/vnd.amazon.mobi8-ebook"
            precondition(headers.contains("Content-Length: \(content.count)") && headers.contains("Content-Type: \(mime)\r\n"))
            precondition(headers.contains("Content-Disposition: attachment; filename=\"\(filename)\"\r\n"))
            precondition(!headers.contains("filename*"))
            let bytes = try fetch(path)
            precondition(bytes == content && sent.wait(timeout: .now() + 3) == .success)
            print("Verified \(filename), \(bytes.count) bytes")
        }
        _ = try fetch(links[1].replacingOccurrences(of: ".mobi", with: ".azw"), status: 404)
        _ = try fetch("/../Sample.mobi", status: 404)
        _ = try fetch("/books/other.azw3", status: 404)
        _ = try fetch("/", method: "POST", status: 405)
        _ = try fetch(links[0].replacingOccurrences(of: ".azw3", with: ".mobi"), status: 404)
        try fm.removeItem(at: a)
        try fm.removeItem(at: b)
        _ = try fetch(links[0], status: 410)
        _ = try fetch(links[1], status: 410)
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
