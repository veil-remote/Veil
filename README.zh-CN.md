<p align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/Icon-1024.png" width="128" height="128" alt="Veil" />
</p>

<h1 align="center">Veil</h1>

<p align="center">
  原生 iOS / iPadOS 远程 Mac 桌面客户端。把 Mac 的完整桌面带到口袋里：外接屏上是全桌面，手机是触控板；iPad 上 Pencil、触控板、键盘都按原生方式工作。
</p>

<p align="center">
  <a href="README.md">English</a> | 简体中文
</p>

> Veil 的 Host 端 VeilHost fork 自开源项目 [PinnaceHost](https://github.com/hiouttime/PinnaceHost)，在此基础上扩展了协议能力（见下）。客户端为独立开发。

## 截图

| iPhone 会话 | iPad 全屏 | 外接屏模式 | Face ID 解锁 |
|---|---|---|---|
| ![iPhone](docs/images/iphone-session.png) | ![iPad](docs/images/ipad-fullscreen.png) | ![External](docs/images/external-display.png) | ![Face ID](docs/images/face-id-unlock.jpg) |

## 为什么做 Veil

远程桌面不缺能连上的工具，缺的是「连上之后像本地一样顺手」。Veil 的产品原则只有一条：**能默认的就不给选项**。音频默认音质优先、Mac 默认静音手机出声、连接自动竞速选最快路径——用户不需要理解任何参数。

## 功能

- **完整桌面**：外接显示器输出 Mac 全桌面，手机变触控板；单窗口与全桌面两种模式
- **音频**：局域网 PCM 无损传输，广域网自适应 Opus；断开自动暂停 Mac 媒体，像 AirPods 一样
- **输入**：iPad Pencil（含压感）、触控板手势、120Hz 光标同步、动态岛快捷槽位（按设备保存配置）
- **连接**：多地址竞速（局域网 / Tailscale / Cloudflare）、断线自动恢复、Face ID 批准远端授权弹窗
- **文件与剪贴板**：双向文件传输、图片剪贴板同步

## 与 Pinnace 的关系

Veil 最初参考 Pinnace 的产品形态，Host 端 fork 自其开源的 PinnaceHost。协议扩展通过 `veil-ext/1` 能力协商实现，与原版客户端保持兼容：

- 动态帧率 / 缩放协商
- 双向图片剪贴板与文件传输
- Pencil 压感透传
- 远端授权弹窗批准、进程重启恢复
- 光标形状同步

## 工程实践

- **形式化验证**：连接状态机用 TLA+ 建模，模型检查发现 18 项并发/状态问题，全部修复并补 26 项反例回归测试。规格与验证方法见 [docs/formal-verification.md](docs/formal-verification.md)。
- **多 Agent 并行开发**：本项目由一人指挥多 Agent 舰队迭代，人工负责验收与产品取舍。每个功能都经过真机验收后才合入。

## 构建

- 客户端：Xcode 打开 `PinnaceClient.xcodeproj`，iOS 17+（如需启用 Cloudflare 网页登录，可参考 `Config/Local.xcconfig.example` 配置本地 `Config/Local.xcconfig`）
- Host：在 Mac 上运行 VeilHost（见 [VeilHost 仓库](https://github.com/veil-remote/VeilHost)）

## 许可证

客户端代码采用 [MIT License](LICENSE)。仓库内 `Vendor/` 下引用的 `PinnaceProtocol`、`PinnaceCore` 及配套 [VeilHost](https://github.com/veil-remote/VeilHost) 基于 Apache License 2.0 授权的 PinnaceHost 修改，详见 [NOTICE](NOTICE) 与 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
