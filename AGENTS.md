# Veil（PinnaceClient）工程与设计协作约定

## 1. UI / UX / 动效规范（强制前置阅读）

修改任何界面、布局、配色、Liquid Glass 材质、交互手势或动效代码（尤其是 `Sources/Views/`、`Sources/Input/`、`Sources/Launcher/`、`Sources/Video/`）前，**必须先阅读并严格遵守 [`docs/design-spec.md`](docs/design-spec.md)**：

- 严格遵守第 2 节 **「不要什么」黑名单**（禁止过冲回弹、禁止 iOS 26 玻璃外包双层描边、禁止半透灰抽屉底、禁止全屏入口残留小白条、禁止抽屉/键盘期误触发重配遮罩、禁止横屏抽屉右侧轨出现 `操作` 按钮等）。
- 所有圆角、间距、色值、透明度、动效时长、重排防抖阈值与按键按压反馈均以 `docs/design-spec.md` 第 3–5 节为准；如需调整参数，须真机验证并同步更新规范文档。
- 完成界面或交互修改后，须逐项核对 `docs/design-spec.md` 第 7 节 **「交付前自检清单」**。

## 2. 仓库结构与构建规则

- 本仓库（`com.veil.client`）通过 `Vendor/` 内嵌自包含依赖 `PinnaceProtocol` 与 `PinnaceCore`，无需外部源码目录即可直接编译。
- 详细编译与测试命令见 [`README.md`](README.md)：
  - **模拟器编译**（默认关闭签名 `CODE_SIGNING_ALLOWED: NO`）：
    `xcodebuild build -project PinnaceClient.xcodeproj -scheme PinnaceClient -destination 'platform=iOS Simulator,name=iPhone 17'`
  - **单元测试**：修改逻辑或协议/状态机代码后运行 `xcodebuild test`；**纯文档改动无需运行全量测试或触发编译**。
  - 若修改了 `project.yml`，须同步运行 `xcodegen generate` 更新 `PinnaceClient.xcodeproj`。

## 3. 代码与 Git 纪律

- 明确任务边界：文档任务严禁修改 `.swift`、`.xcodeproj` 或 `project.yml`。
- 未经明确要求，仅做本地 `git commit`，不要执行 `git push`。

## 4. 形式化验证（TLA+ / TLC）

涉及核心并发状态机、重连竞速、跨场景路由或音视频代际同步的改动与排查，遵循以下形式化验证流程（建模模板、排查清单与已有不变式索引见 [`docs/formal-verification.md`](docs/formal-verification.md)）：

### 何时必须用 vs 何时不用

- **必须 / 优先运行 TLC**：
  - 改动或排查 `PinnaceSessionClient`（连接 / 竞速 / 重连 / `transportEpoch` / `dialGeneration` / `OrderedFrameSender`）；
  - 改动或排查 `SessionLifecycleCoordinator` / `SessionLifecycleStateMachine`（切后台 / PiP / 恢复 / 断连）；
  - 改动或排查 `ExternalDisplayCoordinator`（跨 `UIWindowScene` 路由 / 桌面模式同步）；
  - 改动或排查 `AudioStreamDecoder` / `AdaptiveAudioJitterBuffer` / `SessionAudioPlayer`（代际热切 / 可靠流↔Datagram 乱序 / 路由切换）；
  - 新增任意异步状态机、并发锁或重连逻辑，以及实现复杂并发模块前的设计预演。
- **不要滥用**：
  - 纯静态 UI 排版、样式文案、简单单步 CRUD、孤立纯函数直接走编译与单元测试，无需建 TLA+ 模型。

### 四条实操铁律

1. **小作用域防状态爆炸**：将连接、请求、代际等有界域控在 `N = 2`（必要时至多 `3`），用非确定性超时替代无界时钟；显式拆出 `await` 挂起点、Actor 切换点、跨通道无序交错（可靠流 vs Datagram）与异步清理/回调点。
2. **源码 1:1 映射、零误报**：每个 TLA+ Action 注释标注真实源码 `file:line`；TLC 报出的每条反例必须回读完整上下文（含调用链与已有守卫），排除建模误差后再定性为真缺陷。
3. **先证修复模型归零，再改业务代码**：先在修复版 `.tla` 中验证防护逻辑并跑出全状态空间 `queue = 0`、0 死锁、0 不变式违例，再落地修改 Swift 源码。
4. **反例转回归单测**：每条确认的最短反例路径必须固化为确定性回归单测（优先追加至 `Tests/PinnaceClientTests/TLAFormalVerificationRegressionTests.swift`），防止后续重构回归。

### 本地工具链与运行命令

- 依赖 **JDK 17+** 与 `tla2tools.jar`，优先使用 `${TLA2TOOLS_JAR:-$HOME/.local/share/tla/tla2tools.jar}`；缺失时可从 `https://github.com/tlaplus/tlaplus/releases/latest/download/tla2tools.jar` 下载至 `$HOME/.local/share/tla/tla2tools.jar`。
- 推荐运行命令：
  ```sh
  java -XX:+UseParallelGC -cp "${TLA2TOOLS_JAR:-$HOME/.local/share/tla/tla2tools.jar}" \
    tlc2.TLC -workers auto -deadlock -cleanup -metadir /tmp/tlc-meta -config Model.cfg Model.tla
  ```
- 临时 `.tla` / `.cfg` 与 TLC `states/` 元数据统一放在 `/tmp` 或外部 scratch 目录（通过 `-metadir /tmp/tlc-meta` 隔离），**严禁把 `states/` 提交进仓库**。

### 已有回归基线

- 修改上述并发模块前，先参考 [`Tests/PinnaceClientTests/TLAFormalVerificationRegressionTests.swift`](Tests/PinnaceClientTests/TLAFormalVerificationRegressionTests.swift) 中已沉淀的并发回归场景（覆盖重连 `transportEpoch`/`dialGeneration`、发送器 `OrderedFrameSender` 防反杀与乱序附着、音频代际热切静音黑洞与路由切换、外接屏 `UIWindowScene`/桌面模式同步、切后台与 PiP 生命周期），沿用其中的测试替身与不变式。
