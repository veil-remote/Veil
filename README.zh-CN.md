<p align="center">
  <img src="apps/ios/Resources/Assets.xcassets/AppIcon.appiconset/Icon-1024.png" width="128" height="128" alt="Veil" />
</p>

<h1 align="center">Veil</h1>

<p align="center">
  原生远程 Mac 桌面 Monorepo —— 集成 macOS 宿主端（<strong>VeilHost</strong>）、<strong>iOS / iPadOS</strong> 与 <strong>Android</strong> 客户端，以及共享 Rust QUIC / ICE / Tailnet 传输核心。
</p>

<p align="center">
  <a href="https://github.com/veil-remote/Veil/releases?q=host-v"><img src="https://img.shields.io/github/v/release/veil-remote/Veil?filter=host-v*&label=VeilHost" alt="VeilHost Release" /></a>
  <a href="https://github.com/veil-remote/Veil/releases?q=ios-v"><img src="https://img.shields.io/github/v/release/veil-remote/Veil?filter=ios-v*&label=iOS" alt="iOS Release" /></a>
  <a href="https://github.com/veil-remote/Veil/releases?q=android-v"><img src="https://img.shields.io/github/v/release/veil-remote/Veil?filter=android-v*&label=Android" alt="Android Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT%20%26%20Apache%202.0-blue.svg" alt="License: MIT & Apache 2.0" /></a>
</p>

<p align="center">
  <a href="README.md">English</a> | 简体中文
</p>

<p align="center">
  <a href="#下载安装">下载</a> •
  <a href="#核心特性">特性</a> •
  <a href="#目录结构">目录结构</a> •
  <a href="#从源码构建">构建</a> •
  <a href="#工程亮点">工程亮点</a> •
  <a href="#开源协议">许可</a>
</p>

| iPhone 会话 | iPad 全屏 | 外接显示器 | Face ID 解锁 |
|---|---|---|---|
| ![iPhone](docs/images/iphone-session.png) | ![iPad](docs/images/ipad-fullscreen.png) | ![External](docs/images/external-display.png) | ![Face ID](docs/images/face-id-unlock.jpg) |

## 下载安装

本仓库此后采用按平台前缀独立发版的 Tag 策略：`host-v*`、`ios-v*`、`android-v*`（未来预留 `harmony-v*`）。既有 `v0.1.0` 发布版永久保留在原地址可下载：

| 平台 | 产物 | 当前 `v0.1.0` 下载 | 后续 Monorepo Tag |
| --- | --- | --- | --- |
| **macOS 宿主端（VeilHost）** | `VeilHost-*.zip`（macOS 15+，新构建支持 Apple Silicon + Intel 通用包） | [VeilHost v0.1.0](https://github.com/veil-remote/VeilHost/releases/tag/v0.1.0) *（已归档）* | [Veil Releases](https://github.com/veil-remote/Veil/releases) 中的 `host-v*` |
| **iOS / iPadOS 客户端** | `Veil-*-unsigned.ipa`（iOS 26+ / iPadOS 26+） | [Veil v0.1.0](https://github.com/veil-remote/Veil/releases/tag/v0.1.0) | [Veil Releases](https://github.com/veil-remote/Veil/releases) 中的 `ios-v*` |
| **Android 客户端** | `Veil-Android-*-arm64-v8a.apk`（Android 8.0+） | [Veil-Android v0.1.0](https://github.com/veil-remote/Veil-Android/releases/tag/v0.1.0) *（已归档）* | [Veil Releases](https://github.com/veil-remote/Veil/releases) 中的 `android-v*` |

> **旧仓库已归档：** [`veil-remote/VeilHost`](https://github.com/veil-remote/VeilHost) 与 [`veil-remote/Veil-Android`](https://github.com/veil-remote/Veil-Android) 已设为只读归档，现有 `v0.1.0` 下载链接永久有效；后续开发与发版统一在 `veil-remote/Veil` 进行。

## 核心特性

- **完整桌面与单窗口双模式** —— 采用安全的 Tier 2 `CGMainDisplayID` 直采模式（规避 macOS 硬件镜像死锁），外接显示器全屏操控桌面时手机变身触控板，也可从应用库直达单个应用窗口。
- **48 kHz 高保真音频** —— tap-only 48 kHz 采集，局域网无损 PCM16、外网自适应 Opus，支持高优先级可靠 QUIC 音质优先模式；远控时 Mac 默认静音，断连自动暂停媒体。
- **原生多端交互** —— Apple Pencil 压感、120 Hz 光标形状同步、直触与相对触控板模式、Android 端 `1×–4×` 本地视口缩放与光标边缘跟随、双向图片剪贴板与分片文件传输。
- **多路径竞速与远程接入** —— LAN、Tailscale 与 Cloudflare TURN-over-TLS 并行竞速选最优链路，内置 `utun` 代理绕过（`IP_BOUND_IF` / `IPV6_BOUND_IF`）、自动重连，以及 Face ID / 生物识别审批 Mac 授权弹窗。

## 目录结构

```text
veil-remote/Veil/
├── core/               # [Apache-2.0] 共享 Rust 传输核心（QUIC、ICE、Tailnet、DERP、UniFFI）
│   └── ffi/            # build-apple.sh（macOS 通用 + iOS）与 build-android.sh（NDK r28+ 16 KB）
├── packages/           # [Apache-2.0] macOS 与 iOS 共享 Swift Packages（唯一真相源）
│   ├── PinnaceProtocol/
│   ├── PinnaceCore/    # PinnaceFFI.swift 已入仓；.xcframework 保持 gitignore
│   └── PinnaceHostKit/
├── host/               # [Apache-2.0] macOS VeilHost 应用、虚拟摄像头扩展、Protocol/v1.md 与向量
├── apps/
│   ├── ios/            # [MIT] iOS / iPadOS 客户端（XcodeGen，引用 ../../packages/*）
│   ├── android/        # [MIT] Android 客户端与 Kotlin :protocol 模块（Gradle）
│   └── harmony/        # [MIT] 预留 HarmonyOS Next 客户端目录
├── docs/               # 共享架构文档、设计规范、形式化验证与脱敏截图
├── scripts/            # fetch-prebuilt-core.sh（从 host-v* Release 拉取预编 XCFramework）
└── .github/workflows/  # 按路径隔离的 CI 与按 Tag 前缀触发的 Release 工作流
```

## 从源码构建

### 环境依赖

- **Apple 端（`host/`、`apps/ios/`）**：macOS 15+、Xcode 26+、[XcodeGen](https://github.com/yonaskolb/XcodeGen)（iOS 需 `brew install xcodegen`），以及 Rust 目标：
  ```sh
  rustup target add aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
  ```
  *（若未安装 Rust，待 `host-v*` 发布预编 XCFramework 后可直接运行 `./scripts/fetch-prebuilt-core.sh`。）*
- **Android 端（`apps/android/`）**：JDK 17+ 与 Android SDK 35；仅在重编 `core/` 时需要 Rust + `cargo-ndk` + `aarch64-linux-android` + NDK r28+。

### 1. 构建共享 Rust 核心

```sh
# Apple XCFramework -> packages/PinnaceCore/pinnace_ffiFFI.xcframework（gitignore）
zsh core/ffi/build-apple.sh

# Android .so 与 Kotlin UniFFI 绑定 -> apps/android/app/src/main/{jniLibs,java}
bash core/ffi/build-android.sh

# Rust 单元测试（校验 host/Protocol/vectors/v1.json）
(cd core && cargo test)
```

### 2. macOS 宿主端（`host/`）

```sh
(cd packages/PinnaceProtocol && swift test)
(cd packages/PinnaceCore && swift test)
xcodebuild test -project host/PinnaceHost.xcodeproj -scheme PinnaceHost -destination 'platform=macOS'
```

可选签名与 Cloudflare OAuth 配置：复制 `host/Config/Local.xcconfig.example` 为 `host/Config/Local.xcconfig`。详见 [`host/README.md`](host/README.md)。

### 3. iOS / iPadOS 客户端（`apps/ios/`）

```sh
(cd apps/ios && xcodegen generate)
xcodebuild build -project apps/ios/PinnaceClient.xcodeproj -scheme PinnaceClient \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

可选 Cloudflare OAuth 配置：复制 `apps/ios/Config/Local.xcconfig.example` 为 `apps/ios/Config/Local.xcconfig`。详见 [`apps/ios/README.md`](apps/ios/README.md)。

### 4. Android 客户端（`apps/android/`）

```sh
(cd apps/android && ./gradlew :protocol:test :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease)
```

可选 Cloudflare OAuth 与签名配置：复制 `apps/android/config/local.properties.example` 为 `apps/android/config/local.properties`。详见 [`apps/android/README.md`](apps/android/README.md)。

## 工程亮点

- **形式化验证（TLA+/TLC）**：核心并发与会话/音频/重连状态机经过 TLA+ 建模验证，并配有自动化回归单测，详见 [`docs/formal-verification.md`](docs/formal-verification.md)。
- **协议单一真相源**：`packages/PinnaceProtocol/` 消除 macOS 与 iOS 的双份代码漂移，Rust（`core/tests/vectors.rs`）与 Swift（`VectorsTests.swift`）共享同一份 `host/Protocol/vectors/v1.json` 测试向量。
- **多路径竞速与代理绕过**：LAN、Tailscale 与 Cloudflare TURN-over-TLS（`turn_tls`）并行竞速，配合 `socket2` 接口绑定绕过用户态 `utun` 代理。
- **高保真音频与安全全桌面采集**：tap-only 48 kHz 采集、可靠 QUIC 音质模式与 Tier 2 `CGMainDisplayID` 直采方案。
- **架构与协作文档**：详见 [`docs/design-spec.md`](docs/design-spec.md) 与 [`CONTRIBUTING.md`](CONTRIBUTING.md)。

## 与 PinnaceHost 的关系

`core/`、`packages/` 与 `host/` 衍生自开源项目 [PinnaceHost](https://github.com/hiouttime/PinnaceHost)（v0.1.4，Apache License 2.0），完整保持与基线 v0.1.4 客户端的协议兼容，并通过 `veil-ext/1` 能力握手协商 Veil 增强特性。

## 开源协议

| 目录 | 协议 | 说明 |
| --- | --- | --- |
| `apps/ios/` | [MIT](apps/ios/LICENSE) | 原生 iOS / iPadOS 客户端 |
| `apps/android/` | [MIT](apps/android/LICENSE) | 客户端源码与 Kotlin `:protocol` 模块（`libpinnace_ffi.so` 与 UniFFI 绑定源自 `core/` 为 Apache-2.0，见 [`apps/android/NOTICE`](apps/android/NOTICE)） |
| `apps/harmony/` | [MIT](apps/harmony/LICENSE) | 预留 HarmonyOS Next 客户端 |
| `core/` | [Apache-2.0](core/LICENSE) | 共享 Rust 传输核心（衍生自 PinnaceHost v0.1.4） |
| `packages/` | [Apache-2.0](packages/LICENSE) | 共享 Swift Packages（`PinnaceProtocol`、`PinnaceCore`、`PinnaceHostKit`） |
| `host/` | [Apache-2.0](host/LICENSE) | macOS VeilHost 宿主应用（衍生自 PinnaceHost v0.1.4） |

完整说明见 [`LICENSE`](LICENSE)、[`LICENSE-MIT`](LICENSE-MIT)、[`LICENSE-APACHE`](LICENSE-APACHE)、[`NOTICE`](NOTICE) 与 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。
