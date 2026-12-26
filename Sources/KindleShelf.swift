import SwiftUI
import UniformTypeIdentifiers

@main
struct KindleShelf: App {
    var body: some Scene {
        Window("传书到 Kindle", id: "main") {
            ShelfView()
                .frame(minWidth: 550, minHeight: 460)
        }
        .defaultSize(width: 620, height: 510)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
    }
}

// The macOS 27 command line SDK declares a State macro without shipping
// its plugin. Select the SwiftUI property wrapper explicitly.
private typealias ShelfState<Value> = SwiftUI.State<Value>

struct ShelfView: View {
    // Allow local launches with explicit file paths. Sharing still requires a click.
    @ShelfState private var books: [Book] = CommandLine.arguments.dropFirst()
        .filter { $0.hasPrefix("/") }.compactMap { Book(URL(fileURLWithPath: $0)) }
    @ShelfState private var addresses = localAddresses()
    @ShelfState private var address = ""
    @ShelfState private var server: BookServer?
    @ShelfState private var session: EPUBSession?
    @ShelfState private var preparation: Task<Void, Never>?
    @ShelfState private var failures: [UUID: String] = [:]
    @ShelfState private var transfers: [TransferProgress] = []
    @ShelfState private var link = ""
    @ShelfState private var note = ""
    @ShelfState private var targeted = false

    private var sharing: Bool { server != nil }
    private var exporting: Bool { !sharing && preparation != nil }
    private var exportable: [Book] { books.filter { $0.format == "epub" || $0.format == "azw3" } }
    private let accent = Color(red: 0.08, green: 0.47, blue: 0.48)

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 56, height: 56)
                    .padding(-5) // The macOS icon includes transparent margins.
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("传书到 Kindle").font(.title2.bold())
                    Text(books.isEmpty ? "通过家庭 Wi-Fi 传送电子书" : "已选择 \(books.count) 本书")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !exportable.isEmpty && !sharing {
                    Button(action: chooseExportFolder) {
                        Label("导出 AZW3", systemImage: "square.and.arrow.up")
                    }.controlSize(.large).disabled(exporting)
                }
                Button(action: pick) {
                    Label("添加书籍", systemImage: "plus")
                }.controlSize(.large).disabled(sharing || exporting).keyboardShortcut("o")
            }
            Group {
                if books.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 38, weight: .light)).foregroundStyle(accent)
                        Text("拖入电子书").font(.headline)
                        Text("AZW3、MOBI 直接传输，EPUB 自动转为 AZW3")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle()).onTapGesture(perform: pick)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(books) { book in
                                HStack(spacing: 12) {
                                    Text(book.format == "epub" ? "EPUB → AZW3" : book.format.uppercased())
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .frame(width: book.format == "epub" ? 96 : 54, height: 32)
                                        .foregroundStyle(accent)
                                        .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 7))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(verbatim: book.title).font(.body.weight(.medium))
                                            .lineLimit(1).truncationMode(.middle).help(book.url.path)
                                        if let message = failures[book.id] {
                                            Text(message).font(.caption).foregroundStyle(.red)
                                        }
                                    }
                                    Spacer()
                                    Text(book.displaySize).foregroundStyle(.secondary)
                                    if !sharing && !exporting {
                                        Button {
                                            books.removeAll { $0.id == book.id }
                                            failures[book.id] = nil
                                            note = ""
                                        } label: { Image(systemName: "xmark.circle.fill") }
                                        .buttonStyle(.plain).foregroundStyle(.secondary)
                                        .help("从列表移除，保留原文件")
                                    }
                                }.padding(.vertical, 12)
                                if book.id != books.last?.id { Divider() }
                            }
                        }.padding(.horizontal, 16)
                    }
                }
            }
            .background(targeted ? accent.opacity(0.1) : Color(nsColor: .textBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(targeted ? accent : Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: 1, dash: books.isEmpty ? [6, 4] : [])))
            .dropDestination(for: URL.self) { urls, _ in
                guard !sharing && !exporting else { return false }
                add(urls)
                return true
            } isTargeted: { targeted = $0 && !sharing }
            if !transfers.isEmpty {
                transferPanel
            }
            if !note.isEmpty {
                Text(verbatim: note).font(.callout).lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            controls
        }
        .padding(24).padding(.top, 10)
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in stop() }
    }

    // Keep active transfers visible even when the book is offscreen in a long list.
    private var transferPanel: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(transfers) { transfer in
                    VStack(spacing: 5) {
                        HStack {
                            Text("正在发送").foregroundStyle(accent).fixedSize()
                            Text(verbatim: transfer.book.title).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(verbatim: transfer.sizes).foregroundStyle(.secondary).fixedSize()
                            Text("\(transfer.percent)%").bold().foregroundStyle(accent)
                                .frame(width: 42, alignment: .trailing)
                        }
                        .font(.callout).monospacedDigit()
                        ProgressView(value: transfer.fraction).tint(accent)
                            .accessibilityLabel("发送《\(transfer.book.title)》")
                    }.frame(height: 36)
                }
            }
        }
        .frame(height: transfers.count == 1 ? 36 : 80)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if exporting {
                    Label("正在导出 AZW3…", systemImage: "externaldrive").font(.headline)
                } else if sharing {
                    Circle().fill(link.isEmpty ? Color.orange : accent).frame(width: 9, height: 9)
                    Text(verbatim: preparation != nil ? "正在转换 EPUB…" : (link.isEmpty ? "正在启动共享…" : link))
                        .font(.system(size: 19, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                } else if addresses.count > 1 {
                    Picker("本机地址", selection: $address) {
                        ForEach(addresses, id: \.self) { ip in Text(verbatim: ip).tag(ip) }
                    }.frame(width: 245).onAppear { address = addresses.first ?? "" }
                } else {
                    Label("局域网共享", systemImage: "wifi").font(.headline)
                }
                Spacer()
                Button(exporting ? "取消导出" : (preparation != nil ? "取消转换" : (sharing ? "停止共享" : "开始共享"))) {
                    if sharing || exporting { stop() } else { start() }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .tint(sharing || exporting ? .red : accent).disabled(books.isEmpty)
            }
            Text(exporting ? "导出完成前请保持设备连接。已有文件不会被覆盖。"
                         : preparation != nil ? "在本机转换，保留 EPUB 原文件。停止共享后会清理临时副本。"
                         : sharing ? "在 Kindle 浏览器打开上方地址。KPW3 请点「KPW3 下载 AZW3」。若浏览器拒绝，请停止共享后用 USB 导出。"
                         : "请让 Kindle 和 Mac 连接同一 Wi-Fi。共享期间，同一网络内的其他人也能下载所选书籍。")
                .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func chooseExportFolder() {
        guard !sharing && !exporting, let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "导出 AZW3"
        panel.message = "导出 \(exportable.count) 本 AZW3 或 EPUB。可选择 Kindle 的 documents 文件夹，重名文件会自动编号。"
        let documents = URL(fileURLWithPath: "/Volumes/Kindle/documents", isDirectory: true)
        if FileManager.default.fileExists(atPath: documents.path) { panel.directoryURL = documents }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let folder = panel.url, !sharing && !exporting else { return }
            export(to: folder)
        }
    }

    private func export(to folder: URL) {
        let selected = exportable
        let work = EPUBSession()
        session = work
        failures.removeAll()
        preparation = Task { @MainActor in
            defer { work.close() }
            var saved = 0
            for (index, book) in selected.enumerated() {
                guard !Task.isCancelled else { return }
                note = "正在导出 \(index + 1)/\(selected.count) · \(book.title)"
                do {
                    _ = try await work.exportAZW3(book, to: folder)
                    saved += 1
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    failures[book.id] = (error as? EPUBSession.Failure ?? .export).rawValue
                }
            }
            guard !Task.isCancelled else { return }
            session = nil
            preparation = nil
            note = "已导出 \(saved)/\(selected.count) 本 AZW3 至 \(folder.lastPathComponent)。"
                + (failures.isEmpty ? "断开 USB 前请先推出设备。" : "请查看上方错误提示。")
        }
    }

    private func pick() {
        guard !sharing && !exporting else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Book.formats.compactMap { UTType(filenameExtension: $0) }
        panel.message = "选择 AZW3、MOBI 或 EPUB 电子书"
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        panel.beginSheetModal(for: window) { response in
            if response == .OK && !sharing { add(panel.urls) }
        }
    }

    private func add(_ urls: [URL]) {
        var skipped = 0
        for url in urls {
            guard let book = Book(url) else { skipped += 1; continue }
            if !books.contains(where: { $0.url == book.url }) { books.append(book) }
        }
        note = skipped == 0 ? "" : "已跳过 \(skipped) 个文件。请添加非空、可读取的 AZW3、MOBI 或 EPUB 文件。"
    }

    private func start() {
        addresses = localAddresses()
        guard let first = addresses.first else {
            note = "找不到家庭网络地址。请连接 Wi-Fi 后重试。"
            return
        }
        if !addresses.contains(address) { address = first }
        let active = BookServer()
        server = active
        note = ""
        failures.removeAll()
        let count = books.filter { $0.format == "epub" }.count
        guard count > 0 else { return listen(active, books: books) }
        let work = EPUBSession()
        session = work
        preparation = Task { @MainActor in
            var ready: [Book] = []
            var index = 0
            for book in books {
                guard book.format == "epub" else { ready.append(book); continue }
                index += 1
                note = "正在转换 \(index)/\(count) · \(book.title)"
                do {
                    ready.append(try await work.convert(book))
                } catch is CancellationError {
                    return
                } catch {
                    guard server === active else { return }
                    failures[book.id] = (error as? EPUBSession.Failure ?? .invalid).rawValue
                }
            }
            guard server === active, !Task.isCancelled else { return }
            preparation = nil
            guard !ready.isEmpty else {
                stop()
                note = "没有可共享的文件，请检查上方提示。"
                return
            }
            note = failures.isEmpty ? "已将 \(count) 本 EPUB 转为 AZW3。"
                                    : "已跳过 \(failures.count) 本转换失败的 EPUB，其余 \(ready.count) 本可下载。"
            listen(active, books: ready)
        }
    }

    private func listen(_ active: BookServer, books: [Book]) {
        active.start(address: address, books: books) { [weak active] event in
            DispatchQueue.main.async {
                guard let active, server === active else { return }
                switch event {
                case .ready(let url): link = url
                case .transfer(let update):
                    if update.finished {
                        transfers.removeAll { $0.id == update.id }
                        note = update.result
                    } else if let index = transfers.firstIndex(where: { $0.id == update.id }) {
                        transfers[index] = update
                    } else {
                        transfers.append(update)
                        note = ""
                    }
                case .failed(let message):
                    stop()
                    note = "共享启动失败，请检查网络和 6789 端口。\(message)"
                }
            }
        }
    }

    private func stop() {
        preparation?.cancel()
        preparation = nil
        server?.stop()
        server = nil
        transfers.removeAll()
        session?.close()
        session = nil
        link = ""
        note = ""
    }
}
