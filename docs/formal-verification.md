# Veil 形式化验证参考手册（TLA+ / TLC）

本手册配合根目录 [`AGENTS.md`](../AGENTS.md) 第 4 节使用，为改动 Veil 核心并发状态机的 Agent 与开发者提供可直接复用的建模规范、运行命令与回归基线索引。

## 1. 高风险并发模块与典型不变式

| 模块 | 源码位置 | 高发并发风险 | 核心不变式 |
| --- | --- | --- | --- |
| 会话传输与重连 | `Sources/Protocol/PinnaceSessionClient.swift` | 竞速连接、重连后旧 `onError`/延迟 `detach`/乱序 `attach` 反杀新连接、桌面模式与音频配置控制帧乱序 | 单一活跃连接、单调 `transportEpoch` / `dialGeneration`、旧代回调不破坏新代状态、控制帧 FIFO 顺序 |
| 生命周期与 PiP | `Sources/Protocol/SessionLifecycleCoordinator.swift`<br>`Sources/Protocol/SessionLifecycleStateMachine.swift`<br>`Sources/Video/VideoDisplayView.swift` | 切后台/恢复并发触发重连、`PiP` 替换或跨 `UIWindowScene` 转移丢失挂起状态、显式断连/致命失败后误触发自动重连 | `.idle` / 致命 `.failed` 永不复活自动重连、恢复与即时探测至多保留一条活跃连接、后台挂起标记跨场景转移不丢失 |
| 外接屏路由与桌面模式 | `Sources/Video/ExternalDisplayCoordinator.swift` | 反复 `bindSession` 泄漏旧画布视图、未解锁外接屏残留视频未回收、过时桌面模式回包覆盖新意图 | 外接宿主至多挂载当前画布、条件不满足时必定回收视频、旧回包不覆盖挂起桌面模式意图 |
| 音频解码与播放管线 | `Sources/Audio/AudioStreamDecoder.swift`<br>`Sources/Audio/AdaptiveAudioJitterBuffer.swift`<br>`Sources/Audio/SessionAudioPlayer.swift` | 代际热切时可靠流与 Datagram 乱序导致首帧被误丢（静音黑洞）、音频路由切换重置预期代际、切到 framed PCM 后误吞 legacy 空静音包 | 新代际首包不因乱序被永久静音、路由切换保留当前音频配置与预期代际、旧格式空包不污染新管线 |

> 纯静态 UI 排版、样式文案、简单单步 CRUD 与孤立纯函数不适用 TLA+，直接走编译与单元测试即可。

## 2. 本地工具链与标准运行命令

### 环境准备

1. 确认已安装 **JDK 17+**：
   ```sh
   java -version
   ```
2. 获取 `tla2tools.jar`（优先读取环境变量 `TLA2TOOLS_JAR`，默认路径 `$HOME/.local/share/tla/tla2tools.jar`）：
   ```sh
   JAR="${TLA2TOOLS_JAR:-$HOME/.local/share/tla/tla2tools.jar}"
   if [ ! -f "$JAR" ]; then
     mkdir -p "$(dirname "$JAR")"
     curl -fsSL -o "$JAR" https://github.com/tlaplus/tlaplus/releases/latest/download/tla2tools.jar
   fi
   ```

### 运行 TLC

将临时 `.tla` 与 `.cfg` 放在 `/tmp` 或外部 scratch 目录执行，并通过 `-metadir /tmp/tlc-meta` 隔离元数据：

```sh
java -XX:+UseParallelGC \
  -cp "${TLA2TOOLS_JAR:-$HOME/.local/share/tla/tla2tools.jar}" \
  tlc2.TLC -workers auto -deadlock -cleanup -metadir /tmp/tlc-meta \
  -config Model.cfg Model.tla
```

验收通过的标志：
- 输出包含 `Model checking completed. No error has been found.`
- 末尾队列归零（`0 states left on queue`）
- 仓库工作区未产生任何 `states/` 或临时 `.tla`/`.cfg` 文件

## 3. 五步实操闭环

1. **界定小作用域与切分点**
   - 将连接数、请求数、代际数等有界参数控在 `N = 2`（必要时至多 `3`）。
   - 用非确定性 Action（如 `Timeout`、`RouteChange`、`Background`）替代无界时钟与真实毫秒定时器。
   - 必须把每个 `await` 挂起点、Actor 切换点（如 `@MainActor` ↔ 后台 `Task` / `OrderedFrameSender`）、跨通道无序到达（可靠流 vs Datagram）和异步清理点（`detach` / `onError` / `cancel`）拆为独立 Action；同一 `@MainActor` 同步临界区内无 `await` 的语句合并为单个原子 Action，避免人为制造假阳性。

2. **源码 1:1 映射建模**
   - 每个 Action 顶部注释真实 `file:line`，模型变量直接对应核心状态字段。
   - 极简骨架参考：
     ```tla
     ---- MODULE VeilSessionFix ----
     EXTENDS Naturals, Sequences
     CONSTANTS MaxEpoch \* 建议设为 2
     VARIABLES epoch, activeConn, pendingCallback

     Init ==
       /\ epoch = 0
       /\ activeConn = 0
       /\ pendingCallback = {}

     \* Sources/Protocol/PinnaceSessionClient.swift:<line>
     StartConnect == ...

     \* Sources/Protocol/PinnaceSessionClient.swift:<line>
     StaleCallback(e) == ...

     Next == StartConnect \/ \E e \in pendingCallback : StaleCallback(e)

     TypeOK == epoch \in 0..MaxEpoch /\ activeConn \in 0..MaxEpoch
     NoStaleClobber == ...
     ====
     ```
     对应 `Model.cfg`：
     ```cfg
     INIT Init
     NEXT Next
     CONSTANTS
       MaxEpoch = 2
     INVARIANT TypeOK
     INVARIANT NoStaleClobber
     ```

3. **反例零误报复核**
   - TLC 给出反例 trace 后，按状态跃迁逐步回读完整 Swift 调用链与既有守卫（如 `sessionEpoch`、`dialGeneration`、`transportEpoch`、锁保护）。
   - 若反例源于模型漏写已有守卫或把同步段误拆，先修正模型重跑；只有回读源码确认能真实复现的交错才定性为缺陷。

4. **先证修复模型归零，再改业务代码**
   - 先在修复版 `.tla` 中补齐 epoch/generation/order/guard 防护，运行 TLC 直到全状态空间探索完成（`queue = 0`、0 死锁、0 不变式违例）。
   - 按 1:1 映射将已证明的防护落地到 Swift 源码，不凭直觉增量试错。

5. **最短反例转确定性回归单测**
   - 将每条确认的最短反例交错固化到 `Tests/PinnaceClientTests/TLAFormalVerificationRegressionTests.swift`（或对应模块测试文件）。
   - 优先复用文件中已有的确定性测试替身：`MockTLAProtocolConnection`、`MockTLATransport`、`MockTLAPullRenderer`。
   - 修改 Swift 源码及测试后运行对应单测验证通过。

## 4. 已有回归基线索引

[`Tests/PinnaceClientTests/TLAFormalVerificationRegressionTests.swift`](../Tests/PinnaceClientTests/TLAFormalVerificationRegressionTests.swift) 已沉淀以下 15 条经 TLC 反例转化的确定性并发回归用例（SM1 / SM2）：

| 编号 | 测试方法 | 覆盖模块 | 防护场景 |
| --- | --- | --- | --- |
| SM1 A1 | `testBugA1_StaleDesktopModeReplyDoesNotClobberPendingIntent` | `PinnaceSessionClient` | 过时桌面模式回包不覆盖新挂起意图 |
| SM1 A2 | `testBugA2_UnsolicitedFullDesktopOnReconnectRestoresSingleAppOnBuiltInDisplay` | `PinnaceSessionClient` | 重连收到非预期 fullDesktop 时在内置屏恢复单应用模式 |
| SM1 A5 / SM2 1a | `testBugA5_1a_StaleSenderOnErrorDoesNotTearDownReconnectedWinner` | `PinnaceSessionClient` / `OrderedFrameSender` | 旧连接延迟 `onError` 不拆毁重连胜出连接 |
| SM1 A5 / SM2 1b | `testBugA5_1b_DelayedSenderDetachCannotLobotomizeReconnectedSender` | `PinnaceSessionClient` / `OrderedFrameSender` | 旧连接延迟 `detach` 不致残新连接发送器 |
| SM2 8 | `testBug8_OutOfOrderStaleSenderAttachDoesNotClobberNewerConnectionSender` | `OrderedFrameSender` | 乱序旧连接 `attach` 不覆盖新连接发送器 |
| SM2 6 | `testBug6_RapidSequentialSetAudioConfigPreservesFIFOOrderOnWire` | `PinnaceSessionClient` / `OrderedFrameSender` | 连续快速 `setAudioConfig` 在网络线上保持 FIFO 顺序 |
| SM1 B1 | `testBugB1_BindSessionReplacesCanvasWithoutLeakingPreviousViewsOnExternalHost` | `ExternalDisplayCoordinator` | 重新绑定会话替换画布时不泄漏旧视图 |
| SM1 B2 | `testBugB2_BindSessionWithStreamingAndUnlockedFalseReclaimsExternalVideo` | `ExternalDisplayCoordinator` | 流传输中但外接屏未解锁时回收外接视频 |
| SM1 C1a | `testBugC1a_ReplacingPiPControllerClearsRestoringFlagAndSyncsBackgroundSuspension` | `SessionLifecycleCoordinator` / `VideoDisplayView` | 替换 PiP 控制器时清理 restoring 标记并同步后台挂起态 |
| SM1 C1b | `testBugC1b_PrepareForWindowSceneTransferPreservesBackgroundSuspension` | `VideoDisplayView` | 跨 `UIWindowScene` 转移画布时保留后台挂起状态 |
| SM1 C2 / SM2 2 | `testBugC2_2_ResumeAfterBackgroundPlusImmediateProbeLeavesSingleActiveConnection` | `SessionLifecycleCoordinator` / `PinnaceSessionClient` | 后台恢复叠加即时探测后只保留单一活跃连接 |
| SM1 C3 | `testBugC3_IdleAndFatalFailedInInactiveOrBackgroundNeverTriggerReconnectOrResurrectAutoReconnect` | `SessionLifecycleStateMachine` / `PinnaceSessionClient` | 非活跃/后台下显式断连与致命失败永不触发或复活自动重连 |
| SM2 3 | `testBug3_GenerationHotSwitchReorderingDoesNotDropInitialReliableFrames` | `AudioStreamDecoder` / `AdaptiveAudioJitterBuffer` / `SessionAudioPlayer` | 音频代际热切期间可靠流与 Datagram 乱序不丢首帧（防静音黑洞） |
| SM2 4 | `testBug4_AudioRouteChangePreservesActiveAudioConfigAndExpectedGeneration` | `SessionAudioPlayer` / `PinnaceSessionClient` | 音频路由切换保留活跃配置与预期代际 |
| SM2 5 | `testBug5_LegacyEmptySilencePacketDroppedAfterSwitchingToFramedPCM` | `AudioStreamDecoder` | 切换至 framed PCM 后丢弃旧格式空静音包 |

## 5. 常见陷阱速记

- **状态爆炸**：忘记限制 `N = 2` 或把重连次数、消息队列长度建模为无界自然数 → 补上 `CONSTANT` 上界或 `CONSTRAINT`。
- **假阳性**：把同一 `@MainActor` 内无 `await` 的同步代码拆成多个 Action，或漏掉源码已有的 `epoch` / `dialGeneration` 校验 → 先对照源码补齐守卫再评估反例。
- **假阴性**：把跨 `await` 或异步回调的清理画成单个原子 Action，掩盖了挂起交错窗口 → 显式拆出“入队/触发”与“异步执行”两个 Action。
- **临时目录污染**：未传 `-metadir /tmp/tlc-meta` 而在仓库内生成 `states/` → 虽然 `.gitignore` 已忽略 `states/`，仍应始终在 `/tmp` 或外部 scratch 运行 TLC。
