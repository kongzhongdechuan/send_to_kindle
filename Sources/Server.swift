import Foundation
import Network

/// Each GET is independent, including simultaneous downloads of the same book.
struct TransferProgress: Identifiable {
    let id = UUID()
    let book: Book
    var sent: Int64 = 0
    var finished = false

    var fraction: Double { Double(sent) / Double(book.size) }
    var percent: Int { sent == book.size ? 100 : min(99, Int(fraction * 100)) }
    var sizes: String {
        let amount = sent == 0 ? "0 B" : ByteCountFormatter.string(fromByteCount: sent, countStyle: .file)
        return "\(amount) / \(book.displaySize)"
    }
    var result: String {
        sent == book.size ? "已发送《\(book.title)》100%，请在 Kindle 书库确认。"
                          : "《\(book.title)》传输中断（\(percent)%），请重新点击下载。"
    }
}

/// All mutable server and transfer state lives on one serial queue.
final class BookServer {
    enum Event {
        case ready(String)
        case failed(String)
        case transfer(TransferProgress)
    }

    private let queue = DispatchQueue(label: "local.kindleshelf.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Transfer] = [:]

    func start(address: String, port: UInt16 = 6789, books: [Book], report: @escaping (Event) -> Void) {
        // Raw EPUB files are inputs only, even when conversion fails.
        let books = books.filter { Book.transferFormats.contains($0.format) }
        queue.async { [self] in
            self.close()
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address),
                                                          port: NWEndpoint.Port(rawValue: port)!)
                let listener = try NWListener(using: params)
                self.listener = listener
                let page = libraryPage(books)
                let downloads = books.flatMap(\.downloads).reduce(into: [String: Book.Download]()) {
                    $0[$1.path] = $1
                }
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        report(.ready("http://\(address):\(listener.port!.rawValue)"))
                    case .failed(let error), .waiting(let error):
                        self.close()
                        report(.failed(error.localizedDescription))
                    default: break
                    }
                }
                listener.newConnectionHandler = { [weak self, weak listener] connection in
                    guard let self, let listener, self.listener === listener,
                          self.clients.count < 12, let bound = listener.port else {
                        connection.cancel()
                        return
                    }
                    let key = ObjectIdentifier(connection)
                    let client = Transfer(connection, host: "\(address):\(bound.rawValue)",
                                          downloads: downloads, page: page, report: report) { [weak self] in
                        self?.clients[key] = nil
                    }
                    self.clients[key] = client
                    client.start(on: self.queue)
                }
                listener.start(queue: self.queue)
            } catch {
                report(.failed(error.localizedDescription))
            }
        }
    }

    func stop() { queue.async { self.close() } }

    private func close() {
        listener?.cancel()
        listener = nil
        for transfer in clients.values { transfer.finish() }
        clients.removeAll()
    }
}

private final class Transfer {
    private let connection: NWConnection
    private let host: String
    private let downloads: [String: Book.Download]
    private let page: Data
    private let report: (BookServer.Event) -> Void
    private let completed: () -> Void
    private var progress: TransferProgress?
    private var nextUpdate = ContinuousClock.now
    private var buffer = Data()
    private var timer: DispatchSourceTimer?
    private var file: FileHandle?
    private var finished = false

    init(_ connection: NWConnection, host: String, downloads: [String: Book.Download], page: Data,
         report: @escaping (BookServer.Event) -> Void, completed: @escaping () -> Void) {
        self.connection = connection
        self.host = host
        self.downloads = downloads
        self.page = page
        self.report = report
        self.completed = completed
    }

    func start(on queue: DispatchQueue) {
        let timeout = DispatchSource.makeTimerSource(queue: queue)
        timeout.schedule(deadline: .now() + 15)
        timeout.setEventHandler { [weak self] in self?.finish() }
        timeout.resume()
        timer = timeout
        connection.start(queue: queue)
        receive()
    }

    func finish() {
        guard !finished else { return }
        finished = true
        timer?.cancel()
        try? file?.close()
        connection.cancel()
        if var progress {
            progress.finished = true
            report(.transfer(progress))
        }
        completed()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, end, error in
            guard let self, !self.finished else { return }
            guard error == nil, let data else { return self.finish() }
            self.buffer.append(data)
            guard self.buffer.count <= 16384 else { return self.reply("431 Request Header Fields Too Large") }
            if let range = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.route(String(decoding: self.buffer[..<range.lowerBound], as: UTF8.self))
            } else if end {
                self.finish()
            } else {
                self.receive()
            }
        }
    }

    private func route(_ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3 else { return reply("400 Bad Request") }
        let head = parts[0] == "HEAD"
        guard head || parts[0] == "GET" else { return reply("405 Method Not Allowed", ["Allow: GET, HEAD"]) }
        let hosts = lines.dropFirst().filter { $0.lowercased().hasPrefix("host:") }
        guard (hosts.isEmpty && parts[2] == "HTTP/1.0") ||
            (hosts.count == 1 && hosts[0].dropFirst(5).trimmingCharacters(in: .whitespaces) == host)
            else { return reply("400 Bad Request") }
        if parts[1] == "/" {
            return reply("200 OK", ["Content-Type: text/html; charset=utf-8"], page, head: head)
        }
        guard let download = downloads[String(parts[1])] else {
            return reply("404 Not Found")
        }
        let book = download.book
        guard let handle = book.openFile() else {
            return reply("410 Gone", ["Content-Type: text/plain; charset=utf-8"],
                         Data("文件已移动或更改，请在发送设备上重新添加。".utf8), head: head)
        }
        file = handle
        if !head {
            let initial = TransferProgress(book: book)
            progress = initial
            report(.transfer(initial))
        }
        send(headers("200 OK", download.headers, book.size)) { [weak self] in
            if head { self?.finish() } else { self?.stream() }
        }
    }

    private func headers(_ status: String, _ fields: [String], _ length: Int64) -> Data {
        let lines = ["HTTP/1.1 \(status)", "Connection: close", "Cache-Control: no-store",
                     "Content-Length: \(length)"] + fields + ["", ""]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private func reply(_ status: String, _ fields: [String] = [], _ body: Data = Data(), head: Bool = false) {
        var data = headers(status, fields, Int64(body.count))
        if !head { data.append(body) }
        send(data) { [weak self] in self?.finish() }
    }

    private func stream() {
        guard var progress else { return finish() }
        let remaining = progress.book.size - progress.sent
        guard let data = try? file?.read(upToCount: min(Int(remaining), 131072)),
              !data.isEmpty else { return finish() }
        let count = Int64(data.count)
        send(data) { [weak self] in
            guard let self else { return }
            // Count only blocks processed by the network stack, never reads or HTTP headers.
            progress.sent += count
            self.progress = progress
            if progress.sent == progress.book.size { return self.finish() }
            let now = ContinuousClock.now
            if now >= self.nextUpdate {
                self.report(.transfer(progress))
                self.nextUpdate = now + .milliseconds(200)
            }
            self.stream()
        }
    }

    private func send(_ data: Data, then next: @escaping () -> Void) {
        timer?.schedule(deadline: .now() + 60)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.finished else { return }
            if error == nil { next() } else { self.finish() }
        })
    }
}
