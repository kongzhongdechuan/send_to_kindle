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
        case invalid = "无法识别 EPUB 结构，请确认文件完整且格式正确。"
        case protectedResources = "存在加密资源或无法核实的加密声明，请使用无 DRM 的完整版本。"
        case ambiguousPackage = "EPUB 缺少入口且有多份书目，无法确定阅读顺序。"
        case missingEntry = "EPUB 缺少书目引用的文件，请重新下载完整版本。"
        case markup = "EPUB 内的 XML 或章节标签有误，无法完整转换。"
        case unsupported = "转换器暂不支持此书的排版或结构。"
        case links = "EPUB 内部链接或样式引用无效，自动修复未成功。"
        case tooLarge = "EPUB 解压后过大，无法自动修复。"
        case output = "未生成有效的 AZW3 文件。"
        case export = "无法写入目标文件夹，请检查连接、可用空间和写入权限。"

        // Diagnostics select a message, never which repairs are allowed.
        static func explain(_ diagnostic: String) -> Failure {
            let message = diagnostic.lowercased()
            if message.contains("encryption.xml") || message.contains("encrypted") { return .protectedResources }
            if message.contains("missing epub entry") { return .missingEntry }
            if message.contains("xml error") { return .markup }
            if message.contains("link target") || message.contains("position target") ||
                message.contains("css resource") || message.contains("inline style") { return .links }
            if message.contains("unsupported") { return .unsupported }
            return .invalid
        }
    }

    func convert(_ source: Book) async throws -> Book {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        guard let converter, FileManager.default.isExecutableFile(atPath: converter.path) else {
            throw Failure.missingTool
        }
        guard source.format == "epub" else { throw Failure.unreadable }
        // Each conversion owns its output, even if a previous copy is still shared.
        let attempt = UUID().uuidString
        let output = folder.appendingPathComponent(attempt + ".azw3")
        let input = folder.appendingPathComponent(attempt + ".epub")
        do {
            if !FileManager.default.fileExists(atPath: folder.path) {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            }
        } catch { throw Failure.unavailable }

        defer { try? FileManager.default.removeItem(at: input) }
        try await Self.stage(source, at: input)
        if let error = try await run(converter, input: input, output: output) {
            let initialFailure = Failure.explain(error)
            guard let snapshot = Book(input) else { throw Failure.unavailable }
            let repaired = folder.appendingPathComponent(attempt + "-repaired.epub")
            defer { try? FileManager.default.removeItem(at: repaired) }
            let changed: Bool
            do {
                changed = try await EPUBRepair.writeCopy(of: snapshot, to: repaired)
            } catch is CancellationError {
                throw CancellationError()
            } catch EPUBRepair.Problem.tooLarge {
                throw Failure.tooLarge
            } catch EPUBRepair.Problem.protectedResources {
                throw Failure.protectedResources
            } catch EPUBRepair.Problem.ambiguousPackage {
                throw Failure.ambiguousPackage
            } catch { throw initialFailure }
            guard changed else { throw initialFailure }
            if let retryError = try await run(converter, input: repaired, output: output) {
                throw Failure.explain(retryError)
            }
        }
        guard var book = Book(output), Self.isKF8(book) else {
            try? FileManager.default.removeItem(at: output)
            throw Failure.output
        }
        book.epubTitle = source.title
        return book
    }

    // Export works offline, without opening the HTTP listener. The selected
    // folder may be a removable volume, so publish the final name only after sync.
    func exportAZW3(_ source: Book, to directory: URL) async throws -> URL {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        guard ["azw3", "epub"].contains(source.format) else { throw Failure.unreadable }
        let book = source.format == "epub" ? try await convert(source) : source
        defer { if source.format == "epub" { try? FileManager.default.removeItem(at: book.url) } }
        return try await Self.writeExport(book, to: directory)
    }

    private nonisolated static func writeExport(_ book: Book, to directory: URL) async throws -> URL {
        let fm = FileManager.default
        let temporary = directory.appendingPathComponent(".KindleShelf-\(UUID().uuidString).part")
        defer { try? fm.removeItem(at: temporary) }
        do {
            try await stage(book, at: temporary, sync: true)
            let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
            var stem = book.title.components(separatedBy: forbidden).joined(separator: "_")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            while stem.utf8.count > 210 { stem.removeLast() }
            if stem.isEmpty { stem = "KindleShelf" }
            for index in 1...999 {
                try Task.checkCancellation()
                let suffix = index == 1 ? "" : " (\(index))"
                let destination = directory.appendingPathComponent(stem + suffix + ".azw3")
                do {
                    try fm.moveItem(at: temporary, to: destination)
                    return destination
                } catch CocoaError.fileWriteFileExists { continue }
            }
            throw Failure.export
        } catch is CancellationError {
            throw CancellationError()
        } catch Failure.unreadable {
            throw Failure.unreadable
        } catch { throw Failure.export }
    }

    // macOS can deny a child process reopening /dev/stdin for a document selected
    // from another app's container. Read the verified descriptor in the parent.
    private nonisolated static func stage(_ source: Book, at url: URL, sync: Bool = false) async throws {
        guard let input = source.openFile() else { throw Failure.unreadable }
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let output = try? FileHandle(forWritingTo: url) else { throw Failure.unavailable }
        defer { try? output.close() }
        var remaining = source.size
        while remaining > 0 {
            try Task.checkCancellation()
            guard let bytes = try? input.read(upToCount: min(Int(remaining), 1024 * 1024)),
                  !bytes.isEmpty else { throw Failure.unreadable }
            do { try output.write(contentsOf: bytes) } catch { throw Failure.unavailable }
            remaining -= Int64(bytes.count)
        }
        if sync { try output.synchronize() }
    }

    /// Capture diagnostics in the private session directory to avoid blocking on a full pipe.
    private func run(_ tool: URL, input: URL, output: URL) async throws -> String? {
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
        process.standardInput = FileHandle.nullDevice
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
        if process.terminationReason == .exit && process.terminationStatus == 0 { return nil }
        try log.seek(toOffset: 0)
        let diagnostic = String(decoding: try log.read(upToCount: 4096) ?? Data(), as: UTF8.self)
        // epub3-kindle 0.5.5 exits with 1 for completed conversions with warnings
        // (e.g. unsupported CSS selectors). convert() still checks the KF8 file.
        if process.terminationReason == .exit && process.terminationStatus == 1 &&
            diagnostic.hasPrefix("warning[") {
            return nil
        }
        try? FileManager.default.removeItem(at: output)
        return diagnostic
    }

    // Reject empty, truncated, or incorrectly labelled output before publishing it.
    static func isKF8(_ book: Book) -> Bool {
        guard let file = book.openFile() else { return false }
        defer { try? file.close() }
        do {
            guard let header = try file.read(upToCount: 78), header.count == 78,
                  header[60..<68] == Data("BOOKMOBI".utf8) else { return false }
            let count = Int(header[76]) * 256 + Int(header[77])
            guard count >= 3, let table = try file.read(upToCount: count * 8),
                  table.count == count * 8 else { return false }
            // The bundled converter writes a PalmDB record table and a final
            // four-byte EOF record. Check the body too, not just both markers.
            let offsets = stride(from: 0, to: table.count, by: 8).map { i in
                table[i..<(i + 4)].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            }
            guard offsets[0] >= 78 + table.count, offsets[0] + 40 <= offsets[1],
                  zip(offsets, offsets.dropFirst()).allSatisfy({ $0 < $1 }),
                  offsets[count - 1] == book.size - 4 else { return false }
            try file.seek(toOffset: offsets[0])
            guard let record = try file.read(upToCount: 40), record.count == 40,
                  record[16..<20] == Data("MOBI".utf8), record[36..<40] == Data([0, 0, 0, 8]) else { return false }
            let textRecords = Int(record[8]) * 256 + Int(record[9])
            guard textRecords > 0, textRecords <= count - 2,
                  record[4..<8].contains(where: { $0 != 0 }) else { return false }
            try file.seek(toOffset: offsets[count - 1])
            return try file.read(upToCount: 4) == Data([0xE9, 0x8E, 0x0D, 0x0A])
        } catch { return false }
    }
}
