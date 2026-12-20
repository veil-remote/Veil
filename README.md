<p align="center">
  <img src="Resources/Assets.xcassets/AppIcon.appiconset/Icon-1024.png" width="128" height="128" alt="Veil" />
</p>

<h1 align="center">Veil</h1>

<p align="center">
  A native iOS / iPadOS remote desktop client for your Mac.<br/>
  Full desktop on an external display with your phone as the trackpad; Apple Pencil, trackpad, and keyboard that work the native way on iPad.
</p>

<p align="center">
  <a href="https://github.com/veil-remote/Veil/releases"><img src="https://img.shields.io/github/v/release/veil-remote/Veil" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
  <img src="https://img.shields.io/badge/Platform-iOS%2026%2B%20%7C%20iPadOS%2026%2B-lightgrey" alt="Platform: iOS 26+ | iPadOS 26+" />
  <a href="https://github.com/veil-remote/VeilHost"><img src="https://img.shields.io/badge/Host-VeilHost-black" alt="Host: VeilHost" /></a>
</p>

<p align="center">
  English | <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="#features">Features</a> •
  <a href="#getting-started">Getting Started</a> •
  <a href="#installation">Installation</a> •
  <a href="#building-from-source">Building</a> •
  <a href="#relationship-to-pinnace">Pinnace</a> •
  <a href="#license">License</a>
</p>

| iPhone session | iPad full screen | External display | Face ID unlock |
|---|---|---|---|
| ![iPhone](docs/images/iphone-session.png) | ![iPad](docs/images/ipad-fullscreen.png) | ![External](docs/images/external-display.png) | ![Face ID](docs/images/face-id-unlock.jpg) |

## Why Veil

Remote desktop tools that *connect* are everywhere. What is missing is one that feels local once you are in. Veil follows a single product principle: **if it can be a good default, it is not an option.** Audio is quality-first by default, the Mac stays muted while your phone plays, and connections race every available path to pick the fastest — you never have to understand a parameter.

## Features

- **Full desktop, not a mirror** — an external display shows your complete Mac desktop while your phone becomes the trackpad; switch between single-window and full-desktop modes anytime
- **High-fidelity audio** — lossless PCM on your local network, adaptive Opus over the internet; disconnecting pauses Mac media automatically, just like AirPods
- **Native input** — Apple Pencil with pressure sensitivity, trackpad gestures, 120 Hz cursor sync, and Dynamic Island shortcut slots saved per device
- **Connections that race** — LAN, Tailscale, and Cloudflare paths compete and the fastest wins; automatic recovery after drops; approve remote authorization prompts with Face ID
- **Files & clipboard** — two-way file transfer and image clipboard sync

## Getting Started

Veil is a client; it needs [VeilHost](https://github.com/veil-remote/VeilHost) running on the Mac you want to control.

1. Install **VeilHost** on your Mac (see the [VeilHost README](https://github.com/veil-remote/VeilHost#installation)).
2. Install **Veil** on your iPhone or iPad (see [Installation](#installation) below).
3. Open Veil and pair with your Mac. On the same network it is discovered automatically; for remote access, sign in with Cloudflare or connect over Tailscale.

## Installation

Download the latest unsigned IPA from [Releases](https://github.com/veil-remote/Veil/releases) (`Veil-v0.1.0-unsigned.ipa`) and sideload it with your preferred tool:

- **AltStore / SideStore** — add the IPA and let it sign with your Apple ID
- **TrollStore** — install directly if your device supports it
- **Xcode** — build and run from source (see below)

Cloudflare web sign-in works out of the box in the release build; no extra configuration is needed.

## Building from Source

Open `PinnaceClient.xcodeproj` in Xcode and build for iOS 26+. To enable Cloudflare web sign-in in your own build, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and fill in your OAuth Client ID (the file is gitignored).

## Relationship to Pinnace

Veil was originally inspired by the product shape of Pinnace. Its host, [VeilHost](https://github.com/veil-remote/VeilHost), is a fork of the open-source [PinnaceHost](https://github.com/hiouttime/PinnaceHost); the client is an independent implementation. Protocol extensions are negotiated through the `veil-ext/1` capability handshake and remain compatible with the original client:

- Dynamic frame-rate / scale negotiation
- Two-way image clipboard and file transfer
- Apple Pencil pressure passthrough
- Remote authorization prompt approval and process-restart recovery
- Cursor shape synchronization

## Engineering Notes

- **Formal verification** — the connection state machine is modeled in TLA+; model checking surfaced 18 concurrency/state issues, all fixed and covered by 26 counterexample regression tests. See [docs/formal-verification.md](docs/formal-verification.md).
- **Multi-agent development** — Veil is built by one person directing a fleet of AI agents, with human review and real-device acceptance gating every feature before it lands.

## Contributing

Issues and pull requests are welcome. If you are reporting a connection or rendering problem, please include your device model, iOS version, network path (LAN / Tailscale / Cloudflare), and what the Mac was doing at the time.

## Acknowledgements

- [PinnaceHost](https://github.com/hiouttime/PinnaceHost) — the open-source host VeilHost is forked from

## License

The client code is licensed under the [MIT License](LICENSE). The `PinnaceProtocol` and `PinnaceCore` components under `Vendor/`, and the companion [VeilHost](https://github.com/veil-remote/VeilHost), are modified from PinnaceHost under the Apache License 2.0; see [NOTICE](NOTICE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
