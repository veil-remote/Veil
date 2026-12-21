# ADR-001: Veil iOS 客户端 M1 架构与技术选型

- 状态：已采纳（2026-12-07）
- 适用范围：本仓库根目录（Veil iOS 客户端）

## 1. 上下文与约束

本客户端（**Veil**，`com.veil.client`）为自用 iOS 远程控制端，目标是通过 `Protocol/v1.md`（协议与宿主源自 **PinnaceHost v0.1.4**，Apache-2.0）连接 Mac 端的 `PinnaceHost`，覆盖设备发现/直连、20 轮 Passkey 配对、Keychain 信任持久化、低延迟视频解码渲染、鼠标/触控板手势与中英输入、剪贴板辅助与虚拟屏幕预设切换。明确排除会话/Codex（Surfaces）、摄像头回传、麦克风与文件传输。

## 2. 架构决策

### 2.1 外壳 SwiftUI + 会话画面 UIKit 混合架构
- **SwiftUI 外壳**：承担设备列表（`HostListView`）、添加 Mac（`AddHostSheetView`）、配对输入（`PairingSheetView`）、设置（`SettingsSheetView`）、剪贴板辅助（`ClipboardSheetView`）以及会话容器浮层（`SessionContainerView`）。界面风格以 iPad/iPhone 原生操作体验与视觉基准为准；在 iPhone 窄屏下设备列表默认双列竖卡（底栏左布局切换 + 右搜索胶囊），「添加 Mac」左右分栏改为上下堆叠，且完全不实现会话/Codex 界面。
- **UIKit 会话画面**：详细设计与视觉/交互参照见 [ADR-0002](0002-uikit-session-view.md)。
  - `VideoDisplayView`（`UIView` 重写 `layerClass` 为 `AVSampleBufferDisplayLayer`）在专属串行队列中将 `VideoPacket` 解包为 `CMVideoFormatDescription` + 独立所有权的 `CMBlockBuffer` + `CMSampleBuffer` 并直接送显，保证低延迟与模拟器兼容性。
  - `SessionCanvasViewController` 挂接原生 `UIGestureRecognizer`（单击左键、双指点击右键、单指拖拽、双指滚动含惯性 `momentumBegan`、双指捏合缩放 `magnify`）以及继承/遵循 `UIKeyInput`、`UIKeyCommand` 与 `UIResponder.pressesBegan/Ended` 的中英输入视图与快捷键栏 `InputAccessoryBar`。

### 2.2 依赖隔离与传输抽象（对齐 Host v0.1.4）
- 仅引入仓内自包含的 Apache-2.0 Swift Package：
  - `Vendor/PinnaceProtocol`（源自 `hiouttime/PinnaceHost` v0.1.4，纯 Swift `CBOR` / `ControlRequest` / `ControlResponse` / `RelayFrame` / `Passkey` 及可选的 `PinnaceCloudflare` 远程信令模块）；
  - `Vendor/PinnaceCore`（历史路径；现已统一收口至 `veil-remote/Veil` monorepo 的 `packages/PinnaceCore`，提供预编译 `pinnace_ffiFFI.xcframework`：`ios-arm64`、`ios-arm64-simulator`、`macos-arm64`，运行 `v0.1.4` `Protocol/v1.md` 第 1–4 节定义之 TLS 1.3 + `X25519MLKEM768` + ALPN `pinnace/1` + SNI `pinnace` + P-256 双向认证 + 端口 `5988` TCP/QUIC 竞速 + 前导 `42 4E 01 00`）。
- 为彻底隔离模块名冲突与后续切换成本，`import PinnaceCore` 严格收口在 [PinnaceTransport.swift](../../Sources/Protocol/PinnaceTransport.swift) 单一文件内，向上暴露 `PinnaceConnectionProtocol`、`PinnaceTransportProtocol` 与 `CoreTransport`。不引入 `ListViewKit`、`MarkdownView`、`Litext`、`SwiftMath`、`swift-cmark`、`DisplayLink` 等任何多余包。

### 2.3 视频编解码兼容策略
- `PinnaceHost` 的 `RelaySession` 要求客户端 `SessionOptions` 同时包含 `.hevc` 与 `.aacELD`，否则以 `.unsupportedCodecs` 拒绝启动会话。因此客户端在 `SessionOptions` 中声明 `videoCodecs: [.hevc, .h264]`、`audioCodecs: [.aacELD, .opus]`（`audio: false`），并在 `VideoPacketParser` 中同时完整支持：
  - **HEVC**：解析 VPS (32)、SPS (33)、PPS (34) 构造 `CMVideoFormatDescriptionCreateFromHEVCParameterSets`；
  - **H.264**：解析 SPS (7)、PPS (8) 构造 `CMVideoFormatDescriptionCreateFromH264ParameterSets`。

### 2.4 剪贴板与显示器切换（Protocol v1 边界说明）
- **剪贴板**：`Protocol/v1.md` v1 尚未定义独立剪贴板同步消息帧。客户端提供剪贴板面板，将 `UIPasteboard.general.string` 通过 `ControlRequest.text` 注入 Mac，并提供快捷 `⌘C` / `⌘V` 按键发送。
- **显示器切换**：Mac 端 `HostModel` 创建单一可动态缩放的 `VirtualDisplay`，因此客户端顶部栏提供分辨率预设（跟随屏幕 / `1280×800` / `1440×900` / `1920×1080`），通过 `ControlRequest.resizeDisplay` 实时调整远程虚拟屏幕尺寸。

### 2.5 无签名模拟器 Keychain 降级兜底
- 模拟器构建使用 `CODE_SIGNING_ALLOWED=NO`，无 `keychain-access-groups` 签名时 iOS `SecItemAdd` / `SecItemCopyMatching` 可能返回 `errSecMissingEntitlement`（`-34018`）。`IdentityStore` 与 `TrustedHostStore` 优先读写 iOS Keychain；仅当系统返回 `errSecMissingEntitlement` 时才降级保存到应用沙盒 `Application Support/Veil/`，并显式暴露 `storageBackend` 状态以便日志与界面如实显示。
