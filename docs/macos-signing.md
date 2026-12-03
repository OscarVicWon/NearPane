# macOS 权限与发布签名

## 恢复已安装版本的权限

2.1.1 和 2.2.1 的公开包使用临时签名。macOS 可能在系统设置中保留旧构建的已授权条目，新构建仍要以当前应用的身份重新授权。

1. 用 `⌘Q` 或菜单栏图标中的「退出」关闭邻屏。从 DMG 把 `NearPane.app` 拖到「应用程序」，选择替换，再从「应用程序」打开一次。
2. 在「系统设置 → 隐私与安全性」打开「辅助功能」和「屏幕与系统音频录制」（部分 macOS 版本叫「屏幕录制」）。如果邻屏的开关已经开启，且应用仍提示缺少权限，用 `−` 移除这两页里的旧邻屏条目，再用 `+` 添加「应用程序」里的 `NearPane.app` 并打开开关。
3. 完全退出邻屏，再从「应用程序」打开。确认「本机」两项权限均显示「已就绪」，再测试画面和键鼠。

如果原地替换后仍然失效，可以先退出并从「应用程序」移走旧的 `NearPane.app`，移除两项隐私权限中的邻屏条目，再安装同一版本并重新授权。只需移走应用包，可保留应用的数据和配置目录。

首次从临时签名版切换到 Developer ID 签名版时，macOS 可能要求进行一次相同的授权。以后使用同一 Apple 团队与应用标识签名时，macOS 能在常规更新中识别为同一个应用。系统升级或用户变更权限仍由 macOS 处理。见 [Apple 的代码签名身份说明](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements)。

## 配置 Developer ID 签名

免费 Apple 开发者账号可以开发和测试。使用 Developer ID 签名并在 GitHub 公开分发需要 Apple Developer Program。签名配置全部留空时，正式发布仅包含 Windows 安装包和各平台中转服务器，Mac 客户端可继续使用已安装的版本。Mac 本地开发构建仍可使用临时签名。

在 [GitHub Actions 的 Secrets and variables](https://github.com/OscarVicWon/NearPane/settings/secrets/actions) 配置以下四项 Secrets。使用同一个 Apple Developer Program 团队创建 Developer ID Application 证书和公证凭据。

| Secret | 值 |
| --- | --- |
| `MACOS_P12_BASE64` | 从钥匙串导出的 Developer ID Application 证书及对应私钥，`.p12` 文件转成单行 Base64 |
| `MACOS_P12_PASSWORD` | 导出 `.p12` 时设置的密码 |
| `MACOS_CODESIGN_IDENTITY` | `security find-identity -v -p codesigning` 列出的 Developer ID Application 身份，使用完整名称或证书哈希 |
| `MACOS_NOTARIZE_JSON` | `rcodesign` 使用的 Apple 公证 API 凭据 JSON，转成单行 Base64 |

在同一页的 **Variables** 添加 `NEARPANE_MACOS_TEAM_ID`，填写该 Apple 团队的十位 Team ID。证书到期可在同一团队续签。发布流程会校验团队 ID、应用标识 `io.github.oscarvicwon.nearpane`、完整签名和 DMG 的公证票据。正式签名的发布会附带 `nearpane-macos-team-<Team ID>.txt`，以后发布前会与历史记录核对团队。新版客户端只提示具有这项记录并提供对应架构安装包的 Mac 更新。2.2.1 的更新检查仍可能显示其它平台的新版本信息，请以发布页的安装包为准。证书、密钥和密码都通过 GitHub Secrets 管理。

公证凭据 JSON 可用 `rcodesign encode-app-store-connect-api-key -o notary-key.json <Issuer-ID> <Key-ID> <AuthKey.p8>` 从 App Store Connect API 密钥离线生成。[Apple Developer ID](https://developer.apple.com/developer-id/) · [rcodesign 公证配置](https://gregoryszorc.com/docs/apple-codesign/stable/apple_codesign_getting_started.html#obtaining-an-app-store-connect-api-key)

首次正式签名发布前，在 Mac 上装入签名版并完成一次授权，再用同一团队签名的新构建覆盖「应用程序」里的应用。验收时确认两项权限继续显示就绪，并从另一台电脑测试画面和键鼠。
