# Veil 客户端 UI 与动效设计规范

> 适用范围：Veil（`com.veil.client`）iOS / iPadOS 远程控制客户端全部界面、玻璃材质、布局几何、动效曲线与关键交互。  
> 本文档所有参数均核对自当前真机定稿代码实现（`Sources/Views/`、`Sources/Input/`、`Sources/Launcher/`、`Sources/Protocol/`、`Sources/Video/`）。**纯规范约束文档：任何界面、动效或交互改动前必须先核对本规范，不得擅自偏离。**

---

## 1. 设计定位与核心原则

1. **纯黑工具美学（Pure-Black Utility Canvas）**：远程会话底层画布、全屏抽屉与全屏入口背景严格使用纯黑 `#000000`，确保 Mac 画面、系统圆角与物理边框（灵动岛 / 刘海）零色差融合；设备列表与设置 Sheet 则保持 iOS 原生浅灰分组背景（`RGB 242, 243, 247` + 纯白卡片 `#FFFFFF`）。
2. **iOS 26 原生 Liquid Glass 优先**：会话悬浮胶囊（Dock）、横屏侧轨、控制中心、Touch Bar 悬浮条与键盘扩展快捷键栏在 iOS 26+ 优先使用系统原生 `Glass.regular.interactive()` / `UIGlassEffect`（同组容器共享 `GlassEffectContainer` 光学折射与变形），低版本平滑降级为 `.regularMaterial` / `.systemUltraThinMaterialDark`。
3. **克制减法（Subtraction）**：删掉多余边框、重复提示文字、固定分页小圆点与无意义角标。文字仅承担必要识别职责，图标与留白承担主要视觉呼吸感。
4. **一控件一动作（One Control, One Action）**：会话内胶囊与弹窗动作明确单一，互斥面板（`menuBar` / `touchBar` / `controlCenter` / 抽屉）任意时刻最多展开一个；全屏转场或键盘遮挡时主动退避非必要 HUD。
5. **零过冲稳重动效（Zero-Overshoot Motion）**：全套交互统一采用 `extraBounce: 0` 的 `.smooth` 曲线与接近临界阻尼（`0.98`）的抽屉弹簧，拒绝弹性回跳、拖影闪烁或流式布局半途跳变。

---

## 2. 明确「不要什么」（Don'ts / 视觉与交互黑名单）

| 禁止项 | 错误表现 | 代码护栏与正确做法 |
| :--- | :--- | :--- |
| **禁止过冲回弹动画** | 使用默认 `.spring()` 导致弹窗、芯片、重排或抽屉回弹抖动 | 统一使用 `VeilMotion`（`extraBounce: 0`）与 `DrawerAxis`（`dampingFraction: 0.98`） |
| **禁止 iOS 26 原生玻璃外再包双重描边** | 在 `UIGlassEffect` / `.glassEffect()` 外叠自定义内框、渐变遮罩或外层亮白线框 | `InputAccessoryBar` 在 `usesNativeGlass == true` 时跳过外层 border/gradient；控件层仅保留单一职责 |
| **禁止使用系统半透灰抽屉背景** | 使用 `.presentationBackground(.ultraThinMaterial)` 导致深色壁纸或亮色画面透出脏灰底 | 统一采用 `NearBlackDrawerGlassUIView`：`.bottom` 近黑底叠加渐隐模糊，`.large` / `.trailing` / `.fullScreenEntry` 强制 `#000000` 纯黑 |
| **禁止全屏入口出现残影或假小白条** | 首次连接进入 `.fullScreenEntry` 时仍见顶部小白条、视频角缩放/圆角或底部透灰边 | `.fullScreenEntry` 下 `showsGrabber = false`、`isPureBlackFullBleed = true`，底图 `opacity = 0`、无圆角/缩放 |
| **禁止非授权布局抖动触发重配遮罩** | 打开/拖动抽屉或弹出/收起软键盘时闪出「正在调整画面…」 | `SessionCanvasViewController` 在抽屉与键盘期（含 `0.45s` 宽限期）屏蔽非旋转类 `applyViewport`；固定分辨率预设下永不触发 |
| **禁止窗口缩略图冗余文案与假白框** | 卡片内出现“无实时预览”文字、“运行中”徽章、外包暗盒内边距或英文报错 | `showsNoLivePreviewLabel = false`、`showsRunningBadge = false`、`cardPadding = 0`；报错统一经 `LaunchFailureFormatter` 转为中文 |
| **禁止交互拖动过程中半途重排窗口行** | 拖拽抽屉经过中间高度时窗口区 `1 ↔ 2` 行来回跳动并留下跨行空隙 | `DrawerSettledRowController` 仅在松手停稳后触发重排，且第 2 行按「列优先 Z 字交替」排布并 `0.18s` 淡入 |
| **禁止横屏抽屉右侧轨出现 `操作` 按钮或自建重复侧轨** | 横屏 App 资源库内另建一套侧轨组件，或右侧轨出现仅属于会话底栏的 Touch Bar `操作` 按钮或常驻 `⌘C / ⌘V` | 常驻右侧轨仅保留 `⊞`、可选 `操作`、`⌨️`、`•••`（零常驻 `⌘C / ⌘V`）；横屏抽屉打开时直接复用最外层 `SessionBottomBarView` 唯一右侧轨（固定槽位锚点零重排），就地将顶部 `⊞` 切换为 `×`、`⌨️` 切换为 `🔍`，可选 `操作` 原地纯透明度淡出并从 HUD 交互热区中剔除隐藏槽，仅保留固定坐标的 `×`、`🔍`、`•••` |
| **禁止竖屏 Control Center 遮挡底部 Dock** | `•••` 弹出面板压住底部 Dock 或横跨全屏且内部退回大文字列表 | 竖屏严格抬升 `barHeight + popoverVerticalSpacing = 62pt`；面板限宽 `<= 300pt`，主视图为 `2×4` 统一图标格 |

---

## 3. 色彩、材质与 Liquid Glass 数值表

### 3.1 会话底色、抽屉与文字层级

| 语义对象 | 色值 / 材质定义 | 透明度 / 规则说明 | 来源文件 |
| :--- | :--- | :--- | :--- |
| **会话主画布 / 全屏纯黑背板** | `#000000`（`Color.black` / `UIColor.black`） | 100% 不透明，`.trailing` 抽屉与 `.fullScreenEntry` 均锁定纯黑 | `SessionContainerView`, `AppLibrarySheetView` |
| **`.bottom` 抽屉近黑玻璃底** | `UIBlurEffect(.systemChromeMaterialDark)` + `UIColor(white: 0.04, alpha: 0.72)` | 随进度 $p \in [0,1]$ 插值：`white = 0.04*(1-p)`，`alpha = 0.72 + 0.28*p`，`blurAlpha = max(0, 1 - p*1.25)`；`.large` 达 `#000000` | `DrawerBottomFullScreenChromeSpec` |
| **`.bottom` 抽屉顶部描边** | `Color.white` | 透明度 `0.16 * max(0, 1 - p * 1.15)`，线宽 `0.85pt`（`.large` 及 `.fullScreenEntry` 为 `0`） | `DrawerBottomFullScreenChromeSpec` |
| **主标题（窗口 / App 名）** | `#EBEBEB`（`UIColor(white: 0.92, alpha: 1.0)`） | 零透明度衰减，保持深底纯正明度 | `AppLibraryWindowCardSpec` |
| **正文 / 次级 / 计数层级** | `#FFFFFF` | 控制中心行文 `0.90`（详情值 `0.94`）；次级标签/断开主机名 `0.60~0.68`；分组计数 `0.48` | `SessionControlCenterPopoverView`, `AppLibrarySheetView` |
| **活跃交互强调色（Accent）** | `rgb(0.42, 0.74, 1.0)`（底栏） / `rgb(0.40, 0.72, 1.0)`（资源库） | 用于激活态边框、选中态图标高亮与聚焦指示 | `SessionBottomBarView`, `AppLibrarySheetView` |
| **断开 / 破坏性操作色** | `rgb(1.0, 0.33, 0.29)`（会话内） / `rgb(224, 79, 51)`（列表页） | 用于控制中心断开行文字图标与连接失败标红 | `SessionControlCenterPopoverView`, `HostListView` |
| **在线 / 连接状态绿** | 文字 `rgb(0.36, 0.90, 0.52)`；列表状态点 `rgb(101, 197, 102)` | 连接信息在线状态胶囊底色同色系 `rgb(0.20, 0.78, 0.38)` @ `0.18` | `SessionControlCenterPopoverView`, `HostListView` |

### 3.2 Liquid Glass 控件与表面材质

| 组件 | iOS 26+ 主材质 | 叠加衬底 / 边框 / 状态色 | 低版本降级（< iOS 26） |
| :--- | :--- | :--- | :--- |
| **竖屏 Dock / 横屏侧轨** | `Glass.regular.interactive()` + `tint: white 0.24 @ 0.50` | 内层先垫 `Color(white: 0.16, opacity: 0.34)` 深炭黑底（`dockCharcoalWash`） | `.regularMaterial` + 同炭黑底 |
| **Control Center 面板** | `Glass.regular` + `tint: white 0.18 @ 0.28` | `2×4` 瓷贴激活=`Color.white` 配 `Color.black` 图标；未激活=`white @ 0.14` 配白图标；禁用 `0.42` | `.regularMaterial` 圆角 `24pt` |
| **Control Center 信息条与分割线** | 复用面板玻璃透光 | 遥测条 `white @ 0.08`；分割线 `white @ 0.10` | 同左 |
| **Touch Bar 悬浮条** | `Glass.regular` + `tint: black @ 0.34` | 按钮 `white @ 0.12`（选中 `0.28`，分段选中 `0.24`），描边 `white @ 0.18`（选中 `0.36`）`0.6pt` | `.regularMaterial` 圆角 `22pt` |
| **键盘扩展快捷键栏** | `UIGlassEffect(.regular)` + `tint: black @ 0.36` | 滚动区 `isInteractive = false`、收起键 `isInteractive = true`；普通芯片透明，按下 `white @ 0.22`，锁存修饰键 `rgb(0.23, 0.55, 0.98) @ 0.88` | `.systemUltraThinMaterialDark` + `1pt` `white @ 0.20` 描边 |
| **窗口缩略图 / 堆叠卡片** | 真实窗口快照或 `#F2F2F2 @ 0.92` 空白占位 | 激活框 `white @ 0.75`（`max(1.4, 2.5px)`）；非激活 `white @ 0.14`（`1px`）；堆叠垫层深度1/2暗化 `black @ 0.28 / 0.48`；`+N` 徽章实色暗胶囊 `rgb(18,20,24) @ 0.86`（禁用滚动区逐卡 `.ultraThinMaterial`） | 同左 |
| **抓手小白条** | 纯色胶囊 | 竖屏 Dock 上方 `white @ 0.60`；抽屉顶部 `white @ 0.42`；胶囊内 `chevron.up` `white @ 0.76` | 同左 |
| **调整画面遮罩** | `UIBlurEffect(.systemUltraThinMaterialDark)` + `white 0.03 @ 0.88` | 图标 `56pt`（`alpha 0.88`，圆角 `13.5pt`），无图首字母框 `white @ 0.10` + `0.75pt` `white @ 0.18` 边框 | 同左 |
| **资源库搜索栏 / Dock / 骨架** | 实体暗色表面 | 竖屏搜索与 `•••` 圆：`rgb(28,30,36) @ 0.94`；横屏搜索：`white @ 0.12`；竖屏 Dock：`white @ 0.08`；横屏 Dock：`white 0.11`；骨架基色 `white @ 0.06`（流光峰值 `0.18`） | 同左 |
| **设备列表 / 设置 Sheet** | iOS 浅色分组表面 | 页底 `rgb(242, 243, 247)`，卡片 `#FFFFFF`；深色页底 `#000000`，卡片 `rgb(28, 28, 32)` | 同左 |
| **首页底部连接 / 锁屏解锁底卡 (`VeilBottomCardShell`)** | 纯色实体表面（随系统浅/深外观） | 浅色模式纯白 `#FFFFFF`（无描边，轻投影 `black @ 0.12`, `r=20, y=8`）；深色模式 `#1C1C1E`（无描边，投影 `black @ 0.32`）；次级胶囊/密码框浅色 `#F2F2F7` / 深色 `#2C2C2E`；竖屏 iPhone 圆角 `42pt`（外距左右 `10pt`、底距 `8pt`，横屏紧凑 `34pt`，iPad `32pt`）；底部取消胶囊主字采用系统蓝 `Color.accentColor` (`50pt`)，禁用半透灰底与外框描边 | 同左 |
| **全桌面缩放复位胶囊 (`viewportZoomResetPill`)** | `Glass.regular.interactive()` + `tint: white 0.24 @ 0.50`（独立于 `GlassEffectContainer`） | 仅本机完整桌面放大态（`> 1.02×`）顶部安全居中显示，高 `32pt`，内衬 `dockCharcoalWash`，无外描边；显示 `1.8×` + `arrow.counterclockwise`，轻点以零过冲弹簧复位回 `1.0×` | `.regularMaterial` 胶囊 |

---

## 4. 尺寸、间距与圆角档位

### 4.1 竖屏会话底栏与抓手（`SessionBottomBarLayout`）

| 参数项 | 数值 | 备注 |
| :--- | :--- | :--- |
| 底栏胶囊高度 / 圆角 | `52pt` / `26pt` | `•••` 圆形按钮直径同步 `52pt`；`操作` 胶囊宽 `84pt` |
| 水平边距 / 元素间距 / 容器间距 | `16pt` / `12pt` / `8pt` | `glassContainerSpacing = 8pt < 12pt`，保证静息状态玻璃胶囊彼此独立不粘连 |
| 左主胶囊内部排版 | 图标 `26×26pt`（圆角 `6.5pt`），左衬 `14pt`，图字距 `9pt` | 标题 `15.5pt Medium`；展开按钮点击热区 `44×52pt`，右衬 `4pt` |
| 底部安全间距 & 视频避让 | 距 Home 条 `12pt`（总底距含 `13pt` 指示器基线 = `25pt`） | 视频画布与底栏间距 `portraitVideoGapAboveBar = 12pt`；Popover 距底栏 `10pt`（抬升 `62pt`） |
| 竖屏 Dock 抓手小白条 | 视觉 `38 × 4.5pt`，底距 `3.5pt`；热区 `136 × 16pt` | 紧贴 Dock 上沿（`.padding(.top, -4)`），支持连续跟手向上拖出抽屉 |

### 4.2 横屏统一右侧轨与灵动岛避让（`LandscapeRailGeometry`）

| 参数项 | 数值 | 备注 |
| :--- | :--- | :--- |
| iPhone 紧凑横屏按钮直径 / 间距 | `44pt` / `10pt` | `< 500pt` 屏高采用 `44pt` 紧凑轨；`>= 500pt`（iPad）保持 `48pt` / `12pt` / 边距 `8pt`；复用 `dockCharcoalWash + systemGlassCircle` 无外描边 |
| 左侧安全侧边区（`landscapeSideReservedWidth`） | `max(64, leadingCutoutInset)`（`64pt`） | 保持 Mac 画布左缘完全干净无悬浮遮挡（`100%` 透传） |
| 右侧栏水平定位与灵动岛避让（`landscapeLeft` / `landscapeRight`） | 岛在左：`edgeMargin = 10pt`，画布预留 `64pt`；岛在右：`edgeMargin = trailingCutoutInset + 4pt`（`66pt` @ `62pt` 岛），画布预留 `trailingCutoutInset + 56pt`（`118pt`） | 岛在右时整条右侧轨位于硬件灵动岛/刘海内侧（`[764..808]` on `874pt`），与静态 `126pt` 岛及双实时活动 `280pt` 展开区零重叠、无需上下分裂 |
| 横屏右侧轨键位与弹出面板 | 会话中由上至下居中排布：`⊞`、`操作`（可选）、`⌨️`、`•••`（零常驻 `⌘C / ⌘V`，总高 `152pt` 无 `操作` / `206pt` 含 `操作`）；抽屉打开时 `×` / `🔍` / `•••` 保持固定槽位坐标不跳动，可选 `操作` 原地纯淡出并从 `PassthroughHUDWindow` 热区剔除（仅保留可见槽） | 面板距右侧轨 `10~12pt`（`popoverTrailingInset = 66pt` 或 `cutout + 58pt`）；`•••` 控制中心与 Touch Bar `操作` 最大高取安全区高度（顶 `12pt` / 底 `max(12, safeAreaBottom)`），超出可竖向滚动 |
| 横屏灵动岛上下快捷槽位（`LandscapeIslandShortcutGeometry`） | 按设备独立配置槽位数量 `2 个`（默认：`岛上方`/`岛下方`，`⌘C` / `⌘V`）或 `4 个`（`岛上方 · 外侧`/`岛上方 · 贴岛`/`岛下方 · 贴岛`/`岛下方 · 外侧`，默认 `⌘Z` / `⌘C` / `⌘V` / `⌘⇥`），任意槽位可设 `none` 隐藏、12 项预设或任意自定义组合快捷键（`CustomMacShortcut`：按 Apple HIG 顺序 **`⌃⌥⇧⌘` + 主按键**，支持 0–4 个修饰键、73 颗常用键及选填名称），且 2↔4 切换保留外侧配置；编辑设备页采用交互式横屏灵动岛示意图（`IslandShortcutDiagramView`，`2 个`/`4 个` 零过冲 `VeilMotion.control` 增减、`40pt` 可点击圆键帽 + `.none` 虚线 `无` + 右侧极简动作短标注与 `>`），点击打开统一编辑器 `IslandShortcutSlotEditorSheet`；因横屏已隐藏状态栏，物理灵动岛稳定居中 `[midY - 63, midY + 63]`（纵向 `126pt`、横向 `37pt`），内侧两颗按钮紧贴岛上下边缘各留 **`10pt`** 呼吸间隙（`topSlotFrame.maxY = midY - 73`，`bottomSlotFrame.minY = midY + 73`，中心通道净空 **`146pt`**），4 槽模式下外侧两颗按钮自内侧向外成对排开且间距 **`8pt`**（`375–440pt` 全机型外边距 `>= 24pt`），横向居中于 cutout 槽中线（`cutout / 2`）与岛三点一线；尺寸：`375pt` → `38×38pt`、`393/402/410pt` → `40×40pt`、`430/440pt` → `42×42pt`；显示**纯快捷键文字键帽**（按字符长度分档字号 + `.monospacedDigit()` + `.lineLimit(1)` + `.minimumScaleFactor(0.62)` + `.allowsTightening(true)`，长组合如 `⌃⌥⇧⌘F12` 永不截断 `...`），禁用形象化 SF Symbol 图标；**连接中长按任意槽位**通过 `NativeIslandShortcutControl`（`UIButton` + `showsMenuAsPrimaryAction = false` + `preferredMenuElementOrder = .fixed`，同步 `isNativeMenuPresented` 至 `PassthroughHUDWindow.hasActivePopover`）贴按钮弹出紧凑原生下拉 `UIMenu`（顶部分区提供已绑定自定义项勾选态与 `自定义快捷键…` / `编辑自定义快捷键…`，下方为 12 项预设单选区），选中预设即换即存、选择自定义入口则在会话上方弹出 `IslandShortcutSlotEditorSheet`（期间完整同步 `hasAnyModalSheet` / `isOverlayPresented` / `isRemoteKeyboardInputBlocked` / `PassthroughHUDWindow.hasActivePopover`，阻止触摸与软/硬键盘透传远端 Mac），轻点零延迟执行 | 仅在 iPhone 横屏且有真实硬件 cutout、非外接屏触控板模式、非抽屉展开态显示；**严禁放入右侧轨 `GlassEffectContainer`**，各自 `.fixedSize()` + `.glassEffectTransition(.identity)`；抽屉打开时仅原地纯淡出并剔除热区 |
| 横屏系统状态栏与 Home 指示条（`SessionSystemChromePolicy`） | 仅远程会话横屏：`hidesStatusBar = true`、`autoHidesHomeIndicator = true`（`SessionContainerView` / `HostListView` 挂载 `.statusBarHidden` + `.persistentSystemOverlays(.hidden)`，同步 `SessionCanvasViewController` 与顶层 `PassthroughHUDHostingController` 的 `prefersStatusBarHidden` / `prefersHomeIndicatorAutoHidden`） | 竖屏会话、配对态与首页保持正常显示状态栏与 Home 指示条；利用 iOS 默认 `UIViewControllerBasedStatusBarAppearance = YES`，不修改 `Config/Info.plist` |

### 4.3 弹出控制面板与键盘扩展栏

| 模块 | 关键尺寸数值 |
| :--- | :--- |
| **Control Center (`ControlCenterLayout`)** | 面板宽 `292pt`（上限 `300pt`，窄屏下限 `248pt`），圆角 `24pt`，内边距 `16pt`，分组间距 `10~12pt`；`2×4` 图标格 `56×56pt`（圆角 `16pt`，图标 `20pt`，横纵间距 `10pt`，首行第 3 格为图标变形「操控方式」切换钮，首行第 4 格「剪贴板」为原生 `Menu`：`复制 (⌘C)` / `粘贴 (⌘V)` / `打开剪贴板…`，不增行数且 `393pt` 横屏一屏完整显示 `<= 360pt`）；遥测条高 `36pt`（圆角 `12pt`）；断开行高 `38pt` |
| **Touch Bar 悬浮条 (`SessionTouchBarPopoverView`)** | 圆角 `22pt`；**竖屏横排**（`HStack`，横竖内边距 `12pt / 10pt`，超宽可横向滚动）；**横屏贴右侧轨单列竖排**（`VStack`，横竖内边距 `10pt / 12pt`，分段组转竖向胶囊 `圆角 18pt` 配 `0.5pt` 横线，限宽 `<= 240pt`，按钮内图标与文字保持横屏正向朝上，超高在安全区内 `ScrollView(.vertical)` 竖向滚动）；单钮高 `>= 36pt`（竖排最小宽 `40pt`）、水平内边距 `11~12pt` |
| **键盘快捷键栏 (`InputAccessoryBarLayout`)** | 总高 `46pt`，玻璃胶囊高 `36pt`、圆角 `18pt`，收起键 `36×36pt`，两簇间距 `8pt`，外边距 `10pt`，滚动内边距 `14pt`，键距 `4pt`，单键最小宽 `34pt`、芯片内边距 `10pt`，边缘渐隐宽 `16pt`（不超过总宽 `12%`），点击热区垂直扩展 `dy: -5pt` |

### 4.4 多任务抽屉几何（`DrawerAxis` / `AppLibraryLayoutSpec` / `WindowStackTileView`）

| 布局场景 | 面板尺寸与圆角 | 窗口区卡片尺寸 | Dock & 全部应用网格 |
| :--- | :--- | :--- | :--- |
| **竖屏 `.bottom`** | `.peek` = `0.45` 屏高（圆角 `28pt`）→ `.large` = 全屏（`0pt` 圆角，有效顶区 `0.93`）；顶抓手容器 `20pt`；底搜索栏 `44pt`（含顶距 `54pt`）+ `10pt` + `44×44pt` `•••` 圆 | 高固定 `94pt`，真实纵横比限制 `[0.58, 2.35]` 并半点对齐（`16:10`=`150.5pt`），圆角 `8pt`（骨架 `12pt`），卡间 `8pt`，组间 `12pt`，双行距 `10pt`，组标题高 `20pt` + `6pt` 间距，单格高 `114pt` | Dock 高 `77pt`、圆角 `20pt`、衬距 `14pt`、最小间距 `11pt`、图标上限 `56pt`（每屏 `6` 个）；全部应用 `4` 列、`60pt` 图标（圆角 `14pt`）、`11pt` 字、横距 `14pt`、行距 `13pt` |
| **横屏 iPhone (`< 1000pt`)** | 左侧露出 `115pt`（`~13.2%`，右岛屏缩为 `96pt`/`~11%`）；引领角 `24pt` 圆角；三栏权重 `35% / 21% / 44%`；抽屉内不另建右侧轨，内容区右侧预留 `>= 72pt`（`edgeMargin + diameter + 16pt`，右岛屏同步避让）给最外层 `SessionBottomBarView` 唯一右侧轨（常规 `48pt` / 分侧 `44pt`） | `1.1:1` 紧凑卡，圆角 `10pt`，按栏宽自适应 | Dock `52pt` 图标 `2` 列；全部应用 `54pt` 图标 `3` 列 |
| **横屏 iPad (`>= 1000pt`)** | 左侧露出 `>= 36pt`（`3.2%`）；三栏权重 `40% / 15% / 45%` | `16:10` 标准卡 `150×94pt`，圆角 `8pt` | Dock `48pt` 图标 `2` 列；全部应用 `44pt` 图标 `6~8` 列；竖屏/分屏 iPad 为 `5~6` 列（`< 760pt` 5 列 / `>= 760pt` 6 列） |
| **窗口堆叠 (`WindowStackTileView`)** | 同组窗口 `N > 3`（即 `>= 4`）将**全部 `N` 个窗口**叠为一张堆叠卡；`<= 3` 直接平铺 | 最多叠 `3` 层预览（前 3 层与展开态共享 `matchedGeometryEffect`）；横向偏移 `min(4.5, max(3.0, w*0.032))`，纵向 `min(3.5, max(2.5, h*0.04))` | 窄卡（`< 74pt`）启用紧凑 `+N` 徽章（字号 `10pt`，最小缩比 `0.76`，单行不折行） |

---

## 5. 动效与按压微交互规范（全数字）

### 5.1 核心缓动与按压反馈（`LiquidGlassStyle`）

| Token | 动画曲线参数 | 适用场景 |
| :--- | :--- | :--- |
| `VeilMotion.micro` | `.smooth(duration: 0.16, extraBounce: 0)` | 按钮按下 / 松手回弹 |
| `VeilMotion.dismiss` | `.smooth(duration: 0.20, extraBounce: 0)` | 退场提速（Popover、Toast、底卡取消与 `.fullScreenEntry` 抽屉关闭，比入场更利落） |
| `VeilMotion.clearButton` | `.smooth(duration: 0.20, extraBounce: 0)` | 搜索框清除按钮（`.scale(0.72) + .opacity`）与行内小图标显隐 |
| `VeilMotion.control` | `.smooth(duration: 0.22, extraBounce: 0)` | 开关切换、分段滑块、图标替换、状态切换 |
| `VeilMotion.panel` | `.smooth(duration: 0.28, extraBounce: 0)` | 悬浮 Popover、控制中心子页、菜单逐级钻入钻出 |
| `VeilMotion.emphasis` | `.smooth(duration: 0.32, extraBounce: 0)` | 浮层卡片、列表/网格模式切换、连接流过渡 |

| 按压样式 (`VeilPressButtonStyle`) | `pressedScale` | `pressedOpacity` | 对应元素 |
| :--- | :--- | :--- | :--- |
| `.veilCard` | `0.975` | `0.96` | 首页设备卡片、大尺寸功能卡 |
| `.veilTile` | `0.965` | `0.92` | 窗口缩略图、App 图标、Control Center `2×4` 瓷贴 |
| `.veilControl` | `0.96` | `0.88` | Dock 胶囊、圆形功能钮、弹窗主要按钮 |
| `.veilRow` | `0.985` | `0.84` | 菜单列表行、连接信息行、设置条目 |
| `.veilCompactIcon` | `0.90` | `0.78` | 极小尺寸关闭 `×` / 搜索清除 / 行内微图标 |

### 5.2 关键转场与证据状态机时序

| 场景 / 控制器 | 精确时序与阈值参数 |
| :--- | :--- |
| **连接与进场转场** | 连接中最小停留 `120ms`、准备就绪最小停留 `60ms`；系统 Zoom 与卡片 Hero 共享元素统一 `.smooth(0.22s, extraBounce: 0)`（Reduce Motion `0.10s`，降级 `scale(0.96) + opacity`；ZooM 缩略图保持固定 `12pt` 圆角不逐帧改写；会话退场按卡片坐标非对称缩回）；首帧图像桥接层待显示层就绪延迟 `120ms` 后 `0.16s` 零过冲淡出 |
| **抽屉展开与拖动手势 (`DrawerAxis`)** | UIKit 弹簧 `UIViewPropertyAnimator(duration: 0, timingParameters:)` 显式 `duration: 0` + 注入归一化 `initialVelocity`（`response = 0.34s`, `dampingFraction = 0.98`）；SwiftUI `0.32s extraBounce: 0`；`.trailing`/`.bottom`/外部 Dock 统一连续速度投影 `projected = current + (v/1000)*d/(1-d)`（`d = 0.995`）与苹果渐进橡皮筋 `0.55`；`.bottom` 保持满高 `largeH` 仅靠 GPU `transform.ty` 移动（仅停稳档位变更调安全留白，绝不逐帧 `frame`/HUD `AnyView` 重建）；背景视频使用同参数 `CASpringAnimation`、固定目标圆角（`18/20pt`）并在全遮挡时隐去底层 |
| **窗口区停稳重排与重叠 Stagger** | `DrawerSettledRowController` 仅在手势结束、提交档位匹配且速度 `< 25 pt/s`、位置偏差 `<= 2.0pt` 持续 `80ms` 后触发 `1 ↔ 2` 行切换（`0.30s` 零过冲）；抽屉开屏、堆叠展开与第 2 行显现启用 `WindowCardStaggerSpec` `35ms` 重叠 stagger（封顶 `<= 240ms`，零过冲 `0.28s`，跟手拖拽期跳过延迟波次） |
| **骨架屏加载 (`DrawerSkeletonVisualSpec`)** | 线性斜向扫光 `1.2s`（`locations: -0.3 -> 1.3`）；Reduce Motion 下 `0.6s` 透明度脉冲（`0.06 <-> 0.10`）；最短展示 `300ms`，超时兜底 `3s`，内容替换 `0.30s` `easeInOut` 交叉淡入 |
| **重配 / 切窗遮罩 (`MaskDismissalEvidenceMachine`)** | 遮罩 `0.12s` 淡入，`0.18s` 淡出；最短展示 `300ms`；分辨率重配需连续 `>= 2` 帧匹配目标尺寸（`±2px`，帧间隔 `<= 200ms`）+ `120ms` 稳定窗（看门狗 `1.5s`）。打开/切窗阶段 `windowLaunch(hostConfirmed: false)` 严格忽略未确认前旧帧与 `windowSettled`，屏蔽 `.controller`/`.launcher` 抢跑确认与旧活动窗口 ID 回退；收到 `.launched` 后冲刷视频并记录 `onFlushForWindowSwitch` 屏障 `videoEpoch`、重置尺寸基线并请求关键帧，需新代际帧 + `160ms` 稳定窗（或匹配 `windowSettled` + `60ms` 绘帧等待）才撤罩，确认后看门狗 `2.5s`，画布切窗最长安全上限 `16.0s` |
| **键盘避让、Popover 与 Toast** | 光标/输入框底部距键盘快捷键栏顶沿保留 `18pt` 呼吸间距，焦点位移零过冲 `0.22s` 弹簧（系统键盘通知保留系统曲线；锁屏与连接底卡使用 GPU `.offset(y:)` 避让）；Mode/异常 Toast `2.2s` 后以 `VeilMotion.dismiss`（`0.20s`）退场；菜单栏 Popover 下拉支持 1:1 跟手位移、橡皮筋与速度投影回弹/关闭；全局触感通过 `HapticFeedback.shared` 分档预热；动作 HUD 延迟 `1.5s` 出现慢速提示、`3s` 超时 |

---

## 6. 核心页面与手势交互约定

1. **连接与初次进入**：
   - 连接建立后优先以 `.fullScreenEntry` 纯黑全屏姿态直达 App 资源库视图，隐藏底层空白视频及抓手小白条，避免刚连上先闪黑屏再弹抽屉的双重跳变。
   - `AutoOpenDrawerGate` 按 `connectionEpoch` 严格去重，用户手动收起后同连接周期内不再自动强弹。
2. **会话底栏、Popover 互斥与连续上滑手势**：
   - `SessionHUDOverlayWindowController` 承载穿透型透明窗口悬浮层（仅交互矩形接收触摸，其余透传 Mac 画布）。
   - 竖屏 Dock 胶囊与下方 `38×4.5pt` 小白条均挂载单指向上 `UIPanGestureRecognizer`，起手即平滑跟手拉起 `.bottom` 抽屉并同步渐变隐去 Dock。
   - `menuBar`、`touchBar`、`controlCenter` 与抽屉严格互斥；点击画布空白处或弹出抽屉/软键盘时自动收起激活 Popover。
3. **多任务抽屉窗口区**：
   - 分组排序规则：多窗口应用组绝对优先（按窗口数量降序，如 `访达 21`、`QQ 3`），其后依次为当前活跃会话所属应用组与其余最近使用窗口。
   - 当分组内窗口 `N > 3`（即 `>= 4`）时将该应用全部 `N` 个窗口折叠为单一叠层卡片 + `+N` 徽章（不产生多行错位）；单行 ↔ 双行采用列优先 Z 字交替索引，保证收起时保留前排高频窗口，并在展开/收起与多行重排时通过 `WindowStackTileView` / `WindowThumbnailTileView` 共享 `matchedGeometryEffect`。
   - 支持长按 Dock 应用图标按需拉取 Mac 原生 Dock 菜单（`2s` 超时），关闭窗口时发送 `.closeWindow` 并在未及时回包时启动 `closeVerification` 复核 `fetchLauncher`，防止卡片假死或计数残留。
4. **控制中心、Touch Bar 轴线与横屏统一右侧栏复用**：
   - 竖屏/横屏统一使用 `SessionControlCenterPopoverView`，保持 `4 列 × 2 行` 均等图标瓷贴（第 1 行第 3 格为单颗图标变形「操控方式」切换钮：`cursorarrow` 触摸屏 / `rectangle.and.hand.point.up.left.fill` 触控板高亮，同步映射切换 Toast 图标；第 1 行第 4 格「剪贴板」为原生 `Menu`，提供按需 `复制 (⌘C)` / `粘贴 (⌘V)` / `打开剪贴板…`，不增加额外行数以保证 `393pt` 横屏一屏完整显示）、合并路线状态圆点与实时遥测的紧凑性能条（内含「显示形态」菜单切换单窗口 / 完整桌面）、单行「远程时静音 Mac」开关条、第 4 行同高（`36pt`）共享的「完整桌面」切换胶囊 +「截屏」胶囊（外接屏输出中或宿主不支持完整桌面时回退为全宽「截屏分享」行）与带主机名的断开行（移除音频编码/传输模式等工程级平铺选择器，对应调优收口至设置页「高级」子页），在 `GlassEffectContainer(spacing: 8)` 内与 `•••` 按钮通过 `glassEffectID` (`controlCenterMorph`) 实现单物体形态变形；点击信息瓷贴平滑横移钻入连接详情页（含「显示形态」字段）；原生应用菜单栏保持系统 `UIMenu` 列表不变。
   - **本机完整桌面与横屏自适应**：未外接显示器时支持本机屏幕在「单窗口 ↔ 完整桌面」间切换，采用方向无关的横向目标像素尺寸（iPhone 长边封顶 `2560px` / iPad `3840px`，偶数取整）；竖屏完整桌面强制 `.aspectFit` 完整呈现无水平裁切，横屏旋转后支持全画布自适应、触摸/触控板手势、灵动岛快捷槽位与右侧竖直轨，且不污染切回单窗口时的视口基线；自动重连期间保留本机完整桌面偏好，显式断开时重置为单窗口；若期间接入/拔出外接显示器，同步协议在模式不变但目标尺寸改变时亦重发 `.setDesktopMode`（已通过 TLA+/TLC SM1 模型验证）。**缩放按模式自动分流**：单窗口保留原生 macOS `.magnify`；本机完整桌面（非外接屏）双指捏合驱动 `1.0×–4.0×` 本地视口缩放与实时中点平移（`<= 1.04×` 松手零过冲吸附回 `1.0×`），放大态下触摸模式支持双指平移、触控板模式保留双指远端滚动并在指针进入可视边 `14%` 死区带时平滑自动跟随（期间屏蔽双指旋转与 Smart Zoom），顶部安全居中按需显示复位胶囊 `viewportZoomResetPill`，并在切回单窗口、外接屏切换、旋转/视口重建或断连重连时自动复位。
   - **Touch Bar `操作` 面板轴线跟随工具栏方向**：竖屏工具栏在底部横排，故 Touch Bar 向上弹出为水平单行 `HStack`；横屏工具栏在右侧竖排，故 Touch Bar 贴着最外层右侧轨（`操作` 按钮左侧 `10~12pt`）向竖直方向展开为**单列竖排 `VStack`**（`axis == .vertical`），使整体布局直观对应“底栏+Touch Bar 随手机旋转 90° 停在同一物理边缘”，同时单个按钮内部的图标、色点、滑块与文字保持横屏正向朝上可读（不旋转 90°），项数超出安全区可视高度时启用 `ScrollView(.vertical)` 竖向滚动，并通过 `"touchBarMorph"` + `VeilMotion.panel` 从 `操作` 按钮平滑液态玻璃变形展开。
   - **横屏最外层统一右侧栏复用与灵动岛上下快捷槽位**：横屏统一右侧垂直控制轨保持极简按钮组（`⊞` / 可选 `操作` / `⌨️` / `•••`，总高 `152pt` 无 `操作` / `206pt` 含 `操作`）；当灵动岛位于右侧（`landscapeLeft`）时，整条右侧轨按 `edgeMargin = cutout + 4pt` 水平移至硬件刘海/灵动岛内侧安全区，确保与灵动岛及右侧上下快捷槽位水平正交零重叠。此外，iPhone 横屏且检测到真实硬件 cutout（`leadingCutout > 0 || trailingCutout > 0`）、非外接屏触控板模式、非抽屉展开态时，因横屏隐藏状态栏，按每台 Mac 配置的 `2 个`（默认 `⌘C` / `⌘V`）或 `4 个`（默认 `⌘Z` / `⌘C` / `⌘V` / `⌘⇥`，2↔4 切换保留外侧配置）圆形 Liquid Glass 快捷按钮紧贴 `126pt` 物理灵动岛（`[midY - 63, midY + 63]`）上下边缘各留 `10pt` 呼吸间隙（中心通道 `146pt`；4 槽外侧按钮与内侧保持 `8pt` 间距且全机型外边距 `>= 24pt`，横向居中于 hardware cutout 中线与岛三点一线；尺寸 `375pt` `38×38pt`、`393/402/410pt` `40×40pt`、`430/440pt` `42×42pt`），以圆角等宽数字快捷键文字键帽替代全部形象化 SF Symbol 图标（支持 12 项预设及任意 `CustomMacShortcut` 自定义组合，`⌃⌥⇧⌘` 顺序、字符长度分档字号、`minimumScaleFactor(0.62)` 零截断；编辑设备页采用 `IslandShortcutDiagramView` 交互示意图点击槽位打开 `IslandShortcutSlotEditorSheet`）；**连接中轻点零延迟执行、长按通过 `NativeIslandShortcutControl`（`UIButton` + `showsMenuAsPrimaryAction = false` + `preferredMenuElementOrder = .fixed`）贴按钮弹出紧凑原生下拉 `UIMenu`（同步 `isNativeMenuPresented` 至 `PassthroughHUDWindow.hasActivePopover`，顶部分区展示自定义项勾选态与 `自定义快捷键…`/`编辑自定义快捷键…`，下方为 12 项预设；选择自定义入口弹出 `IslandShortcutSlotEditorSheet` 并启用 `isOverlayPresented` / `isRemoteKeyboardInputBlocked` / `hasAnyModalSheet` 全链路隔离防止输入透传远端 Mac；选中即更新键帽与点击行为、按 `hostKey` 持久化并给轻触觉反馈，选中 `none` 后立即隐藏并清理菜单状态）**；各快捷按钮**严格置于右侧轨 `GlassEffectContainer` 之外**，各自 `.fixedSize()` + `.glassEffectTransition(.identity)`，抽屉打开时仅原地纯淡出并从 `PassthroughHUDWindow` 热区剔除；外接屏实体触控板模式 `ExternalDisplayTrackpadDeckView` 继续保留专有底部快捷条。打开 `.trailing` App 资源库抽屉时，外层 `SessionBottomBarView`（位于抽屉之上的穿透 HUD 窗口）保持常驻且不重绘第二套侧轨，各槽位保持确定性固定坐标（不做 `VStack` 居中重排位移），原位切换图标/显隐（顶部 `⊞` → `×` 并禁用长按菜单、可选 `操作` 原地纯透明度淡出 `VeilMotion.dismiss` 并停止命中检测、中位 `⌨️` → `🔍` 联动抽屉搜索栏聚焦/收起、底部 `•••` 继续经 `"controlCenterMorph"` 在抽屉上方展开控制中心）。
5. **键盘、画中画（PiP）与异常自愈**：
   - 键盘扩展栏（`InputAccessoryBar`）在 iOS 26+ 使用独立非交互滚动玻璃簇与交互式收起圆钮，两侧动态按可滚动状态显示 `16pt` 透明渐隐遮罩；修饰键支持单点锁存并在下次输入或收起键盘后自动释放。收起软键盘同步发送 `.leaveTextInput`，保证再次点击同一 Mac 输入框能重新唤醒键盘。
   - 画中画（`SessionPictureInPictureController`）直接复用现有 `AVSampleBufferDisplayLayer`，仅记录系统请求尺寸而不向 Mac 发送分辨率重配，不暴露无效进度条（`requiresLinearPlayback = true`），并在切回前台时通过重试看门狗确保不卡死在 `isStopping`。
   - 当打开已关闭窗口触发 `.launchFailed` 时，客户端自动从本地窗口缓存与缩略图缓存中剔除该失效窗口、回滚高亮目标、取消转场遮罩并立即 `fetchLauncher()` 同步最新列表，消除幽灵窗口卡片。
6. **项目级 Liquid Glass Morphing 统一约定**：
   - **分层导航与 Sheet 形态（按钮位置 × 页面重量）**：
     - 首页采用原生 `NavigationStack`（`.navigationTitle("Veil")` + `.navigationBarTitleDisplayMode(.large)` + `.containerBackground(VeilSurface.pageBackground, for: .navigation)`），连接遮罩与 `SessionContainerView` 置于 `NavigationStack` 外部上方保证全屏覆盖；右上角 `设置` 直接对 `ToolbarItem(placement: .topBarTrailing)` 应用 `.matchedTransitionSource(id:in:)`，紧凑宽度下以 `.large` 全幅展开；`.sheet(item:)` 挂载在 `NavigationStack` 内层确保过渡源同上下文。
     - 首页底栏迁至 iOS 26 原生 `.searchable(text: $searchText, prompt: "搜索设备")`（`.searchToolbarBehavior(.automatic)`）+ `.toolbar` `.bottomBar` 对称三段排布：左侧 `ToolbarItem(placement: .bottomBar)`（网格/列表视图切换）+ `ToolbarSpacer(.fixed, placement: .bottomBar)` + 中间 `DefaultToolbarItem(kind: .search, placement: .bottomBar)` + `ToolbarSpacer(.fixed, placement: .bottomBar)` + 右侧 `ToolbarItem(placement: .bottomBar)`（`+` 添加设备，直接挂载 `.matchedTransitionSource(id:in:)`，与右上角 `设置` 完全同构），左/中/右三枚中性液态玻璃体彼此独立不黏连，搜索展开/收起与键盘贴合由系统原生驱动（遮罩或会话呈现期通过 `.toolbarVisibility(.hidden, for: .bottomBar)` 隐藏）。
     - 首页底部 `+`、附近未配对横幅「配对」、主机卡片（配对与编辑）以及剪贴板「识别屏幕文字」→ 屏幕文字结果页均搭配 `.navigationTransition(.zoom(sourceID:in:))`；主机卡 ↔ 连接/锁屏底卡 ↔ 全屏会话通过 `matchedGeometryEffect`（卡片底面、缩略图/头像、主机名）与卡内状态/操作锚点串联完整连续几何动画（严禁同帧存在两个相同 `id` 且 `isSource: true`）；部分高度初始 detent 浮动液态玻璃 Sheet（`AddHostSheetView` 为 `[.fraction(0.76), .large]`，`PairingSheetView` 为 `[.fraction(0.68), .large]`，`ClipboardSheetView` / `SessionDiagnosticsSheet` 为 `[.medium, .large]`）使用透明画布（`veilLiquidGlassSheetCanvas` + `VeilSurface.sheetCardBackground`），而内容密集的分组表单 Sheet（`SettingsSheetView`、`HostEditSheetView` 与其「设置/修改密码」子 Sheet）统一采用**不透明分组画布**（`veilSolidGroupedSheetCanvas` + `VeilSurface.groupedSheetCardBackground` + `veilCrispSheetScrollView`），确保从半屏拖至全屏 `.large` 过程中浅/深色卡片圆角、底色与层次 100% 稳定一致不塌陷。**`.presentationDetents`（`veilLiquidGlassSheetDetents`）、`.presentationDragIndicator` 与 `RegularFittedPresentation` 必须置于 `.sheet` 闭包根部、与 `.navigationTransition(.zoom(sourceID:in:))` 同级**，严禁写在子视图内部导致 iOS 26 读取不到或二次覆写 detent 而退化成普通底部上滑；同时严禁在触发源与 `.sheet` 之间插入 `AnyView` 或覆盖自定义 `.presentationBackground(...)`，且触发源需始终保留在视图树中以保证下拉收起回缩准确。
   - **会话内跨窗口影子锚点**：从独立 `SessionHUDOverlayWindowController` 窗口触发的会话 Sheet（剪贴板、调试信息、设置），通过 `SessionBottomBarView.onMoreButtonRectChanged` 实时追踪竖屏 Dock 与横屏右侧轨 `•••` 槽位全局坐标（未上报时按 `SessionBottomBarLayout` 几何兜底），并在 `SessionContainerView` 主窗口全屏层（`.ignoresSafeArea()`）常驻透明影子源点挂载 `.matchedTransitionSource`，使 3 个 Sheet 均以 `.navigationTransition(.zoom(sourceID:in:))` 从 `•••` 原位长出并精准缩回。
   - **全项目 Sheet 顶栏图标化**：自建 Sheet 顶栏操作钮统一收口为 `36×36pt` 圆形图标液态玻璃钮（`xmark` / `checkmark` / `chevron.left` + `.systemGlassCircle(interactive:)` + `.buttonStyle(.veilCompactIcon)`；`HostEditSheetView` 主保存钮在可保存时使用 `Color.accentColor` 交互玻璃圆钮），系统导航栏 Sheet（剪贴板 / 调试信息）使用轻量 `xmark` / `checkmark` 系统图标 `ToolbarItem`。
   - **弹出同层级悬浮面板的液态玻璃按钮**（会话内 `•••` 控制中心、竖屏 `.large` 抽屉底栏 `•••`、`.operation` / `操作` Touch Bar、菜单栏 Popover）：必须在同一 `SystemGlassContainer` 内通过隔离的唯一 `glassEffectID`（`"controlCenterMorph"` / `"drawerControlCenterMorph"` / `"touchBarMorph"` / `"menuBarMorph"`）+ `.systemGlassMorph(id:in:fallbackTransitionAnchor:)` 实现单物体液态玻璃形变，展开使用 `VeilMotion.panel`（`0.28s` 零过冲）、收起使用 `VeilMotion.dismiss`（`0.20s` 零过冲），低版本降级从对应按钮方位 `fallbackTransitionAnchor` 缩放；控制中心根页 ↔ 连接信息子页共享外框、遥测条与导航锚点；展开态在原位保留同尺寸 `Color.clear` 占位防止邻钮抖动，且同一时刻不得存在两个相同 `glassEffectID` 的视图。

7. **首页底部连接 / 锁屏解锁底卡与面容 ID 解锁**：
   - 连接已锁屏 Mac 时，不提前进入 `SessionContainerView` 全屏抽屉；`ConnectionTransitionController` 在 `preparing` 阶段检测到 `session.lockedUser != nil` 后自动切换为 `unlocking` 阶段，直接在首页底部连接卡片（`VeilBottomCardShell`）内复用 `LockScreenUnlockCardContent` 完成密码或面容 ID 解锁；解锁成功并收到 `.screenUnlocked` 后直接执行 `0.22s` Zoom 转场以 `.fullScreenEntry` 纯黑全屏姿态进入 `SessionContainerView`，同时在后台同步预加载 `fetchLauncher()` 并通过骨架屏平滑过渡，避免二次停留阻塞。
   - 会话期间如 Mac 再次锁屏，`SessionContainerView` 仍通过同一 `VeilBottomCardShell` + `LockScreenUnlockCardContent` 兜底（自动隐藏底栏 HUD 与资源库抽屉，并延迟 `fetchLauncher` 与 `sessionReadyCatchUp` 至收到 `.screenUnlocked` 后恢复）。
   - 卡片采用实色表面（浅色 `#FFFFFF` / 深色 `#1C1C1E`，无外描边）与 `#F2F2F7` / `#2C2C2E` 次级胶囊（`50pt` 系统蓝文字取消钮、圆角 `42pt` 贴合屏角）；`KeyboardHeightObserver` 使用零过冲 `.snappy(..., extraBounce: 0)` 实时追踪软键盘高度并保持卡片下沿距键盘顶沿 `10pt`（收起时外底距 `8pt` / 内底距 `20pt`）；`SessionCanvasViewController` 在 `isScreenLocked == true` 期间屏蔽键盘通知，避免锁屏输入触发 `leaveTextInput()`。
   - 卡片配色在首页与强制暗色的 `SessionContainerView` 内均通过 `SystemColorSchemeObserverView` 直接读取 `UIWindowScene` 真实浅/深外观。
   - 凭据生命周期：已保存登录密码（`HostPasswordStore` 以 `.userPresence` 访问控制写入 Keychain，支持面容 ID / 触控 ID 优先弹出并兼容设备密码兜底）在进入解锁态并稳定 `60ms` 后自动触发一次面容 ID / 触控 ID 解锁（同周期仅自动触发一次，未开启或取消时自动聚焦密码输入框）；手动解锁仅在收到 `.screenUnlocked` 后清理输入框并按开关写入 Keychain；通过保存的面容凭据解锁遇 `.wrongPassword` 时自动清除失效凭据并保留提示重新输入。
   - **全 App 确认 / 错误 / 重连提示底卡统一**：断线自动重连（`ReconnectingBottomCardContent`）、启动应用失败、灵动岛断开确认、移除主机、清除已保存密码及重启 Mac 宿主等模态提示，全部收口为与连接/锁屏卡一致的 `VeilBottomCardModalOverlay` + `VeilBottomCardShell` 底部锚定卡片（实色 `#FFFFFF` / `#1C1C1E`、零外描边、圆角 `42/34/32pt`、Sheet 内嵌模式 `<= 32pt`、零过冲滑入/淡出、横屏紧凑并排动作钮、全链路计入 `hasAnyModalSheet` / `blocksBackgroundInput` 隔离 HUD 与远端输入），不再使用居中弹窗或系统居中 Alert。

---

## 7. 交付前自检清单

- [ ] **零过冲确认**：所有新增或修改动画均使用 `VeilMotion` 或 `extraBounce: 0` / `dampingFraction >= 0.98`，无默认弹性回弹。
- [ ] **双层框检查**：iOS 26 原生 `glassEffect` / `UIGlassEffect` 控件外部未额外叠加 `overlay(stroke)` 或内渐暗边框。
- [ ] **纯黑全屏边界**：`.trailing` 抽屉、`.large` 档位与 `.fullScreenEntry` 背景均为 `#000000`，无透灰条及残余抓手小白条。
- [ ] **安全避让与面板轴线**：竖屏 Popover（`controlCenter` 等）底边距屏幕下沿至少抬升 `barHeight + 10pt`，不压住底栏；横屏左下角无悬浮遮挡，统一右侧轨（iPhone `44pt` / iPad `48pt`，仅 `⊞` / 可选 `操作` / `⌨️` / `•••`，抽屉开关期保持固定槽位锚点与纯淡入淡出、无拉伸重叠、隐藏 `操作` 槽透传抽屉点击）在会话与抽屉态均完全位于画布与灵动岛之间（`edgeMargin = cutout + 4pt` when trailing cutout > 0），灵动岛上下快捷槽位（按设备支持 `2 个` / `4 个` 槽位，2↔4 切换保留外侧配置）独立于右侧轨 `GlassEffectContainer` 之外，在 `375pt–440pt` 全机型紧贴 `126pt` 物理灵动岛上下各留 `10pt` 间隙（中心通道 `146pt`，4 槽外侧间距 `8pt`、外边距 `>= 24pt`，横向居中于 cutout 中线，尺寸 `38/40/42pt`），统一使用快捷键文字键帽且零形象化图标（支持 12 项预设与 `CustomMacShortcut` 0–4 修饰键 `⌃⌥⇧⌘` 自定义组合，字符长度分档字号 + `minimumScaleFactor(0.62)` 永不截断），编辑设备页通过 `IslandShortcutDiagramView` 交互示意图与 `IslandShortcutSlotEditorSheet` 配置，轻点零延迟执行、长按弹出原生下拉 `UIMenu`（含 `自定义快捷键…` / `编辑自定义快捷键…` 与 12 项预设）即时替换或弹出编辑器并按 `hostKey` 保存（不破坏单层 `.systemGlassCircle`、同步 `PassthroughHUDWindow.hasActivePopover`，且编辑器弹出期间通过 `isOverlayPresented` / `isRemoteKeyboardInputBlocked` 完全隔离软/硬件键盘与触摸输入；`.none` 槽与抽屉态零热区、外接屏触控板与 iPad 隐藏）；Touch Bar `操作` 竖屏横排、横屏贴右侧轨单列竖排（内容正向朝上、不压右轨、安全区内不裁切）；`⌘C / ⌘V` 可通过键盘工具栏、控制中心「剪贴板」菜单及可选灵动岛槽位按需触发，控制中心在 `393pt` 横屏一屏完整显示，且 `HostEditSheetView` 半屏 ↔ 全屏拖动时分组卡片底色稳定清晰。
- [ ] **状态互斥与透传**：`HUD` 窗口空白区域可透传手势至 Mac 画布，Popover、软键盘与抽屉切换互斥无重叠遮挡。
- [ ] **防闪遮罩校验**：抽屉拖拽、键盘弹出/收起与固定分辨率预设下，未误触发 `reconfiguring` 或「正在调整画面…」遮罩。
- [ ] **中文语义与自愈**：所有异常/空状态文案为清晰中文（无英文占位或调试词），窗口操作失败后能自愈刷新列表且不残留失效状态。
