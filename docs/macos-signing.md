# macOS 权限与发布签名

## 恢复已安装版本的权限

GitHub 发布页提供 Apple 芯片（`aarch64`）和 Intel（`x86_64`）的 DMG。没有配置 Developer ID 的版本使用临时签名。更换构建后，macOS 可能保留旧版的权限开关，新版仍需要重新授权。

1. 用 `⌘Q` 或菜单栏图标中的「退出」关闭邻屏，将「应用程序」里的旧 `NearPane.app` 移到废纸篓。保留邻屏的配置目录和 `~/NearPane Inbox`，设备记录、设置和收到的文件都可以继续使用。
2. 在「系统设置 → 隐私与安全性」分别打开「辅助功能」和「屏幕与系统音频录制」（部分 macOS 版本叫「屏幕录制」），选中旧邻屏条目，点击 `−` 移除。
3. 打开对应架构的 DMG，把 `NearPane.app` 拖到「应用程序」，然后从「应用程序」打开。如果 macOS 提示无法验证开发者，确认 DMG 来自项目的 GitHub 发布页后，可在「系统设置 → 隐私与安全性」对本次安装选择「仍要打开」。[Apple 的打开说明](https://support.apple.com/zh-cn/102445)
4. 按邻屏「本机」页提示，为新版打开「屏幕录制」和「辅助功能」。然后完全退出邻屏并重新打开，确认两项权限均显示「已就绪」，再测试远程画面和键鼠。

如果直接覆盖更新后出现「系统里已允许，邻屏仍提示缺少权限」，可以按此流程重装当前版本。

首次从临时签名版切换到 Developer ID 签名版时，macOS 可能要求进行一次相同的授权。以后使用同一 Apple 团队与应用标识签名时，macOS 能在常规更新中识别为同一个应用。系统升级或用户变更权限仍由 macOS 处理。见 [Apple 的代码签名身份说明](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)。

## 配置 Developer ID 签名

签名配置全部留空时，GitHub Actions 发布临时签名、未经 Apple 公证的 Mac 安装包。加入 Apple Developer Program 后，可为 GitHub 发布包配置 Developer ID 签名和公证。[Apple 的公证要求](https://developer.apple.com/documentation/security/resolving-common-notarization-issues)

在 [GitHub Actions 的 Secrets and variables](https://github.com/OscarVicWon/NearPane/settings/secrets/actions) 配置以下四项 Secrets。使用同一个 Apple Developer Program 团队创建 Developer ID Application 证书和公证凭据。

| Secret | 值 |
| --- | --- |
| `MACOS_P12_BASE64` | 从钥匙串导出的 Developer ID Application 证书及对应私钥，`.p12` 文件转成单行 Base64 |
| `MACOS_P12_PASSWORD` | 导出 `.p12` 时设置的密码 |
| `MACOS_CODESIGN_IDENTITY` | `security find-identity -v -p codesigning` 列出的 Developer ID Application 身份，使用完整名称或证书哈希 |
| `MACOS_NOTARIZE_JSON` | `rcodesign` 使用的 Apple 公证 API 凭据 JSON，转成单行 Base64 |

在同一页的 **Variables** 添加 `NEARPANE_MACOS_TEAM_ID`，填写该 Apple 团队的十位 Team ID。证书到期可在同一团队续签。发布流程会校验团队 ID、应用标识 `io.github.oscarvicwon.nearpane`、完整签名和 DMG 的公证票据。通过 Developer ID 签名与公证的发布会附带 `nearpane-macos-team-<Team ID>.txt`，以后发布前会与历史记录核对团队。Mac 客户端会检查是否有适合本机芯片的 DMG，并在浏览器打开下载。证书、密钥和密码都通过 GitHub Secrets 管理。

公证凭据 JSON 可用 `rcodesign encode-app-store-connect-api-key -o notary-key.json <Issuer-ID> <Key-ID> <AuthKey.p8>` 从 App Store Connect API 密钥离线生成。[Apple Developer ID](https://developer.apple.com/developer-id/) · [rcodesign 公证配置](https://gregoryszorc.com/docs/apple-codesign/stable/apple_codesign_getting_started.html#obtaining-an-app-store-connect-api-key)

首次正式签名发布前，在 Mac 上装入签名版并完成一次授权，再用同一团队签名的新构建覆盖「应用程序」里的应用。验收时确认两项权限继续显示就绪，并从另一台电脑测试画面和键鼠。
