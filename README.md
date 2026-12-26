# KindleShelf · 无线传书到 Kindle

## Mac 版

**[下载 KindleShelf v1.5.7 · 新图标与 KPW3 大字书单（Apple 芯片版，含使用说明，2.99 MB）](https://github.com/kongzhongdechuan/send_to_kindle/releases/download/v1.5.7/KindleShelf-1.5.7-AppleSilicon-Guide.zip)**

[旧版 v1.3（仅支持 AZW3 和 MOBI）](https://github.com/kongzhongdechuan/send_to_kindle/releases/download/v1.3/KindleShelf-1.3-AppleSilicon-Guide.zip) · [历史版本](https://github.com/kongzhongdechuan/send_to_kindle/releases)

v1.5.7 启用纸飞机和书本图标，针对 Kindle Paperwhite 3 的浏览器放大局域网书单文字，将下载按钮分行显示。升级后请退出旧版，打开新应用并重新共享，在 Kindle 上刷新书单。

Mac 版适用于 Apple 芯片 Mac 和 macOS 14 及以上版本。下载 ZIP 后解压，将 `KindleShelf.app` 拖进「应用程序」并双击打开。无需安装开发工具。

应用仅在本地签名，未经 Apple 公证。如果首次打开时 macOS 提示无法验证开发者，请在确认来源可信后参考 [Apple 的打开说明](https://support.apple.com/zh-cn/102445)。

## 使用方法

AZW3、MOBI 直接传输原文件。对于无 DRM 的 EPUB，点击「开始共享」后应用会在 Mac 本地逐本转换，Kindle 下载的是 AZW3。原始 EPUB 不会被修改或上传，停止共享或关闭窗口后会清理临时书籍。

转换器已包含在应用内，使用时无需安装其他软件或访问互联网。复杂排版、字体和图片的呈现可能会有差异。

1. 让 Mac 和 Kindle 连接同一个可信的 Wi-Fi。
2. 将电子书拖进窗口或按 ⌘O 选择，点击「开始共享」。如有提示，允许本地网络访问和传入连接。
3. 在 Kindle 浏览器输入窗口显示的完整地址，包括 `http://` 和 `:6789`。如果已打开过书单，请刷新页面。Kindle 2022 青春版继续点「下载 AZW3」。使用 Kindle Paperwhite 3 时，请点「KPW3 下载 AZW3」。每本书只需选一个按钮。MOBI 原书直接点「下载 MOBI」。
4. 传输时保持 Mac 唤醒，保留原文件。在窗口底部可查看发送进度、百分比和已发送大小。按下载版本的实际大小计算。若传输中断，请在 Kindle 上重新点击下载。
5. Mac 显示 100% 后，Kindle 可能仍在保存文件。确认 Kindle 下载完成后再点击「停止共享」或关闭窗口。

共享期间，能访问该地址的人都可以通过未加密的 HTTP 下载所选书籍。请避免在公共网络使用。

## KPW3 通过 USB 传书

添加 EPUB 或 AZW3 后，若正在共享，先点击「停止共享」。用数据线连接 Kindle，点击「导出 AZW3」，选择 Kindle 的 `documents` 文件夹。等导出完成后，在访达中推出 Kindle 再拔线。也可先导出到 Mac。重名文件会自动编号，已下载的旧文件不会自动替换。

## 排查

- 普通下载和「KPW3 下载 AZW3」均提供同一份 `.azw3`，后者使用旧版 Kindle 的 KF8 类型标识。应用不会将 EPUB 或 AZW3 转成 MOBI。若浏览器仍提示「文件类型无效」或下载后无法打开，请通过 USB 导出 AZW3。
- v1.5.5 在 EPUB 首次转换失败后检查临时副本，有可修复的问题才重试一次。可修复缺失或错误的格式标识，缺少 `META-INF/container.xml` 且只有一份 OPF 书目时会重建入口。
- 仅当加密清单的全部资源引用都指向包内已不存在的本地 CSS 时，v1.5.5 才会在临时副本中忽略清单。存在加密资源或无法核实引用时会提示使用无 DRM 版本。不会解密文件。
- 遇到目录直接指向图片、样式地址为空或字体路径超出 EPUB 目录等问题时，应用会修复临时副本并重试。图片链接会保留文字并取消跳转，缺失的字体可能由其他字体替代。
- 转换器只报告排版警告时，应用会检查生成的 AZW3。通过检查的文件仍可下载。
- EPUB 转换失败时，书名下会显示原因，其余可用书籍仍可下载。请确认 EPUB 已下载到本机、完整且无 DRM。

- 页面打不开时，检查本地网络权限、防火墙和 Wi-Fi 访客隔离设置。若有多个本机地址，选择与 Kindle 在同一网段的地址。切换网络后需重新开始共享。
- 应用使用 Wi-Fi 或以太网的私有 IPv4 地址和端口 6789。若端口被占用，请关闭占用端口的程序。
- 「已发送」表示 Mac 已发出文件。能否打开取决于原书和 Kindle 设备的支持情况。

## 一次性网页分享（跨网络）

在 Mac 上[下载并解压项目源码](https://github.com/kongzhongdechuan/send_to_kindle/archive/refs/tags/v1.5.7.zip)，双击 [网页版传书.command](网页版传书.command)，在自动打开的本机网页中添加 MOBI 或 AZW3，点「生成公网链接」，将生成的 HTTPS 地址发给收件人。请勿转发以 `127.0.0.1` 开头的管理地址。下载到 iPhone 的文件不会自动进入 Kindle，想直接传到 Kindle 请用设备自带浏览器打开公网地址。

网页分享为 AZW3 提供同样的两种下载入口。

分享期间请保持 Mac 联网、不合盖，保留终端窗口。书籍临时副本只保存在本机，下载流量经 [localhost.run 免费隧道](https://localhost.run/docs/free-tier) 中转，持链接者都能下载。免费服务可能限速或更换域名，如网页提示地址变化，请重新复制链接。旧款 Kindle 可能无法访问 HTTPS 站点。

对方开始下载后，本机管理页会在书名下显示发送进度，每秒刷新一次。这里统计 Mac 发往中转服务的数据量，中转服务和接收设备可能仍在传输。请等对方确认收到后再结束分享。

点「停止分享并删除临时副本」或在终端按 Control + C 结束，最长分享 1 小时。关闭网页标签本身不会停止分享。此工具使用本机 Python 3.9+ 和系统 SSH，不依赖 Xcode 的 iOS SDK。运行 `/usr/bin/python3 -B Tests/Web.py` 可在本机测试，无需公网连接。

## 从源码构建

在 Apple 芯片 Mac 上运行 `./build.sh`，使用 Swift 6 命令行工具编译并本地签名。应用支持 macOS 14 或更高版本，可单独移到「应用程序」文件夹。

首次构建或测试时，`prepare-converter.sh` 从 [Epub3-Kindle v0.5.5](https://github.com/cbz-tools/Epub3-Kindle/releases/tag/v0.5.5) 下载 Apple 芯片版，验证固定的 SHA-256 校验值并在 `.build` 内缓存。应用包的 `Contents/Resources/Epub3-Kindle` 包含 MIT 许可证和第三方声明。

运行 `./build.sh test` 会用自制的中文 EPUB 验证失效清单与现存资源的区分、入口修复、缺失章节、KF8 记录表、AZW3 离线导出、同名文件保护、错误处理和临时文件清理，再通过 127.0.0.1 核对下载内容、响应头、传输进度、中断和重试。
