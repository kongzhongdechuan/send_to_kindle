import Foundation
import Network

/// All mutable server and transfer state lives on one serial queue.
final class BookServer {
    enum Event {
        case ready(String)
        case failed(String)
        case sent(String)
    }

    private let queue = DispatchQueue(label: "local.kindleshelf.server")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: Transfer] = [:]

    func start(address: String, port: UInt16 = 6789, books: [Book], report: @escaping (Event) -> Void) {
        // Raw EPUB files are inputs only, even when conversion fails.
        let books = books.filter { $0.format == "azw3" || $0.format == "mobi" }
        queue.async {
            self.close()
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address),
                                                          port: NWEndpoint.Port(rawValue: port)!)
                let listener = try NWListener(using: params)
                self.listener = listener
                let page = libraryPage(books)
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
                                          books: books, page: page) { [weak self] title in
                        self?.clients[key] = nil
                        if let title { report(.sent(title)) }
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
    private let books: [Book]
    private let page: Data
    private let completed: (String?) -> Void
    private var buffer = Data()
    private var timer: DispatchSourceTimer?
    private var file: FileHandle?
    private var finished = false

    init(_ connection: NWConnection, host: String, books: [Book], page: Data,
         completed: @escaping (String?) -> Void) {
        self.connection = connection
        self.host = host
        self.books = books
        self.page = page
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

    func finish(_ title: String? = nil) {
        guard !finished else { return }
        finished = true
        timer?.cancel()
        try? file?.close()
        connection.cancel()
        completed(title)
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
        guard let book = books.first(where: { $0.path == parts[1] }) else {
            return reply("404 Not Found")
        }
        guard let handle = book.openFile() else {
            return reply("410 Gone", ["Content-Type: text/plain; charset=utf-8"],
                         Data("文件已移动或更改，请在 Mac 上重新添加。".utf8), head: head)
        }
        file = handle
        send(headers("200 OK", book.headers, book.size)) { [weak self] in
            if head { self?.finish() } else { self?.stream(book, remaining: book.size) }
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

    private func stream(_ book: Book, remaining: Int64) {
        guard remaining > 0 else { return finish(book.title) }
        guard let data = try? file?.read(upToCount: min(Int(remaining), 131072)),
              !data.isEmpty else { return finish() }
        send(data) { [weak self] in self?.stream(book, remaining: remaining - Int64(data.count)) }
    }

    private func send(_ data: Data, then next: @escaping () -> Void) {
        timer?.schedule(deadline: .now() + 60)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, !self.finished else { return }
            if error == nil { next() } else { self.finish() }
        })
    }
}
