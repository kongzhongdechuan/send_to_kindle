# KindleShelf · 无线传书到 Kindle

**[下载 KindleShelf v1.4.1（Apple 芯片版，含使用说明，1.23 MB）](https://github.com/kongzhongdechuan/send_to_kindle/releases/download/v1.4.1/KindleShelf-1.4.1-AppleSilicon-Guide.zip)**

[旧版 v1.3（仅支持 AZW3 和 MOBI）](https://github.com/kongzhongdechuan/send_to_kindle/releases/download/v1.3/KindleShelf-1.3-AppleSilicon-Guide.zip) · [历史版本](https://github.com/kongzhongdechuan/send_to_kindle/releases)

v1.4.1 适用于 Apple 芯片 Mac 和 macOS 14 及以上版本。下载 ZIP 后解压，将 `KindleShelf.app` 拖进「应用程序」并双击打开。无需安装开发工具。

应用仅在本地签名，未经 Apple 公证。如果首次打开时 macOS 提示无法验证开发者，请在确认来源可信后参考 [Apple 的打开说明](https://support.apple.com/zh-cn/102445)。

## 使用方法

每本书只有一个下载链接。AZW3、MOBI 直接传输原文件。对于无 DRM 的 EPUB，点击「开始共享」后应用会在 Mac 本地逐本转换，Kindle 下载的是 AZW3。原始 EPUB 不会被修改或上传，停止共享或关闭窗口后会清理临时 AZW3。

转换器已包含在应用内，使用时无需安装其他软件或访问互联网。复杂排版、字体和图片的呈现可能会有差异。

1. 让 Mac 和 Kindle 连接同一个可信的 Wi-Fi。
2. 将电子书拖进窗口或按 ⌘O 选择，点击「开始共享」。如有提示，允许本地网络访问和传入连接。
3. 在 Kindle 浏览器输入窗口显示的完整地址，包括 `http://` 和 `:6789`。如果已打开过书单，请刷新页面，点击对应书籍的下载按钮。
4. 传输时保持 Mac 唤醒，保留原文件。完成后点击「停止共享」或关闭窗口。

共享期间，能访问该地址的人都可以通过未加密的 HTTP 下载所选书籍。请避免在公共网络使用。

## 排查

- 遇到目录直接指向图片或样式表含空地址 url() 导致的转换错误，应用会在临时副本上自动重试。指向图片的链接会保留文字并取消跳转，原始 EPUB 不变。
- EPUB 转换失败时，书名下会显示原因，其余可用书籍仍可下载。请确认 EPUB 已下载到本机、完整且无 DRM。

- 页面打不开时，检查本地网络权限、防火墙和 Wi-Fi 访客隔离设置。若有多个本机地址，选择与 Kindle 在同一网段的地址。切换网络后需重新开始共享。
- 应用使用 Wi-Fi 或以太网的私有 IPv4 地址和端口 6789。若端口被占用，请关闭占用端口的程序。
- 「已发送」表示 Mac 已发出文件。能否打开取决于原书和 Kindle 设备的支持情况。

## 从源码构建

在 Apple 芯片 Mac 上运行 `./build.sh`，使用 Swift 6 命令行工具编译并本地签名。应用支持 macOS 14 或更高版本，可单独移到「应用程序」文件夹。

首次构建或测试时，`prepare-converter.sh` 从 [Epub3-Kindle v0.5.5](https://github.com/cbz-tools/Epub3-Kindle/releases/tag/v0.5.5) 下载 Apple 芯片版，验证固定的 SHA-256 校验值并在 `.build` 内缓存。应用包的 `Contents/Resources/Epub3-Kindle` 包含 MIT 许可证和第三方声明。

运行 `./build.sh test` 会用自制的中文 EPUB 验证 KF8 输出、错误处理和临时文件清理，再通过 127.0.0.1 核对下载内容和响应头。
