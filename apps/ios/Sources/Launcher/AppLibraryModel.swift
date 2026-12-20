import CoreGraphics
import Foundation
import PinnaceProtocol

/// Normalized app entry displayed in the App Library grid.
public struct AppLibraryItem: Identifiable, Hashable, Sendable {
  public let path: String
  public let name: String
  public let fileName: String
  public let isDockPinned: Bool
  public let isRunning: Bool
  public let badge: String?
  public let windowCount: Int

  public var id: String { path }

  public init(
    path: String,
    name: String,
    fileName: String,
    isDockPinned: Bool,
    isRunning: Bool,
    badge: String?,
    windowCount: Int
  ) {
    self.path = path
    self.name = name
    self.fileName = fileName
    self.isDockPinned = isDockPinned
    self.isRunning = isRunning
    self.badge = badge
    self.windowCount = windowCount
  }
}

/// Normalized running Mac window entry shown in the App Library top switcher strip.
public struct RunningWindowItem: Identifiable, Hashable, Sendable {
  public let window: LauncherWindow
  public let isActiveOnSession: Bool

  public var id: UInt32 { window.id }

  public var displayTitle: String {
    let trimmed = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? window.appName : trimmed
  }

  public init(window: LauncherWindow, isActiveOnSession: Bool) {
    self.window = window
    self.isActiveOnSession = isActiveOnSession
  }
}

/// Grouped windows belonging to the same Mac app (`窗口` section in App Library).
public struct AppWindowGroup: Identifiable, Equatable, Sendable {
  public let id: String
  public let appName: String
  public let appPath: String?
  public let windows: [RunningWindowItem]

  public var windowCount: Int { windows.count }
  public var hasActiveWindow: Bool { windows.contains(where: \.isActiveOnSession) }

  public var headerTitle: String {
    windowCount > 1 ? "\(appName) \(windowCount)" : appName
  }

  public init(id: String, appName: String, appPath: String?, windows: [RunningWindowItem]) {
    self.id = id
    self.appName = appName
    self.appPath = appPath
    self.windows = windows
  }
}

/// Deduplicated, prioritized catalog built from host `LauncherContents`.
public struct AppLibraryCatalog: Equatable, Sendable {
  public let runningWindows: [RunningWindowItem]
  public let dockApps: [DockApp]
  public let allApps: [AppLibraryItem]
  public let apps: [AppLibraryItem]
  public let notice: String?

  private let windowTitlesByPath: [String: [String]]
  private let fileNameByPath: [String: String]

  public var totalAppCount: Int { apps.count }
  public var runningAppCount: Int { apps.filter(\.isRunning).count }

  public static func runningSummaryText(appCount: Int, windowCount: Int) -> String {
    "运行中 · \(appCount) 个 App / \(windowCount) 个窗口"
  }

  public static func runningFilterCapsuleText(runningAppCount: Int) -> String {
    runningAppCount > 0 ? "仅看运行中 \(runningAppCount)" : "仅看运行中"
  }

  private init(
    runningWindows: [RunningWindowItem],
    dockApps: [DockApp],
    allApps: [AppLibraryItem],
    apps: [AppLibraryItem],
    notice: String?,
    windowTitlesByPath: [String: [String]],
    fileNameByPath: [String: String]
  ) {
    self.runningWindows = runningWindows
    self.dockApps = dockApps
    self.allApps = allApps
    self.apps = apps
    self.notice = notice
    self.windowTitlesByPath = windowTitlesByPath
    self.fileNameByPath = fileNameByPath
  }

  public static let empty = AppLibraryCatalog(
    runningWindows: [],
    dockApps: [],
    allApps: [],
    apps: [],
    notice: nil,
    windowTitlesByPath: [:],
    fileNameByPath: [:]
  )

  /// Builds a catalog from host launcher payloads, preserving Dock order and alphabetical all-apps order.
  public static func build(
    from contents: LauncherContents?,
    activeWindowID: UInt32? = nil,
    activeAppPath: String? = nil,
    showsWindow: Bool = false
  ) -> AppLibraryCatalog {
    guard let contents else { return .empty }

    var windowTitlesByPath: [String: [String]] = [:]
    for win in contents.windows {
      if let path = win.appPath, !path.isEmpty {
        let title = win.title.trimmingCharacters(in: .whitespacesAndNewlines)
        windowTitlesByPath[path, default: []].append(title.isEmpty ? win.appName : title)
      }
    }

    let resolvedActiveID: UInt32? = {
      if let activeWindowID, contents.windows.contains(where: { $0.id == activeWindowID }) {
        return activeWindowID
      }
      if showsWindow, let activeAppPath,
         let match = contents.windows.first(where: { $0.appPath == activeAppPath })
      {
        return match.id
      }
      if showsWindow {
        return contents.windows.first?.id
      }
      return nil
    }()

    var mappedWindows = contents.windows.map { win in
      RunningWindowItem(window: win, isActiveOnSession: win.id == resolvedActiveID)
    }
    if let activeIndex = mappedWindows.firstIndex(where: \.isActiveOnSession), activeIndex > 0 {
      let activeItem = mappedWindows.remove(at: activeIndex)
      mappedWindows.insert(activeItem, at: 0)
    }

    let runningPaths = Set(contents.windows.compactMap(\.appPath))
      .union(contents.dock.filter(\.isRunning).map(\.path))

    let catalogAppsByPath = Dictionary(
      contents.apps.map { ($0.path, $0) },
      uniquingKeysWith: { first, _ in first }
    )

    var fileNameByPath: [String: String] = [:]
    var seenPaths = Set<String>()
    var orderedApps: [AppLibraryItem] = []
    orderedApps.reserveCapacity(contents.dock.count + contents.apps.count)

    for dockApp in contents.dock {
      guard seenPaths.insert(dockApp.path).inserted else { continue }
      let catalogApp = catalogAppsByPath[dockApp.path]
      let resolvedFileName = catalogApp?.fileName ?? bundleBaseName(forPath: dockApp.path)
      let resolvedName = dockApp.name.isEmpty ? (catalogApp?.name ?? resolvedFileName) : dockApp.name
      let winCount = windowTitlesByPath[dockApp.path]?.count ?? 0
      let running = runningPaths.contains(dockApp.path) || dockApp.isRunning || winCount > 0
      fileNameByPath[dockApp.path] = resolvedFileName
      orderedApps.append(
        AppLibraryItem(
          path: dockApp.path,
          name: resolvedName,
          fileName: resolvedFileName,
          isDockPinned: true,
          isRunning: running,
          badge: dockApp.badge,
          windowCount: winCount
        )
      )
    }

    let sortedCatalogApps = contents.apps.sorted {
      $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
    for app in sortedCatalogApps {
      guard seenPaths.insert(app.path).inserted else { continue }
      let resolvedFileName = app.fileName.isEmpty ? bundleBaseName(forPath: app.path) : app.fileName
      let winCount = windowTitlesByPath[app.path]?.count ?? 0
      let running = runningPaths.contains(app.path) || winCount > 0
      fileNameByPath[app.path] = resolvedFileName
      orderedApps.append(
        AppLibraryItem(
          path: app.path,
          name: app.name,
          fileName: resolvedFileName,
          isDockPinned: false,
          isRunning: running,
          badge: nil,
          windowCount: winCount
        )
      )
    }

    let sortedAllApps = orderedApps.sorted {
      $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }

    return AppLibraryCatalog(
      runningWindows: mappedWindows,
      dockApps: contents.dock,
      allApps: sortedAllApps,
      apps: orderedApps,
      notice: contents.notice,
      windowTitlesByPath: windowTitlesByPath,
      fileNameByPath: fileNameByPath
    )
  }

  /// Filters apps by running state and case/diacritic-insensitive query across localized name, bundle fileName, and window titles.
  public func filteredApps(query: String, runningOnly: Bool) -> [AppLibraryItem] {
    filter(items: apps, query: query, runningOnly: runningOnly)
  }

  /// Alphabetically sorted apps for the `全部应用` grid section.
  public func filteredAllApps(query: String, runningOnly: Bool) -> [AppLibraryItem] {
    filter(items: allApps, query: query, runningOnly: runningOnly)
  }

  /// Filters Dock apps in Dock order by localized name, bundle fileName, or open window titles.
  public func filteredDockApps(query: String) -> [DockApp] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return dockApps }
    return dockApps.filter { dock in
      if matchesQuery(dock.name, query: trimmed) {
        return true
      }
      if let fileName = fileNameByPath[dock.path], matchesQuery(fileName, query: trimmed) {
        return true
      }
      if matchesQuery(Self.bundleBaseName(forPath: dock.path), query: trimmed) {
        return true
      }
      if let titles = windowTitlesByPath[dock.path],
         titles.contains(where: { matchesQuery($0, query: trimmed) })
      {
        return true
      }
      return false
    }
  }

  /// Groups filtered windows by owning app, ordering multi-window apps first (by descending window count,
  /// e.g. `访达 21`, `QQ 3`, `音乐 2`), then active session app and front-to-back recency order.
  public func filteredWindowGroups(query: String) -> [AppWindowGroup] {
    let windows = filteredWindows(query: query)
    var order: [String] = []
    var firstAppearanceByKey: [String: Int] = [:]
    var grouped: [String: (appName: String, appPath: String?, windows: [RunningWindowItem])] = [:]

    for (index, item) in windows.enumerated() {
      let path = item.window.appPath?.trimmingCharacters(in: .whitespacesAndNewlines)
      let key = (path?.isEmpty == false) ? path! : "app:\(item.window.appName)"
      if grouped[key] == nil {
        order.append(key)
        firstAppearanceByKey[key] = index
        grouped[key] = (
          appName: item.window.appName,
          appPath: (path?.isEmpty == false) ? path : nil,
          windows: [item]
        )
      } else {
        grouped[key]?.windows.append(item)
      }
    }

    let unsortedGroups: [(group: AppWindowGroup, firstIndex: Int)] = order.compactMap { key in
      guard let entry = grouped[key] else { return nil }
      let group = AppWindowGroup(
        id: key,
        appName: entry.appName,
        appPath: entry.appPath,
        windows: entry.windows
      )
      return (group, firstAppearanceByKey[key] ?? 0)
    }

    return unsortedGroups
      .sorted { lhs, rhs in
        if lhs.group.windowCount != rhs.group.windowCount {
          return lhs.group.windowCount > rhs.group.windowCount
        }
        if lhs.group.hasActiveWindow != rhs.group.hasActiveWindow {
          return lhs.group.hasActiveWindow && !rhs.group.hasActiveWindow
        }
        return lhs.firstIndex < rhs.firstIndex
      }
      .map(\.group)
  }

  private func filter(items: [AppLibraryItem], query: String, runningOnly: Bool) -> [AppLibraryItem] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    return items.filter { item in
      if runningOnly && !item.isRunning {
        return false
      }
      guard !trimmed.isEmpty else { return true }
      if matchesQuery(item.name, query: trimmed) || matchesQuery(item.fileName, query: trimmed) {
        return true
      }
      if let titles = windowTitlesByPath[item.path],
         titles.contains(where: { matchesQuery($0, query: trimmed) })
      {
        return true
      }
      return false
    }
  }

  /// Filters running windows by title, app name, bundle fileName, or path basename.
  public func filteredWindows(query: String) -> [RunningWindowItem] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return runningWindows }
    return runningWindows.filter { item in
      if matchesQuery(item.window.title, query: trimmed) || matchesQuery(item.window.appName, query: trimmed) {
        return true
      }
      if let path = item.window.appPath {
        if let fileName = fileNameByPath[path], matchesQuery(fileName, query: trimmed) {
          return true
        }
        if matchesQuery(Self.bundleBaseName(forPath: path), query: trimmed) {
          return true
        }
      }
      return false
    }
  }

  /// Responsive grid density: 4 columns on iPhone, 5–6 columns on iPad depending on container width.
  public static func columnCount(isRegularWidth: Bool, containerWidth: CGFloat) -> Int {
    guard isRegularWidth else { return 4 }
    return containerWidth >= 760 ? 6 : 5
  }

  private func matchesQuery(_ text: String, query: String) -> Bool {
    text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
  }

  private static func bundleBaseName(forPath path: String) -> String {
    let last = (path as NSString).lastPathComponent
    if last.hasSuffix(".app") {
      return String(last.dropLast(4))
    }
    return last
  }
}

/// Normalizes host or transport launch failures into user-facing Chinese messages.
public enum LaunchFailureFormatter {
  public static func chineseMessage(rawMessage: String, appName: String) -> String {
    let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return "无法打开「\(appName)」，请检查 Mac 端应用状态或辅助功能权限。"
    }

    if containsCJK(trimmed) {
      if trimmed.contains(appName) || appName.isEmpty {
        return trimmed
      }
      return "无法打开「\(appName)」：\(trimmed)"
    }

    let lower = trimmed.lowercased()
    if lower.contains("permission") || lower.contains("accessibility") || lower.contains("not trusted") {
      return "无法打开「\(appName)」：Mac 端缺少辅助功能权限，请在「系统设置 → 隐私与安全性 → 辅助功能」中允许 Pinnace Host。"
    }
    if lower.contains("no standard window") || lower.contains("no window") {
      return "「\(appName)」未打开可用窗口，可能是后台或状态栏应用。"
    }
    if lower.contains("window not found") || lower.contains("window closed") || lower.contains("window is closed") || lower.contains("closed window") {
      return "「\(appName)」的该窗口已在 Mac 上关闭，已为你刷新窗口列表。"
    }
    if lower.contains("not found") || lower.contains("no such file") {
      return "Mac 上未找到「\(appName)」，可能已被移动或卸载。"
    }
    if lower.contains("not responding") {
      return "「\(appName)」暂时无响应，请在 Mac 上确认应用状态后重试。"
    }
    if lower.contains("cannot move") {
      return "无法将「\(appName)」窗口移动到会话虚拟屏。"
    }
    return "无法打开「\(appName)」：\(trimmed)"
  }

  private static func containsCJK(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      (0x4E00...0x9FFF).contains(scalar.value)
    }
  }
}
