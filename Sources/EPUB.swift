import Foundation

/// Owns the temporary AZW3 files for exactly one sharing session.
@MainActor
final class EPUBSession {
    private let converter: URL?
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("KindleShelf-" + UUID().uuidString, isDirectory: true)
    private var running: Process?
    private var closed = false

    init(converter: URL? = Bundle.main.url(forAuxiliaryExecutable: "epub3-kindle")) {
        self.converter = converter
    }

    func close() {
        closed = true
        if let running, running.isRunning { running.terminate() }
        try? FileManager.default.removeItem(at: folder)
    }

    enum Failure: String, Error {
        case missingTool = "应用内缺少转换工具，请重新解压完整应用。"
        case unreadable = "无法读取原文件，请重新添加。"
        case unavailable = "无法启动转换，请检查应用和临时目录。"
        case timeout = "转换超时。"
        case invalid = "转换器无法解析该 EPUB，请检查文件格式或换用其他版本。"
        case links = "EPUB 内部链接或样式引用无效，自动修复未成功。"
        case tooLarge = "EPUB 解压后过大，无法自动修复。"
        case output = "未生成有效的 AZW3 文件。"
    }

    func convert(_ source: Book) async throws -> Book {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        guard let converter, FileManager.default.isExecutableFile(atPath: converter.path) else {
            throw Failure.missingTool
        }
        guard source.format == "epub", let input = source.openFile() else { throw Failure.unreadable }
        defer { try? input.close() }

        let output = folder.appendingPathComponent(source.id.uuidString + ".azw3")
        let alias = folder.appendingPathComponent("input.epub")
        do {
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: "/dev/stdin")
            }
        } catch { throw Failure.unavailable }

        if let error = try await run(converter, input: alias, handle: input, output: output) {
            guard EPUBRepair.recognizes(error) else { throw Failure.invalid }
            let repaired = folder.appendingPathComponent(source.id.uuidString + ".epub")
            defer { try? FileManager.default.removeItem(at: repaired) }
            do {
                guard try await EPUBRepair.writeCopy(of: source, to: repaired) else { throw Failure.links }
            } catch is CancellationError {
                throw CancellationError()
            } catch EPUBRepair.Problem.tooLarge {
                throw Failure.tooLarge
            } catch { throw Failure.links }
            if let retryError = try await run(converter, input: repaired, handle: .nullDevice, output: output) {
                throw EPUBRepair.recognizes(retryError) ? Failure.links : Failure.invalid
            }
        }
        guard var book = Book(output), Self.isKF8(book) else {
            try? FileManager.default.removeItem(at: output)
            throw Failure.output
        }
        book.epubTitle = source.title
        return book
    }

    /// Capture diagnostics in the private session directory to avoid blocking on a full pipe.
    private func run(_ tool: URL, input: URL, handle: FileHandle, output: URL) async throws -> String? {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let logURL = folder.appendingPathComponent("conversion.log")
        guard FileManager.default.createFile(atPath: logURL.path, contents: nil),
              let log = try? FileHandle(forUpdating: logURL) else { throw Failure.unavailable }
        defer {
            try? log.close()
            try? FileManager.default.removeItem(at: logURL)
        }
        let process = Process()
        process.executableURL = tool
        process.currentDirectoryURL = folder
        process.standardOutput = FileHandle.nullDevice
        process.standardError = log
        process.standardInput = handle
        process.arguments = [input.path, "-o", output.path]
        do { try process.run() } catch { throw Failure.unavailable }
        running = process
        defer {
            if process.isRunning { process.terminate() }
            running = nil
        }
        let deadline = ContinuousClock.now + .seconds(180)
        while process.isRunning {
            guard !closed else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw Failure.timeout }
            try await Task.sleep(for: .milliseconds(80))
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        if process.terminationStatus == 0 { return nil }
        try? FileManager.default.removeItem(at: output)
        try log.seek(toOffset: 0)
        return String(decoding: try log.read(upToCount: 4096) ?? Data(), as: UTF8.self)
    }

    // Reject empty, truncated, or incorrectly labelled output before publishing it.
    static func isKF8(_ book: Book) -> Bool {
        guard let file = book.openFile() else { return false }
        defer { try? file.close() }
        do {
            guard let header = try file.read(upToCount: 86), header.count == 86,
                  header[60..<68] == Data("BOOKMOBI".utf8) else { return false }
            let offset = header[78..<82].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            guard offset >= 86, offset + 40 <= book.size else { return false }
            try file.seek(toOffset: offset)
            guard let record = try file.read(upToCount: 40), record.count == 40,
                  record[16..<20] == Data("MOBI".utf8), record[36..<40] == Data([0, 0, 0, 8]) else { return false }
            try file.seek(toOffset: UInt64(book.size - 4))
            return try file.read(upToCount: 4) == Data([0xE9, 0x8E, 0x0D, 0x0A])
        } catch { return false }
    }
}
