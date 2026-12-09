# 邻屏 · NearPane

Windows 和 macOS 的局域网远程桌面。两端运行同一个应用，可以发起连接或接受控制。通过「附近设备」找到同一局域网的电脑，桌面画面和操作在设备之间加密直传。

**Codex & Oscar.W**

## 下载与连接

在 [GitHub Releases](https://github.com/OscarVicWon/NearPane/releases/latest) 选择平台。Windows 提供 MSI 和便携包，macOS 提供 Apple 芯片及 Intel 的 DMG。

1. 两台电脑打开邻屏。被控端在「本机」设置访问密码，在首页开启「远程访问」和「可被发现」。作为被控端的 Mac 需要允许屏幕录制和辅助功能。
2. 在控制端的「附近设备」选择被控电脑。首次连接时核对设备指纹，输入被控端的访问凭据。
3. 连接后在浮动工具栏调画质、分辨率和帧率；也可以在「设置 → 连接偏好」设置默认画质。

在被控电脑的「本机 → 网页接入」开启网页控制，从 iPad Safari 或其他支持 WebCodecs 的浏览器手动输入面板中的 HTTPS 地址。正确输入邻屏账号和密码后，首次连接需要在被控端核对六位码并批准。白名单可以在同一面板撤销。[网页连接与证书说明](web/README.md)

Windows 和 macOS 可以在「设置 → 外观与交互 → 应用启动」打开或关闭「登录时自动启动」。默认关闭。打开后，邻屏会在登录电脑时进入后台，也可以从托盘或菜单栏切换。

给 Mac 传文件时，远程文件默认打开 `~/NearPane Inbox`。Mac 上可在访达按 `⌘⇧G` 输入这个路径查看收到的文件。手动切换到桌面、文稿等受保护的目录时，macOS 仍可能要求授权。

两端都支持快传时，可将普通文件拖到首页或设备列表里的电脑上，邻屏会通过原有文件会话发到对方的 `NearPane Inbox`。进度、覆盖确认和失败状态都显示在传输队列。Windows 还可以从设备的更多菜单选择「快传文件…」。

连接遇到问题时，点主窗口右上角的「连接自检」，或者在设备的更多菜单里检测该设备的已知地址。自检显示本机接入和权限、中转与 USB 的状态。远端端口有回应时，连接仍须通过身份验证。

## 高级功能

- [内网穿透 · 实验](docs/relay.md) 使用自己部署的中转服务器。被控设备在双重 NAT 或没有公网 IP 时，两端可以分别向服务器发起连接。
- [USB over IP](docs/usb-over-ip.md) 使用官方 VirtualHere 程序和驱动，在可信局域网或 OpenVPN 内共享及挂载 USB。

## 更新

「设置 → 关于」显示当前版本、开源致谢和更新入口。启动时默认检查 [本项目的公开 GitHub Releases](https://github.com/OscarVicWon/NearPane/releases)，也能手动检查。发现新版本时显示发布说明，并可在浏览器下载对应平台或便携包。退出托盘后再更新便携版，保留其 `userdata` 目录。

Mac 更新时，请先退出邻屏，将旧的 `NearPane.app` 从「应用程序」移到废纸篓，再安装新版本。临时签名的版本可能需要重新授予屏幕录制和辅助功能权限。操作时可保留设置和收件箱。[macOS 安装与权限恢复步骤](docs/macos-signing.md#恢复已安装版本的权限)

已有 SubnetDesk 安装的设备，首次使用邻屏需要安装本项目的发布包。邻屏使用独立的应用身份和配置目录。更新检查与远程会话分开，GitHub 不可达时仍可使用局域网控制。

## 开发与发布

```bash
git clone --recurse-submodules https://github.com/OscarVicWon/NearPane.git
cd NearPane
```

桌面构建使用 Rust、Flutter、vcpkg 及 Windows／macOS 原生工具链。锁定版本和本机构建命令可查看 [桌面构建流程](.github/workflows/flutter-build.yml)。

发布示例：

```bash
python scripts/nearpane_release.py prepare v2.1.2
# 编写 docs/releases/v2.1.2.md，内容会显示给检查更新的用户
python scripts/nearpane_release.py check v2.1.2
git add Cargo.toml Cargo.lock flutter/pubspec.yaml docs/releases/v2.1.2.md
git commit -m "Release v2.1.2"
git tag -a v2.1.2 -m "NearPane 2.1.2"
git push origin main refs/tags/v2.1.2
```

发布工作流校验版本后，将 Windows 安装包、两种 Mac 架构的 DMG 和中转服务器一起发布到 GitHub。缺省使用临时签名打包 Mac 客户端，也可为后续版本配置 Developer ID 签名与公证。[发布工作流](.github/workflows/flutter-tag.yml) · [macOS 发布签名](docs/macos-signing.md)

## 开源致谢

感谢 [SubnetDesk](https://github.com/zibo-chen/SubnetDesk/tree/v2.0.0) 与 [RustDesk](https://github.com/rustdesk/rustdesk) 的维护者。邻屏的初始源码来自 [SubnetDesk 2.0.0 的 b4dfa87](https://github.com/zibo-chen/SubnetDesk/commit/b4dfa874ecb7ac26b9b93fc17faffa3480327604)，沿用其局域网发现、远程控制、屏幕捕获和输入实现。也感谢 [Flutter](https://flutter.dev/)、[libsodium](https://libsodium.org/)、[FFmpeg](https://ffmpeg.org/) 和 [libvpx](https://github.com/webmproject/libvpx) 等依赖项目。

邻屏以 [GNU AGPL v3](LICENCE) 发布，保留对应的上游许可及署名。
