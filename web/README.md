# NearPane Web Remote

This browser client speaks the same LAN-only protocol as the native client through the embedded
HTTPS/WebSocket gateway. It does not use the public RustDesk ID, rendezvous, or relay services.

The generated bundle is embedded into the desktop binary by `src/web_gateway.rs`. Rebuild it after
changing the TypeScript source or `libs/base/protos/message.proto`:

```sh
bun install --frozen-lockfile
bun run generate:proto
bun test --coverage
bun run typecheck
bun run build
```

Remote video uses WebCodecs and negotiates VP9, H.264, or AV1 according to the browser's real decoder
support. The decoder normally runs in a worker with queue backpressure and falls back to the main
thread when worker rendering is unavailable. A current WebCodecs-capable browser is required.

## 网页端连接

1. 在 Windows 或 Mac 的邻屏打开「本机 → 网页接入」，启用「允许局域网网页控制」。复制面板显示的 HTTPS 地址，例如 `https://192.168.1.20:18123`。
2. 如果 iPad 首次访问时不信任本机证书，从同一面板导出公开证书，隔空投送到 iPad，再按 [Apple 的说明](https://support.apple.com/zh-cn/102390) 安装并信任它。可配置已有受信任的证书，证书须对应实际访问的 IP 或主机名。
3. 在 Safari 手动输入地址，使用邻屏的访问用户名和密码。新浏览器会显示六位代码。在被控电脑核对同一个代码，选择「仅允许本次」或「允许并加入白名单」。
4. 白名单按浏览器身份保存。每次新会话仍要验证密码。被控电脑的「网页接入」可以查看最近 30 条接入记录并撤销白名单，撤销后该浏览器正在使用的会话也会断开。更换浏览器、清除网站数据或改变访问地址后，可能需要重新确认。

看双屏 Mac 的小字时，可以选中一台显示器，点击「原像素」，用双指拖动画面。再次点击「原像素」回到适应窗口。网页切屏和缩放使用被控电脑当前的分辨率。

网页短时断线后，会尝试在 30 秒内恢复。恢复权限只保留在当前页面并绑定浏览器身份。主动断开、关闭或刷新页面后，需要重新登录。临时批准只适用于这一次会话及其短时恢复。

在 iPad 上点「触控板」可以相对移动指针，轻点单击，连点后按住拖动。双指轻点相当于右键。在适应窗口时双指滑动滚动远端页面，在「原像素」模式则拖动本地画面。

浏览器会在同一个 HTTPS 地址下按电脑身份保存上次选中的显示器、画质和「原像素」模式。键盘栏的「编辑组合键」可选择常用按钮，选项同样保存在此浏览器。点击工具栏的帧率可展开往返延迟、视频接收码率、目标码率和解码丢帧。

触控时，单指点按或拖动，双指滑动滚屏，双指轻点是右键。点「键盘」可从 iPad 输入文字或发送 Esc、Tab、方向键等按键。

Browser access defaults to off and requires HTTPS. The host validates a browser’s signed proof
against the current connection before checking the password and consulting its local allowlist.
The signing seed stays in browser storage. Browser sessions are classified by the server-side
transport and limited to remote desktop viewing and control.

The access password is used only for the current connection and is not written to browser storage.
The gateway also enforces Host and Origin validation, per-source rate and connection limits, bounded
WebSocket payloads, idle cleanup, and restrictive browser security headers.
