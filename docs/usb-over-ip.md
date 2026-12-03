# 邻屏高级 USB

「高级 USB」调用 VirtualHere 的客户端和共享端来提供系统级 USB 接入。「挂载远程 USB」页提供客户端的官方下载，「共享本机 USB」页提供共享端下载。

在用远程 USB 的 Mac 上，下载 [VirtualHereUniversal.dmg](https://www.virtualhere.com/sites/default/files/usbclient/VirtualHereUniversal.dmg)，把 `VirtualHereUniversal.app` 拖入「应用程序」，首次打开并处理 VirtualHere 的系统提示。客户端的窗口有「USB Hubs」设备列表。新版邻屏会识别位于「应用程序」的常见安装，其他位置可以用「选择客户端」直接选中整个 `.app`。

在插着 USB 的 Mac 上，使用 `VirtualHereServerUniversal.app`。该窗口用于启动和停止 USB 共享服务。

1. 在插着 USB 的电脑选「共享本机 USB」。填写这台电脑的局域网或 VPN IPv4，填写允许共享设备的 VID/PID，例如 `10c4/ea60`，点击「启动共享端」。处理 VirtualHere 的系统授权。
2. 在需要使用设备的电脑选「挂载远程 USB」。输入共享端的 IPv4，点「连接共享端」，然后在列表中选择「挂载」。系统识别后可以在串口、IDE 等软件里使用它。
3. 使用结束后先退出正在占用设备的软件，再点「释放」。结束共享时退出 VirtualHere 服务端。

邻屏 2.2.1 可直接识别 `/Applications/VirtualHereUniversal.app`，页面显示该路径后可以直接点「连接共享端」。如果选择客户端仍报错，可以打开 VirtualHere 自己的界面，右键「USB Hubs」，选择「Specify Hubs」添加共享端 IPv4，再对目标 USB 设备选择「Use」。

USB 走局域网或 VPN 的 TCP 7575。路由器保持此端口无公网映射。本功能使用用户自行安装的 VirtualHere，不包含其二进制、许可证或 USB 驱动。厂商试用限制、网卡绑定和设备支持以官方说明为准。

[VirtualHere 客户端](https://www.virtualhere.com/usb_client_software) · [Windows 共享端](https://www.virtualhere.com/windows_server_software) · [macOS 共享端](https://www.virtualhere.com/osx_server_software)
