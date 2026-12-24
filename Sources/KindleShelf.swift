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

struct ShelfView: View {
    // Allow local launches with explicit file paths. Sharing still requires a click.
    @State private var books: [Book] = CommandLine.arguments.dropFirst()
        .filter { $0.hasPrefix("/") }.compactMap { Book(URL(fileURLWithPath: $0)) }
    @State private var addresses = localAddresses()
    @State private var address = ""
    @State private var server: BookServer?
    @State private var link = ""
    @State private var note = ""
    @State private var targeted = false

    private var sharing: Bool { server != nil }
    private let accent = Color(red: 0.08, green: 0.47, blue: 0.48)

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical.fill")
                    .font(.title).foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .background(accent.gradient, in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 4) {
                    Text("传书到 Kindle").font(.title2.bold())
                    Text(books.isEmpty ? "通过家庭 Wi-Fi 传送电子书" : "已选择 \(books.count) 本书")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(action: pick) {
                    Label("添加书籍", systemImage: "plus")
                }.controlSize(.large).disabled(sharing).keyboardShortcut("o")
            }
            Group {
                if books.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 38, weight: .light)).foregroundStyle(accent)
                        Text("拖入电子书").font(.headline)
                        Text("支持 AZW3 和 MOBI，可一次添加多本")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle()).onTapGesture(perform: pick)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(books) { book in
                                HStack(spacing: 12) {
                                    Text(book.format.uppercased())
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .frame(width: 54, height: 32)
                                        .foregroundStyle(accent)
                                        .background(accent.opacity(0.11), in: RoundedRectangle(cornerRadius: 7))
                                    Text(verbatim: book.title).font(.body.weight(.medium))
                                        .lineLimit(1).truncationMode(.middle).help(book.url.path)
                                    Spacer()
                                    Text(book.displaySize).foregroundStyle(.secondary)
                                    if !sharing {
                                        Button {
                                            books.removeAll { $0.id == book.id }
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
                guard !sharing else { return false }
                add(urls)
                return true
            } isTargeted: { targeted = $0 && !sharing }
            if !note.isEmpty {
                Text(verbatim: note).font(.callout).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            controls
        }
        .padding(24).padding(.top, 10)
        .onDisappear { stop() }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if sharing {
                    Circle().fill(link.isEmpty ? Color.orange : accent).frame(width: 9, height: 9)
                    Text(verbatim: link.isEmpty ? "正在启动共享…" : link)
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
                Button(sharing ? "停止共享" : "开始共享") {
                    if sharing { stop() } else { start() }
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .tint(sharing ? .red : accent).disabled(books.isEmpty)
            }
            Text(sharing ? "在 Kindle 浏览器打开上方地址，点击下载。传完后请停止共享。"
                         : "请让 Kindle 和 Mac 连接同一 Wi-Fi。共享期间，同一网络内的其他人也能下载所选书籍。")
                .foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["azw3", "mobi"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "选择 AZW3 或 MOBI 电子书"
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
        note = skipped == 0 ? "" : "已跳过 \(skipped) 个文件。请添加非空、可读取的 AZW3 或 MOBI 文件。"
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
        active.start(address: address, books: books) { [weak active] event in
            DispatchQueue.main.async {
                guard let active, server === active else { return }
                switch event {
                case .ready(let url): link = url
                case .sent(let title): note = "已发送《\(title)》，请在 Kindle 书库确认。"
                case .failed(let message):
                    stop()
                    note = "共享启动失败，请检查网络和 6789 端口。\(message)"
                }
            }
        }
    }

    private func stop() {
        server?.stop()
        server = nil
        link = ""
        note = ""
    }
}
