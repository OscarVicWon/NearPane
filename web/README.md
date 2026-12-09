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
3. 在 Safari 手动输入地址，使用邻屏的访问用户名和密码。新浏览器会显示六位代码。在被控电脑核对同一个代码，再点「允许并加入白名单」。
4. 白名单按浏览器身份保存。每次连接仍要验证密码。不再使用的浏览器可以在「网页接入」撤销，正在用的网页会话也会断开。更换浏览器、清除网站数据或改变访问地址后，可能需要重新确认。

触控时，单指点按或拖动，双指滑动滚屏，双指轻点是右键。点「键盘」可从 iPad 输入文字或发送 Esc、Tab、方向键等按键。

Browser access defaults to off and requires HTTPS. The host validates a browser’s signed proof
against the current connection before checking the password and consulting its local allowlist.
The signing seed stays in browser storage. Browser sessions are classified by the server-side
transport and limited to remote desktop viewing and control.

The access password is used only for the current connection and is not written to browser storage.
The gateway also enforces Host and Origin validation, per-source rate and connection limits, bounded
WebSocket payloads, idle cleanup, and restrictive browser security headers.
