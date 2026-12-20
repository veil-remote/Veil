# ADR-0002: UIKit 会话视频渲染与输入注入层设计（含真机录屏视觉参照）

- 状态：已采纳（2026-12-07）
- 适用范围：本仓库根目录（Veil iOS 客户端）
- 对齐协议版本：Pinnace `v0.1.4`（`Protocol/v1.md` 第 7–9 节，对应 Swift 包 `PinnaceProtocol`）
- 关联决策：[ADR-001](001-client-architecture.md)

> **明确范围边界**：本 ADR 仅用于规范 M1 **远程桌面视频渲染层、UIKit 手势/键盘输入注入层与会话内浮动控制壳** 的视觉与交互基准；**不实现任何会话/Codex（Surfaces）界面或富文本流式排版依赖**。

---

## 1. 上下文与架构分层

在 Veil 客户端中，设备列表、添加 Mac、设置与配对表单均由 SwiftUI 构建；进入远程桌面会话后，为了获得零拷贝低延迟帧提交与原生多指手势 / 物理键盘 / 中英输入法响应，核心画布采用 **SwiftUI 壳 + UIKit 会话画布**：

- **视频管线**：`VideoPacketParser`（[VideoPacketParser.swift](../../Sources/Video/VideoPacketParser.swift)）与 `VideoDisplayPipeline`（[VideoDisplayView.swift](../../Sources/Video/VideoDisplayView.swift)）在专属 `.userInteractive` 串行队列解析长度前缀 NAL（HEVC VPS/SPS/PPS 与 H.264 SPS/PPS），构造带独立所有权的 `CMBlockBuffer` 与 `CMSampleBuffer` 并送入 `AVSampleBufferDisplayLayer`（通过 `AVSampleBufferVideoRenderer` 提交）。首帧到达前若收到 Delta 帧或渲染管线出现错误，节流触发关键帧请求 `ControlRequest.requestKeyframe`。
- **输入管线**：`SessionCanvasViewController` 与 `SessionInputView`（[SessionCanvasViewController.swift](../../Sources/Input/SessionCanvasViewController.swift)）承载原生 `UIGestureRecognizer`（单击左键、双指单击辅助点按、单指拖动 `drag`、双指滚动含惯性 `momentumBegan`、双指捏合缩放 `magnify`）以及 `UIKeyInput`、`UIKeyCommand` 与 `UIResponder.pressesBegan/Ended`，配合底部快捷键栏 `InputAccessoryBar`（[InputAccessoryBar.swift](../../Sources/Input/InputAccessoryBar.swift)）。
- **会话容器**：`SessionContainerView`（[SessionContainerView.swift](../../Sources/Views/SessionContainerView.swift)）负责在会话连接期与已连接期叠加浮动控制壳与键盘扩展。

---

## 2. 视觉与交互参照（基于官方真机录屏）

参照在真实 iPad Pro 11"（HEVC `2778×1940`，120Hz 容器时间基 / 活动帧 VFR 峰值 `60.0fps`，2218 帧，38.50s）与真实 iPhone 17 Pro（HEVC `1206×2622`，`60.0fps`，3601 帧，60.09s）上的操作录屏分析结果，会话期各控件与过渡态基准如下：

### 2.1 iPad 横屏会话控制布局
- **右侧边缘浮动控制条**：
  - 垂直排列 3–4 枚圆形半透明深色毛玻璃按钮，右距屏幕边缘留白：顶部启动台 Grid 按钮、当前聚焦 Mac 应用图标按钮（在启动台切换态出现）、菜单栏/操作面板按钮、`...` 更多控制按钮。
- **右侧展开的控制中心浮层**：
  - 上半区 3 列功能磁贴：`键盘`、`自动键盘`、`缩放画面`、`小窗`、`静音`、`连接信息`。
  - 中段分段选择：`输入方式`（`触摸屏` | `触控板`）。
  - 下段性能下拉：`连接性能`（`自动 ⌄`，点开内联子菜单列出 `更高清晰度` / `画面优先` / `自动` / `流畅优先` / `更高流畅度`，展开时长实测约 `150.0ms`）。
  - 底部三键操作条：`⚙️ 设置`、`返回列表`、红色破坏性文字 `⊗ 断开`。
- **Mac 菜单栏代理弹层**：
  - 在 `t=16.25s–21.1s` 区间从右侧控制条展开实时 macOS 菜单树（如 `Apple` / `Xcode` / `文件` / `编辑` / `视图` / `窗口` / `帮助`），层级切换在 `50–145ms` 内完成。

### 2.2 iPhone 竖屏会话控制布局
- **底部三段悬浮栏**：
  - 左段：`[App 图标 + 应用名 + ⌃/⌄]` 胶囊，控制应用内附属工具浮条显隐；
  - 中段：`操作` 胶囊（切换触摸/触控板手势模式或快捷面板）；
  - 右段：`...` 圆形按钮（拉起与 iPad 同源的控制中心弹层：顶栏两排功能磁贴含 `键盘 / 自动键盘 / 缩放画面 / 小窗 / 静音 / 连接信息 / 启动台`，下接 `输入方式`、`连接性能` 与 `设置 / 返回列表 / 断开`）。
  - 悬浮栏上方居中短横条（Grabber）支持上拉调出 Mac 启动台浮层。

### 2.3 启动台与全屏应用过渡态（Mac App / Launcher 映射）
- **应用加载过渡态**：纯黑背景居中显示目标 Mac App 图标（带柔和白晕）与转圈文案「正在打开 <App>」，iPad 实测 `258.3ms` 进入加载态、`491.7ms` 解码首帧切入实时窗口桌面。
- **启动台界面**：深色高斯模糊背景，按「窗口」（横向窗口缩略图或聚合卡片如 `信息 2`）、「程序坞」（居中 Dock 圆角托盘带角标红点）、「全部应用」（网格图标）分组，底部/右侧带 `🔍 搜索应用和窗口`。

### 2.4 状态提示、错误浮条与列表双向联动
- **连接中卡片**（`正在准备屏幕`）：iPad 为居中圆角白卡（`433.3ms` 弹出），iPhone 为底部抽屉圆角白卡（`450–466.7ms` 上滑），内部展示 16:10 缩略图、粗体主机名、转圈提示「正在准备屏幕」、次级来源标签「局域网 · <地址>」及全宽 `#ECECEF` 胶囊「取消」。
- **控件无响应提示**：底部控制栏上方居中弹出深色半透明胶囊 Toast：`⚠️ 访达没有响应这个控件 (-25205)`。
- **返回列表与已连接卡片状态**：从会话返回设备列表时窗口执行 Hero 缩放收回到对应主机卡片（iPad 断开返回实测 `551.7ms`，iPhone 带缩放回弹实测 `966.7ms`），列表卡片状态绿点同步显示 `已连接 · Xcode` 等活跃状态。

---

## 3. 对现有客户端实现与后续迭代的约束
1. 保持 UIKit 画布与 `AVSampleBufferDisplayLayer` 独占会话核心区，避免在视频帧热路径引入 SwiftUI 视图重组。
2. 后续如继续扩展会话内悬浮条、菜单栏代理或启动台视觉细节，须直接沿用 `275.0ms / 208.3ms` 弹层节律与 `.spring(response: 0.43, dampingFraction: 0.86)` 的转场曲线。
3. 再次重申：**不实现任何 Codex / Surfaces 会话流界面**。
