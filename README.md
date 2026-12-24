# KindleShelf · 无线传书到 Kindle

[下载 v1.3 应用及中文使用说明](https://github.com/kongzhongdechuan/send_to_kindle/releases/download/v1.3/KindleShelf-1.3-AppleSilicon-Guide.zip) · [历史版本](https://github.com/kongzhongdechuan/send_to_kindle/releases)

适用于 Apple 芯片 Mac 和 macOS 14 及以上版本。下载 ZIP 后解压，将 `KindleShelf.app` 拖进「应用程序」并双击打开。无需安装开发工具。

应用仅在本地签名，未经 Apple 公证。如果首次打开时 macOS 提示无法验证开发者，请在确认来源可信后参考 [Apple 的打开说明](https://support.apple.com/zh-cn/102445)。

## 使用方法

应用通过局域网直接传输 AZW3 和 MOBI 原文件，每本书只有一个下载链接。下载时使用简短的英文文件名，文件内容和格式保持不变。

1. 让 Mac 和 Kindle 连接同一个可信的 Wi-Fi。
2. 将电子书拖进窗口或按 ⌘O 选择，点击「开始共享」。如有提示，允许本地网络访问和传入连接。
3. 在 Kindle 浏览器输入窗口显示的完整地址，包括 `http://` 和 `:6789`。如果已打开过书单，请刷新页面，选择要下载的原书。
4. 传输时保持 Mac 唤醒，保留原文件。完成后点击「停止共享」或关闭窗口。

共享期间，能访问该地址的人都可以通过未加密的 HTTP 下载所选书籍。请避免在公共网络使用。

## 排查

- 页面打不开时，检查本地网络权限、防火墙和 Wi-Fi 访客隔离设置。若有多个本机地址，选择与 Kindle 在同一网段的地址。切换网络后需重新开始共享。
- 应用使用 Wi-Fi 或以太网的私有 IPv4 地址和端口 6789。若端口被占用，请关闭占用端口的程序。
- 「已发送」表示 Mac 已发出文件。能否打开取决于原书和 Kindle 设备的支持情况。

## 从源码构建

在项目目录运行 `./build.sh`，使用 Swift 6 命令行工具按本机架构编译并本地签名。应用支持 macOS 14 或更高版本，可单独移到「应用程序」文件夹。

运行 `./build.sh test` 可在 127.0.0.1 上用临时测试文件验证下载链接、响应头、文件内容和停止共享行为。
