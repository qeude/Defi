import AppKit
import ApplicationServices
import CoreGraphics
import DefiConfig
import DefiModel
import Darwin
import Foundation
import Observation
import ServiceManagement
import DefiMacOS

public struct SettingsDisplayOption: Identifiable, Equatable, Sendable {
  public let id: String
  public let label: String
  public let position: Int
}

public struct SettingsShortcutRow: Identifiable, Equatable, Sendable {
  public var id: String { accelerator }
  public let accelerator: String
  public let command: String
  public let defaultAccelerator: String?
  public let canRestore: Bool
  public let isEnabled: Bool
}

public struct SettingsApplicationOption: Identifiable, Equatable, Sendable {
  public let id: String
  public let bundleIdentifier: String
  public let name: String
  public let path: String
  public let openWindowCount: Int
}

public struct SettingsRuleRow: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let rule: Rule
}

private enum SettingsTOMLOperation {
  case set(table: String, key: String, value: String?, occurrence: Int = 0)
  case appendRule(Rule)
  case removeRule(Int)
  case moveRule(from: Int, to: Int)
  case removeTable(String)
}

@MainActor
@Observable
public final class DefiSettingsRuntimeStatus {
  public static let shared = DefiSettingsRuntimeStatus()
  /// Set only when shortcuts are not working.
  public private(set) var keyboardMessage: String?
  public private(set) var lastValidConfig: Config?
  /// Accelerators another app reserves. Their rows read "Held by another app" the next time Settings refreshes.
  public private(set) var heldShortcuts: Set<String> = []
  var requestedSettingsPage: SettingsPage?

  private init() {}

  public func updateHeldShortcuts(_ accelerators: [String]) { heldShortcuts = Set(accelerators) }
  public func updateKeyboardStatus(_ message: String?) { keyboardMessage = message }
  public func updateConfiguration(_ config: Config) { lastValidConfig = config }
}

@MainActor
@Observable
public final class DefiSettingsModel {
  public private(set) var config: Config {
    didSet {
      refreshRuleRows()
      shortcutRows = makeShortcutRows()
      refreshShortcutResolution()
    }
  }
  private(set) var keyboardLayout: KeyboardLayout? {
    didSet { refreshShortcutResolution() }
  }
  private(set) var shortcutResolution = ShortcutResolution(config: Config(), layout: nil) {
    didSet { shortcutResolutionVersion += 1 }
  }
  /// Bumped with each resolution, which is not Equatable, so caches can tell it changed.
  private(set) var shortcutResolutionVersion = 0
  public private(set) var ruleRows: [SettingsRuleRow] = []
  /// Cached: every shortcut row in Settings reads it on each render.
  public private(set) var shortcutRows: [SettingsShortcutRow] = []
  public private(set) var displays: [SettingsDisplayOption] = []
  public private(set) var displayNames: [String] = []
  public private(set) var message: String?
  public private(set) var accessibilityState: AccessibilityPermissionState = .denied
  public private(set) var launchAtLoginEnabled = false
  public private(set) var launchAtLoginNotice: String?
  public private(set) var screenCaptureAvailable = false
  public internal(set) var conflictingWindowManagers: [ConflictingWindowManager] = []
  public private(set) var applications: [SettingsApplicationOption] = []
  /// Border colors shown at once and saved at most every 0.2 s: the color panel sends one per mouse move.
  private(set) var pendingBorderColors: [String: String] = [:]
  @ObservationIgnored private var borderColorSave: Task<Void, Never>?
  @ObservationIgnored private let configURL: URL
  @ObservationIgnored private var lastWrittenData: Data?
  @ObservationIgnored private var watcherTask: Task<Void, Never>?
  @ObservationIgnored private var textInputObserver: CFRunLoopObserver?
  @ObservationIgnored private var directoryWatcher: DispatchSourceFileSystemObject?
  @ObservationIgnored private var layoutObserver: KeyboardLayoutObserver?
  @ObservationIgnored private var systemStatusGeneration = 0
  @ObservationIgnored private var applicationsGeneration = 0

  public init(configURL: URL = Config.defaultURL) {
    self.configURL = configURL
    lastWrittenData = try? Data(contentsOf: configURL)
    do {
      config = try lastWrittenData.map(Config.decode) ?? Config()
    } catch {
      config = DefiSettingsRuntimeStatus.shared.lastValidConfig ?? Config()
      message = String(localized: "The configuration file is invalid. Defi keeps its last valid settings. \(String(describing: error))")
    }
    refreshRuleRows()
    shortcutRows = makeShortcutRows()
    refreshShortcutResolution()
    // A reopened window starts from the last reading, so nothing flips while the new one arrives.
    if let status = Self.lastSystemStatus {
      apply(status)
      refreshSystemStatusInBackground()
    } else {
      refreshSystemStatus()
    }
    refreshDisplays()
  }

  /// Shows shortcuts on the keys the layout prints. Models stay physical until this is called.
  func followKeyboardLayout(_ read: @escaping @MainActor () -> KeyboardLayout? = { currentKeyboardLayout() }) {
    keyboardLayout = read()
    layoutObserver = KeyboardLayoutObserver { [weak self] in
      guard let self else { return }
      let next = read()
      if next != keyboardLayout { keyboardLayout = next }
    }
  }

  private func refreshShortcutResolution() {
    shortcutResolution = ShortcutResolution(
      config: config, layout: keyboardLayout, heldByAnotherApp: DefiSettingsRuntimeStatus.shared.heldShortcuts)
  }

  /// The command already on the chord this accelerator would press, which string comparison cannot
  /// see: on French `ctrl-alt-^` and a fallback `ctrl-alt-leftbracket` share a key.
  private func chordConflict(_ accelerator: String, excluding excluded: String?) -> String? {
    // An unchanged accelerator keeps the chord it already holds among its siblings.
    if let excluded, sameAccelerator(accelerator, excluded) { return nil }
    let alone = ShortcutResolution(
      bindings: [accelerator: ""], aliases: config.modifierAliases, layout: keyboardLayout)
    guard let normalized = normalizedAccelerator(accelerator, aliases: config.modifierAliases),
      let key = alone.key(for: normalized),
      let holder = shortcutResolution.resolution.keys[key],
      !(excluded.map { sameAccelerator($0, holder.accelerator) } ?? false)
    else { return nil }
    return holder.command
  }

  public var configurationPath: String { configURL.path }

  public func refreshSystemStatus() {
    systemStatusGeneration += 1
    apply(Self.readSystemStatus())
  }

  /// The same reads off the main thread: Launch at Login asks a service over XPC, which took 60 ms.
  public func refreshSystemStatusInBackground() {
    systemStatusGeneration += 1
    let generation = systemStatusGeneration
    Task {
      let status = await Task.detached { Self.readSystemStatus() }.value
      if generation == systemStatusGeneration { apply(status) }
    }
  }

  public func quitConflictingWindowManager(_ manager: ConflictingWindowManager) {
    _ = ConflictingWindowManager.quit(manager)
    conflictingWindowManagers.removeAll { $0.id == manager.id }
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(300))
      self?.refreshSystemStatusInBackground()
    }
  }

  private struct SystemStatus: Sendable {
    let accessibility: AccessibilityPermissionState
    let screenCapture: Bool
    let launchAtLogin: SMAppService.Status
    let conflictingWindowManagers: [ConflictingWindowManager]
  }

  private static var lastSystemStatus: SystemStatus?

  private nonisolated static func readSystemStatus() -> SystemStatus {
    SystemStatus(
      accessibility: AccessibilityPermission.state(),
      screenCapture: CGPreflightScreenCaptureAccess(),
      launchAtLogin: SMAppService.mainApp.status,
      conflictingWindowManagers: ConflictingWindowManager.running()
    )
  }

  private func apply(_ status: SystemStatus) {
    Self.lastSystemStatus = status
    accessibilityState = status.accessibility
    screenCaptureAvailable = status.screenCapture
    conflictingWindowManagers = status.conflictingWindowManagers
    launchAtLoginEnabled = status.launchAtLogin == .enabled
    launchAtLoginNotice = switch status.launchAtLogin {
    case .enabled, .notRegistered: nil
    case .requiresApproval: String(localized: "Approval required in System Settings")
    case .notFound: String(localized: "Unavailable for this app build")
    @unknown default: String(localized: "Unavailable")
    }
  }

  private func makeShortcutRows() -> [SettingsShortcutRow] {
    let inherited = inheritedBindings
    var rows = config.keys.sorted { $0.key < $1.key }.map { accelerator, command in
      let defaultAccelerator = inherited.keys.sorted().first { inherited[$0] == command }
      let isOverride = config.keyOverrides[accelerator] != nil
      return SettingsShortcutRow(
        accelerator: accelerator, command: command, defaultAccelerator: defaultAccelerator,
        canRestore: isOverride || (defaultAccelerator.map(isDisabledKey) ?? false), isEnabled: true
      )
    }
    for accelerator in config.disabledKeys {
      guard let binding = inherited.first(where: { sameAccelerator($0.key, accelerator) }),
        !rows.contains(where: { sameAccelerator($0.accelerator, accelerator) })
      else { continue }
      rows.append(SettingsShortcutRow(
        accelerator: binding.key, command: binding.value, defaultAccelerator: binding.key,
        canRestore: true, isEnabled: false
      ))
    }
    return rows.sorted { $0.accelerator < $1.accelerator }
  }

  public func startWatching() {
    guard watcherTask == nil, directoryWatcher == nil else { return }
    textInputObserver = CFRunLoopObserverCreateWithHandler(
      nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
    ) { _, _ in
      MainActor.assumeIsolated {
        let focused = NSApplication.shared.keyWindow?.firstResponder is NSTextView
        settingsTextInputFocused.withLock { if $0 != focused { $0 = focused } }
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), textInputObserver, .commonModes)
    refreshExternalChanges()
    let directoryURL = configURL.deletingLastPathComponent()
    let descriptor = open(directoryURL.path, O_EVTONLY)
    if descriptor >= 0 {
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor,
        eventMask: [.write, .rename, .delete],
        queue: .main
      )
      source.setEventHandler { [weak self] in
        MainActor.assumeIsolated { self?.refreshExternalChanges() }
      }
      source.setCancelHandler { close(descriptor) }
      directoryWatcher = source
      source.resume()
    } else {
      watcherTask = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(500))
          guard !Task.isCancelled else { break }
          self?.refreshExternalChanges()
        }
      }
    }
  }

  public func stopWatching() {
    savePendingBorderColors()
    if let textInputObserver { CFRunLoopObserverInvalidate(textInputObserver) }
    textInputObserver = nil
    settingsTextInputFocused.withLock { $0 = false }
    watcherTask?.cancel()
    watcherTask = nil
    directoryWatcher?.cancel()
    directoryWatcher = nil
  }

  public func refreshDisplays() {
    displayNames = NSScreen.screens.map(\.localizedName)
    displays = NSScreen.screens.enumerated().compactMap { index, screen in
      guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
        let stableID = stableDisplayIdentifier(CGDirectDisplayID(number.uint32Value))
      else { return nil }
      return SettingsDisplayOption(id: stableID, label: String(localized: "Display \(index + 1) · \(screen.localizedName)"), position: index + 1)
    }
  }

  /// Scans the application folders off the main thread: reading every bundle stalled Settings.
  public func refreshApplications() {
    applicationsGeneration += 1
    let generation = applicationsGeneration
    let running = NSWorkspace.shared.runningApplications.compactMap { application in
      application.bundleIdentifier.flatMap { identifier in
        application.localizedName.flatMap { name in
          application.bundleURL.map { (identifier, name, $0.path, application.processIdentifier) }
        }
      }
    }
    Task {
      let applications = await Task.detached { readApplications(running: running) }.value
      if generation == applicationsGeneration { self.applications = applications }
    }
  }

  func resetBorderColor(_ key: String) {
    pendingBorderColors[key] = nil
    reset(table: "decorations.borders", key: key)
  }

  func setBorderColor(_ key: String, hex: String) {
    pendingBorderColors[key] = hex
    guard borderColorSave == nil else { return }
    borderColorSave = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled else { return }
      self?.savePendingBorderColors()
    }
  }

  func savePendingBorderColors() {
    borderColorSave?.cancel()
    borderColorSave = nil
    guard !pendingBorderColors.isEmpty else { return }
    let operations = pendingBorderColors.map {
      SettingsTOMLOperation.set(table: "decorations.borders", key: $0.key, value: tomlString($0.value))
    }
    pendingBorderColors = [:]
    save(operations)
  }

  public func set(table: String, key: String, value: String?) {
    save([.set(table: table, key: key, value: value)])
  }

  public func reset(table: String, key: String) {
    set(table: table, key: key, value: nil)
  }

  func setScrollGesturesEnabled(_ enabled: Bool) {
    let input = config.input
    guard !enabled || !input.overviewGesture || input.scrollGestureFingers != input.overviewGestureFingers else { return }
    set(table: "input", key: "scroll_gestures", value: enabled ? "true" : "false")
  }

  func setScrollGestureFingers(_ fingers: Int) {
    let input = config.input
    guard !input.overviewGesture || fingers != input.overviewGestureFingers else { return }
    var operations: [SettingsTOMLOperation] = [
      .set(table: "input", key: "scroll_gesture_fingers", value: String(fingers)),
    ]
    if fingers == 2, config.scrollGestureModifier == "none" {
      operations.append(.set(table: "input", key: "scroll_gesture_modifier", value: nil))
    }
    save(operations)
  }

  func setOverviewGestureFingers(_ fingers: Int?) {
    let input = config.input
    guard !input.scrollGestures || fingers != input.scrollGestureFingers else { return }
    var operations: [SettingsTOMLOperation] = [
      .set(table: "input", key: "overview_gesture", value: fingers == nil ? "false" : "true"),
    ]
    if let fingers {
      operations.append(.set(table: "input", key: "overview_gesture_fingers", value: String(fingers)))
    }
    save(operations)
  }

  /// An explicit link choice for the spacing editor; `nil` links edges whose values match.
  /// Kept here so leaving the Layout page does not forget an unlink.
  public var linksHorizontalEdges: Bool?
  public var linksVerticalEdges: Bool?

  /// Edges that still inherit `gaps` are pinned first, so this changes only the space between windows.
  public func setWindowGap(_ value: Double) {
    let layout = config.layout
    let pinnedEdges = ScreenEdge.allCases.filter { $0.override(in: layout) == nil }
    save(
      pinnedEdges.map { .set(table: "layout", key: $0.key, value: String(layout.gaps)) }
        + [.set(table: "layout", key: "gaps", value: String(value))]
    )
  }

  public func setScreenMargin(_ value: Double?, edges: [ScreenEdge]) {
    save(edges.map { .set(table: "layout", key: $0.key, value: value.map { String($0) }) })
  }

  /// Connected displays, then overridden ones that are not connected.
  public var monitorLayoutNames: [String] {
    displayNames + config.layout.monitors.keys.sorted().filter { configured in
      !displayNames.contains { $0.caseInsensitiveCompare(configured) == .orderedSame }
    }
  }

  public func monitorLayout(_ name: String) -> MonitorLayoutConfig? {
    config.layout.monitors.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
  }

  /// The override's table, keyed as the file already spells the display name.
  private func monitorLayoutTable(_ name: String) -> String {
    let key = config.layout.monitors.keys.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? name
    return "layout.monitors.\(LosslessTOMLDocument.quotedKey(key))"
  }

  private static let monitorLayoutKeys = [
    "default_column_width", "preset_column_widths",
    "outer_top_gap", "outer_right_gap", "outer_bottom_gap", "outer_left_gap",
  ]

  private func monitorLayoutHasOverride(_ override: MonitorLayoutConfig, key: String) -> Bool {
    switch key {
    case "default_column_width": override.defaultColumnWidth != nil
    case "preset_column_widths": override.presetColumnWidths != nil
    case "outer_top_gap": override.outerTopGap != nil
    case "outer_right_gap": override.outerRightGap != nil
    case "outer_bottom_gap": override.outerBottomGap != nil
    case "outer_left_gap": override.outerLeftGap != nil
    default: false
    }
  }

  /// Sets one override key; clearing the last one removes the display's table.
  public func setMonitorLayout(_ name: String, key: String, value: String?) {
    let table = monitorLayoutTable(name)
    let override = monitorLayout(name) ?? MonitorLayoutConfig()
    let othersSet = Self.monitorLayoutKeys.contains {
      $0 != key && monitorLayoutHasOverride(override, key: $0)
    }
    save([value == nil && !othersSet ? .removeTable(table) : .set(table: table, key: key, value: value)])
  }

  public func ruleName(_ rule: Rule, index: Int) -> String {
    if let appID = rule.appID, !appID.isEmpty { return appID }
    if let title = rule.title, !title.isEmpty { return String(localized: "Title: \(title)") }
    if let role = rule.role, !role.isEmpty { return String(localized: "Role: \(role)") }
    return String(localized: "Rule \(index + 1)")
  }

  public func rulesReferencingWorkspace(_ name: String) -> [String] {
    config.rules.enumerated().compactMap { index, rule in
      rule.workspace == name ? ruleName(rule, index: index) : nil
    }
  }

  public func addRule(_ rule: Rule) {
    guard validateRule(rule) else { return }
    save([.appendRule(rule)])
  }

  public func updateRule(_ rule: Rule, original: Rule, originalIndex: Int) {
    guard validateRule(rule) else { return }
    let index: Int
    if config.rules.indices.contains(originalIndex), config.rules[originalIndex] == original {
      index = originalIndex
    } else if let current = config.rules.firstIndex(of: original) {
      index = current
    } else {
      message = String(localized: "This application rule changed or was removed in the configuration file.")
      return
    }
    save(ruleOperations(rule, at: index))
  }

  public func removeRule(at index: Int) {
    guard config.rules.indices.contains(index) else { return }
    save([.removeRule(index)])
  }

  public func removeRules(at indices: [Int]) {
    let valid = Set(indices.filter(config.rules.indices.contains))
    guard !valid.isEmpty else { return }
    // Last first, so each removal leaves the earlier indices in place.
    save(valid.sorted(by: >).map { .removeRule($0) })
  }

  public func moveRule(from source: Int, to destination: Int) {
    guard config.rules.indices.contains(source), config.rules.indices.contains(destination),
      source != destination
    else { return }
    save([.moveRule(from: source, to: destination)])
  }

  private func refreshRuleRows() {
    var remaining = ruleRows
    ruleRows = config.rules.map { rule in
      if let index = remaining.firstIndex(where: { $0.rule == rule }) {
        return remaining.remove(at: index)
      }
      return SettingsRuleRow(id: UUID(), rule: rule)
    }
  }

  public func reorderRules(_ sources: [UUID], before destination: UUID?) {
    var current = ruleRows.map(\.id)
    let reordered = reorderedSettingsItems(current, moving: sources, before: destination)
    var operations: [SettingsTOMLOperation] = []
    for (target, id) in reordered.enumerated() {
      guard let source = current.firstIndex(of: id), source != target else { continue }
      operations.append(.moveRule(from: source, to: target))
      current.insert(current.remove(at: source), at: target)
    }
    if !operations.isEmpty { save(operations) }
  }

  public func reorderWorkspaces(_ sources: [String], before destination: String?) {
    let names = reorderedSettingsItems(config.workspaces.names, moving: sources, before: destination)
    guard names != config.workspaces.names else { return }
    set(table: "workspaces", key: "names", value: tomlStrings(names))
  }

  public func setWorkspaceIcon(_ name: String, symbol: String?) {
    if let symbol, NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil {
      message = String(localized: "Choose a valid SF Symbol available on this Mac.")
      return
    }
    var icons = config.workspaces.icons
    icons[name] = symbol
    set(table: "workspaces", key: "icons", value: icons.isEmpty ? nil : tomlStringMap(icons))
  }

  private func validatedNewWorkspaceName(_ rawName: String, unchangedFrom oldName: String? = nil) -> String? {
    let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name != oldName else { return nil }
    guard !config.workspaces.names.contains(name) else {
      message = String(localized: "A workspace named ‘\(name)’ already exists.")
      return nil
    }
    guard name.allSatisfy({ !$0.isWhitespace }), !name.hasPrefix(WorkspaceID.dynamicPrefix) else {
      message = String(localized: "Workspace names cannot contain spaces or use Defi’s reserved prefix.")
      return nil
    }
    return name
  }

  public func renameWorkspace(_ oldName: String, to rawName: String) {
    guard let name = validatedNewWorkspaceName(rawName, unchangedFrom: oldName) else { return }
    var names = config.workspaces.names
    guard let index = names.firstIndex(of: oldName) else { return }
    names[index] = name
    var ids = config.workspaces.monitorIDs
    if let value = ids.removeValue(forKey: oldName) { ids[name] = value }
    var positions = config.workspaces.monitors
    if let value = positions.removeValue(forKey: oldName) { positions[name] = value }
    var icons = config.workspaces.icons
    if let value = icons.removeValue(forKey: oldName) { icons[name] = value }
    var operations: [SettingsTOMLOperation] = [
      .set(table: "workspaces", key: "icons", value: icons.isEmpty ? nil : tomlStringMap(icons)),
      .set(table: "workspaces", key: "names", value: tomlStrings(names)),
      .set(table: "workspaces", key: "monitor_ids", value: ids.isEmpty ? nil : tomlMonitorIDMap(ids)),
      .set(table: "workspaces", key: "monitors", value: positions.isEmpty ? nil : tomlIntMap(positions)),
    ]
    if config.workspaces.defaultName == oldName {
      operations.append(.set(table: "workspaces", key: "default", value: tomlString(name)))
    }
    for (ruleIndex, rule) in config.rules.enumerated() where rule.workspace == oldName {
      operations.append(.set(table: "rules", key: "workspace", value: tomlString(name), occurrence: ruleIndex))
    }
    for (accelerator, command) in config.keyOverrides {
      if let rewritten = commandByRenamingWorkspace(command, from: oldName, to: name) {
        operations.append(.set(table: "keys", key: accelerator, value: tomlString(rewritten)))
      }
    }
    for (accelerator, command) in config.input.mouseButtons {
      if let rewritten = commandByRenamingWorkspace(command, from: oldName, to: name) {
        operations.append(.set(table: "input.mouse_buttons", key: accelerator, value: tomlString(rewritten)))
      }
    }
    save(operations)
  }

  public func moveWorkspace(from source: Int, to destination: Int) {
    guard config.workspaces.names.indices.contains(source),
      config.workspaces.names.indices.contains(destination), source != destination
    else { return }
    var names = config.workspaces.names
    names.insert(names.remove(at: source), at: destination)
    set(table: "workspaces", key: "names", value: tomlStrings(names))
  }

  public func workspaceMonitorIDs(_ name: String) -> [String] {
    config.workspaces.monitorIDs[name] ?? []
  }

  public func addWorkspaceDisplay(_ name: String, identifier: String) {
    guard !identifier.isEmpty else { return }
    var monitorIDs = config.workspaces.monitorIDs
    var identifiers = monitorIDs[name] ?? []
    guard !identifiers.contains(identifier) else { return }
    var positions = config.workspaces.monitors
    positions.removeValue(forKey: name)
    identifiers.append(identifier)
    monitorIDs[name] = identifiers
    save([
      .set(
        table: "workspaces", key: "monitor_ids",
        value: monitorIDs.isEmpty ? nil : tomlMonitorIDMap(monitorIDs)),
      .set(
        table: "workspaces", key: "monitors",
        value: positions.isEmpty ? nil : tomlIntMap(positions)),
    ])
  }

  public func removeWorkspaceDisplay(_ name: String, identifier: String) {
    var monitorIDs = config.workspaces.monitorIDs
    guard var identifiers = monitorIDs[name],
      let index = identifiers.firstIndex(of: identifier)
    else { return }
    identifiers.remove(at: index)
    if identifiers.isEmpty {
      monitorIDs.removeValue(forKey: name)
    } else {
      monitorIDs[name] = identifiers
    }
    save([
      .set(
        table: "workspaces", key: "monitor_ids",
        value: monitorIDs.isEmpty ? nil : tomlMonitorIDMap(monitorIDs))
    ])
  }

  public func moveWorkspaceDisplays(_ name: String, fromOffsets source: IndexSet, toOffset destination: Int) {
    var monitorIDs = config.workspaces.monitorIDs
    guard let current = monitorIDs[name] else { return }
    let moved = source.filter(current.indices.contains).map { current[$0] }
    var identifiers = current.filter { !moved.contains($0) }
    let insertion = destination - source.filter { $0 < destination }.count
    identifiers.insert(contentsOf: moved, at: min(max(insertion, 0), identifiers.count))
    guard identifiers != current else { return }
    monitorIDs[name] = identifiers
    save([
      .set(
        table: "workspaces", key: "monitor_ids",
        value: monitorIDs.isEmpty ? nil : tomlMonitorIDMap(monitorIDs))
    ])
  }

  public func setWorkspaceMonitorPosition(_ name: String, position: Int?) {
    var positions = config.workspaces.monitors
    var monitorIDs = config.workspaces.monitorIDs
    if let position, position > 0 {
      positions[name] = position
      monitorIDs.removeValue(forKey: name)
    } else {
      positions.removeValue(forKey: name)
    }
    save([
      .set(table: "workspaces", key: "monitors", value: positions.isEmpty ? nil : tomlIntMap(positions)),
      .set(
        table: "workspaces", key: "monitor_ids",
        value: monitorIDs.isEmpty ? nil : tomlMonitorIDMap(monitorIDs)),
    ])
  }

  public func workspaceMonitorPosition(_ name: String) -> Int? {
    config.workspaces.monitors[name]
  }

  public func isDisplayConnected(_ identifier: String) -> Bool {
    displays.contains { $0.id == identifier }
  }

  /// The first connected listed display; a manual move may place the workspace elsewhere for the session.
  public func workspaceActiveDisplayID(_ name: String) -> String? {
    workspaceMonitorIDs(name).first(where: isDisplayConnected)
  }

  public func workspaceDisplayLabel(_ identifier: String) -> String {
    displays.first(where: { $0.id == identifier })?.label ?? String(localized: "Disconnected display")
  }

  public func workspaceDisplaySummary(_ name: String) -> String {
    if let position = workspaceMonitorPosition(name) { return String(localized: "Display position \(position)") }
    if workspaceMonitorIDs(name).isEmpty { return String(localized: "Automatic") }
    return workspaceActiveDisplayID(name).map(workspaceDisplayLabel) ?? String(localized: "Not connected")
  }

  public func addWorkspace(_ rawName: String) {
    guard let name = validatedNewWorkspaceName(rawName) else { return }
    set(table: "workspaces", key: "names", value: tomlStrings(config.workspaces.names + [name]))
  }

  public func removeWorkspace(_ name: String, clearingRuleAssignments: Bool = false) {
    let references = rulesReferencingWorkspace(name)
    guard references.isEmpty || clearingRuleAssignments else {
      message = String(localized: "Deleting ‘\(name)’ will remove its workspace assignment from: \(references.joined(separator: ", ")).")
      return
    }
    let shortcutReferences = (Array(config.keyOverrides) + Array(config.input.mouseButtons)).filter {
      commandByRenamingWorkspace($0.value, from: name, to: "") != nil
    }.map(\.key)
    guard shortcutReferences.isEmpty else {
      message = String(localized: "These shortcuts still refer to ‘\(name)’: \(shortcutReferences.joined(separator: ", ")). Change them before deleting the workspace.")
      return
    }
    let names = config.workspaces.names.filter { $0 != name }
    var monitorIDs = config.workspaces.monitorIDs
    var positions = config.workspaces.monitors
    monitorIDs.removeValue(forKey: name)
    positions.removeValue(forKey: name)
    let nextDefault =
      config.workspaces.defaultName == name ? names.first : config.workspaces.defaultName
    var icons = config.workspaces.icons
    icons.removeValue(forKey: name)
    var operations: [SettingsTOMLOperation] = [
      .set(table: "workspaces", key: "icons", value: icons.isEmpty ? nil : tomlStringMap(icons)),
      .set(table: "workspaces", key: "names", value: tomlStrings(names)),
      .set(table: "workspaces", key: "default", value: nextDefault.map(tomlString)),
      .set(table: "workspaces", key: "monitor_ids", value: monitorIDs.isEmpty ? nil : tomlMonitorIDMap(monitorIDs)),
      .set(table: "workspaces", key: "monitors", value: positions.isEmpty ? nil : tomlIntMap(positions)),
    ]
    for (index, rule) in config.rules.enumerated().reversed() where rule.workspace == name {
      var remaining = rule
      remaining.workspace = nil
      if hasActions(remaining) {
        operations.append(.set(table: "rules", key: "workspace", value: nil, occurrence: index))
      } else {
        operations.append(.removeRule(index))
      }
    }
    save(operations)
  }

  public func saveMouseBinding(_ original: String?, accelerator: String, command: String) {
    guard let normalized = normalizedMouseAccelerator(accelerator, aliases: config.modifierAliases) else {
      message = String(localized: "Record a middle or additional mouse button.")
      return
    }
    if let conflict = config.input.mouseButtons.first(where: {
      $0.key != original && normalizedMouseAccelerator($0.key, aliases: config.modifierAliases) == normalized
    })?.value {
      message = String(localized: "This shortcut is already used by ‘\(conflict)’. Choose another combination.")
      return
    }
    var operations: [SettingsTOMLOperation] = []
    if let original { operations.append(.set(table: "input.mouse_buttons", key: original, value: nil)) }
    operations.append(.set(table: "input.mouse_buttons", key: normalized,
      value: tomlString(command.trimmingCharacters(in: .whitespacesAndNewlines))))
    save(operations)
  }

  public func removeMouseBinding(_ accelerator: String) {
    set(table: "input.mouse_buttons", key: accelerator, value: nil)
  }

  public func moveShortcut(_ row: SettingsShortcutRow, to rawAccelerator: String) {
    let accelerator = rawAccelerator.trimmingCharacters(in: .whitespacesAndNewlines)
    if !accelerator.isEmpty { saveShortcut(row, accelerator: accelerator, command: row.command) }
  }

  public func saveShortcut(_ row: SettingsShortcutRow?, accelerator rawAccelerator: String, command rawCommand: String) {
    let accelerator = normalizedAccelerator(rawAccelerator.lowercased(), aliases: config.modifierAliases)
      ?? rawAccelerator.lowercased()
    let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !command.isEmpty else { message = String(localized: "Choose a command for this shortcut."); return }
    if let conflict = config.keys.first(where: {
      sameAccelerator($0.key, accelerator) && $0.key != row?.accelerator
    })?.value ?? chordConflict(accelerator, excluding: row?.accelerator) {
      message = String(localized: "This shortcut is already used by ‘\(conflict)’. Choose another combination.")
      return
    }
    var disabled = config.disabledKeys
    var operations: [SettingsTOMLOperation] = []
    if let row {
      operations.append(.set(table: "keys", key: row.accelerator, value: nil))
      if inheritedBindings.contains(where: { sameAccelerator($0.key, row.accelerator) && $0.value == row.command }) {
        disabled.append(row.accelerator)
      }
    }
    if let inherited = inheritedBindings.first(where: { sameAccelerator($0.key, accelerator) }), inherited.value == command {
      disabled.removeAll { sameAccelerator($0, accelerator) }
      operations.append(.set(table: "keys", key: accelerator, value: nil))
    } else {
      operations.append(.set(table: "keys", key: accelerator, value: tomlString(command)))
      disabled.removeAll { sameAccelerator($0, accelerator) }
    }
    operations.append(disabledKeysOperation(disabled))
    save(operations)
  }

  public func removeShortcut(_ row: SettingsShortcutRow) {
    var disabled = config.disabledKeys
    if inheritedBindings.contains(where: { sameAccelerator($0.key, row.accelerator) && $0.value == row.command }) {
      disabled.append(row.accelerator)
    }
    save([.set(table: "keys", key: row.accelerator, value: nil), disabledKeysOperation(disabled)])
  }

  public func restoreShortcut(_ row: SettingsShortcutRow) {
    var disabled = config.disabledKeys
    if let defaultAccelerator = row.defaultAccelerator {
      disabled.removeAll { sameAccelerator($0, defaultAccelerator) }
    }
    save([.set(table: "keys", key: row.accelerator, value: nil), disabledKeysOperation(disabled)])
  }

  private func disabledKeysOperation(_ disabled: [String]) -> SettingsTOMLOperation {
    .set(table: "", key: "disabled_keys", value: disabled.isEmpty ? nil : tomlStrings(Array(Set(disabled)).sorted()))
  }

  public func setLaunchAtLogin(_ enabled: Bool) {
    do {
      if enabled {
        if SMAppService.mainApp.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        } else {
          try SMAppService.mainApp.register()
        }
      } else if SMAppService.mainApp.status != .notRegistered {
        try SMAppService.mainApp.unregister()
      }
    } catch {
      message = String(localized: "Could not change Launch at Login: \(String(describing: error))")
    }
    refreshSystemStatus()
  }

  public func openConfiguration() {
    do {
      try FileManager.default.createDirectory(
        at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      if !FileManager.default.fileExists(atPath: configURL.path) {
        try Data().write(to: configURL, options: .atomic)
        lastWrittenData = Data()
      }
      NSWorkspace.shared.open(configURL)
    } catch {
      message = String(localized: "Could not open the configuration file: \(String(describing: error))")
    }
  }

  public func openLogs() {
    let directory = FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Logs/Defi/Diagnostics", directoryHint: .isDirectory)
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      if !NSWorkspace.shared.open(directory) {
        message = String(localized: "Could not open the logs folder in Finder.")
      }
    } catch {
      message = String(localized: "Could not open the logs folder: \(String(describing: error))")
    }
  }

  public func openAccessibilitySettings() { openDefiAccessibilitySettings() }
  public func openScreenRecordingSettings() { openDefiScreenRecordingSettings() }

  public func openDocumentation() {
    if let url = URL(string: "https://github.com/qeude/Defi/blob/main/CONFIGURATION.md") {
      NSWorkspace.shared.open(url)
    }
  }

  public func dismissMessage() { message = nil }
  public func presentMessage(_ message: String) { self.message = message }

  private var inheritedBindings: [String: String] { Config(workspaces: config.workspaces, mod: config.mod).keys }

  private func isDisabledKey(_ accelerator: String) -> Bool {
    config.disabledKeys.contains { sameAccelerator($0, accelerator) }
  }

  private func sameAccelerator(_ lhs: String, _ rhs: String) -> Bool {
    normalizedAccelerator(lhs, aliases: config.modifierAliases)
      == normalizedAccelerator(rhs, aliases: config.modifierAliases)
  }

  private func validateRule(_ rule: Rule) -> Bool {
    guard rule.appID?.isEmpty == false || rule.title?.isEmpty == false
      || rule.titleRegex?.isEmpty == false || rule.role?.isEmpty == false
    else {
      message = String(localized: "Choose an application or add a title or role condition.")
      return false
    }
    guard hasActions(rule) else {
      message = String(localized: "Choose at least one action for this application rule.")
      return false
    }
    return true
  }

  private func hasActions(_ rule: Rule) -> Bool {
    rule.workspace != nil || rule.monitor != nil || rule.followFocus || rule.openFocused != nil
      || rule.window != nil || rule.intrinsicSize || rule.initialColumnWidth != nil || rule.includeInitialWidthInCycle
      || rule.pin != nil
  }

  private func ruleFieldValues(_ rule: Rule, omitFalseFlags: Bool = false) -> [(String, String?)] {
    let flag: (Bool) -> String? = { $0 ? "true" : (omitFalseFlags ? nil : "false") }
    return [
      ("app_id", rule.appID.map(tomlString)),
      ("title", rule.title.map(tomlString)),
      ("title_regex", rule.titleRegex.map(tomlString)),
      ("role", rule.role.map(tomlString)),
      ("subrole", rule.subrole.map(tomlString)),
      ("workspace", rule.workspace.map(tomlString)),
      ("monitor", rule.monitor.map(tomlString)),
      ("window", rule.window.map { tomlString($0.rawValue) }),
      ("pin", rule.pin.map { tomlString($0.rawValue) }),
      ("open_focused", rule.openFocused.map { String($0) }),
      ("follow_focus", flag(rule.followFocus)),
      ("intrinsic_size", flag(rule.intrinsicSize)),
      ("include_initial_width_in_cycle", flag(rule.includeInitialWidthInCycle)),
      ("initial_column_width", rule.initialColumnWidth.map { String($0) }),
    ]
  }

  private func ruleOperations(_ rule: Rule, at index: Int) -> [SettingsTOMLOperation] {
    guard config.rules.indices.contains(index) else { return [] }
    return zip(ruleFieldValues(config.rules[index]), ruleFieldValues(rule)).compactMap { old, new in
      old.1 == new.1 ? nil : .set(table: "rules", key: new.0, value: new.1, occurrence: index)
    }
  }

  private func ruleValues(_ rule: Rule) -> [(String, String)] {
    ruleFieldValues(rule, omitFalseFlags: true).compactMap { key, value in value.map { (key, $0) } }
  }

  private func commandByRenamingWorkspace(_ command: String, from oldName: String, to newName: String) -> String? {
    guard let parsed = try? parseCommand(command) else { return nil }
    let target: String
    switch parsed {
    case .switchWorkspace(let id), .moveWindowToWorkspace(let id), .sendWindowToWorkspace(let id):
      target = id.rawValue
    case .focusWorkspace(.named(let name)), .moveColumnToWorkspace(.named(let name), _),
      .moveWindowToWorkspaceTarget(.named(let name), _):
      target = name
    default:
      return nil
    }
    guard target == oldName else { return nil }
    var parts = command.split(whereSeparator: \.isWhitespace).map(String.init)
    parts[1] = newName
    return parts.joined(separator: " ")
  }

  private func apply(_ operation: SettingsTOMLOperation, to document: inout LosslessTOMLDocument) {
    switch operation {
    case .set(let table, let key, let value, let occurrence):
      document.set(table: table, key: key, value: value, occurrence: occurrence)
    case .appendRule(let rule):
      document.appendArrayTable("rules", values: ruleValues(rule))
    case .removeRule(let index):
      document.removeArrayTable("rules", occurrence: index)
    case .moveRule(let from, let to):
      document.moveArrayTable("rules", from: from, to: to)
    case .removeTable(let table):
      document.removeTable(table)
    }
  }

  private func save(_ operations: [SettingsTOMLOperation]) {
    do {
      let baseData = try? Data(contentsOf: configURL)
      guard baseData == lastWrittenData else {
        refreshExternalChanges()
        message =
          String(localized: "The configuration changed outside Settings. Review the updated values and try again.")
        return
      }
      let currentData = baseData ?? Data()
      guard let source = String(data: currentData, encoding: .utf8) else {
        message = String(localized: "The configuration file is not valid UTF-8 and was left unchanged.")
        return
      }
      var document = LosslessTOMLDocument(source)
      for operation in operations { apply(operation, to: &document) }
      let updatedData = Data(document.render().utf8)
      let updatedConfig = try Config.decode(updatedData)
      if updatedData == currentData {
        lastWrittenData = currentData
        config = updatedConfig
        message = nil
        return
      }
      let latestData = try? Data(contentsOf: configURL)
      guard latestData == baseData else {
        refreshExternalChanges()
        message = String(localized: "The configuration changed outside Settings. Review the updated values and try again.")
        return
      }
      try FileManager.default.createDirectory(
        at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      try updatedData.write(to: configURL, options: .atomic)
      lastWrittenData = updatedData
      config = updatedConfig
      message = nil
      return
    } catch {
      message = String(localized: "Settings could not be saved: \(String(describing: error))")
    }
  }

  func refreshExternalChanges() {
    let currentData = try? Data(contentsOf: configURL)
    guard currentData != lastWrittenData else { return }
    lastWrittenData = currentData
    guard let currentData else {
      config = Config()
      return
    }
    do {
      config = try Config.decode(currentData)
      message = nil
    } catch {
      message =
        String(localized: "The configuration file changed and is invalid. Defi keeps the last valid settings. \(String(describing: error))")
    }
  }
}

func reorderedSettingsItems<ID: Hashable>(_ items: [ID], moving sources: [ID], before destination: ID?) -> [ID] {
  let moving = Set(sources)
  guard !moving.isEmpty, moving.isSubset(of: Set(items)),
    destination.map({ items.contains($0) && !moving.contains($0) }) ?? true
  else { return items }
  var remaining = items.filter { !moving.contains($0) }
  let insertion = destination.flatMap { remaining.firstIndex(of: $0) } ?? remaining.endIndex
  remaining.insert(contentsOf: items.filter { moving.contains($0) }, at: insertion)
  return remaining
}

func tomlString(_ value: String) -> String {
  "\"\(value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n"))\""
}

func tomlStrings(_ values: [String]) -> String {
  "[\(values.map(tomlString).joined(separator: ", "))]"
}

func tomlStringMap(_ values: [String: String]) -> String {
  "{ \(values.keys.sorted().map { "\(tomlString($0)) = \(tomlString(values[$0]!))" }.joined(separator: ", ")) }"
}

func tomlMonitorIDMap(_ values: [String: [String]]) -> String {
  let entries = values.keys.sorted().map { key -> String in
    let identifiers = values[key]!
    let rendered = identifiers.count == 1 ? tomlString(identifiers[0]) : tomlStrings(identifiers)
    return "\(tomlString(key)) = \(rendered)"
  }
  return "{ \(entries.joined(separator: ", ")) }"
}

func tomlIntMap(_ values: [String: Int]) -> String {
  "{ \(values.keys.sorted().map { "\(tomlString($0)) = \(values[$0]!)" }.joined(separator: ", ")) }"
}

private func visibleWindowCounts() -> [pid_t: Int] {
  guard let windows = CGWindowListCopyWindowInfo(
    [.optionAll, .excludeDesktopElements], kCGNullWindowID
  ) as? [[String: Any]]
  else { return [:] }
  var counts: [pid_t: Int] = [:]
  for window in windows {
    guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
      let processID = window[kCGWindowOwnerPID as String] as? pid_t
    else { continue }
    counts[processID, default: 0] += 1
  }
  return counts
}

private func readApplications(
  running: [(identifier: String, name: String, path: String, processID: pid_t)]
) -> [SettingsApplicationOption] {
  let counts = visibleWindowCounts()
  var values: [String: SettingsApplicationOption] = [:]
  for application in running {
    values[application.identifier] = SettingsApplicationOption(
      id: application.identifier, bundleIdentifier: application.identifier,
      name: application.name, path: application.path,
      openWindowCount: counts[application.processID, default: 0]
    )
  }
  for url in installedApplicationURLs() {
    guard let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier,
      values[identifier] == nil
    else { continue }
    let info = bundle.localizedInfoDictionary ?? bundle.infoDictionary ?? [:]
    let name = info["CFBundleDisplayName"] as? String ?? info["CFBundleName"] as? String
      ?? url.deletingPathExtension().lastPathComponent
    values[identifier] = SettingsApplicationOption(
      id: identifier, bundleIdentifier: identifier, name: name, path: url.path, openWindowCount: 0
    )
  }
  return values.values.sorted {
    if ($0.openWindowCount > 0) != ($1.openWindowCount > 0) {
      return $0.openWindowCount > 0
    }
    return $0.name.localizedStandardCompare($1.name) == .orderedAscending
  }
}

private func installedApplicationURLs() -> [URL] {
  let roots = [
    URL(fileURLWithPath: "/Applications", isDirectory: true),
    URL(fileURLWithPath: "/System/Applications", isDirectory: true),
    URL(fileURLWithPath: "/System/Library/CoreServices/Applications", isDirectory: true),
    FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory),
  ]
  var applications: [URL] = []
  for root in roots where FileManager.default.fileExists(atPath: root.path) {
    guard let enumerator = FileManager.default.enumerator(
      at: root,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles, .skipsPackageDescendants]
    ) else { continue }
    while let url = enumerator.nextObject() as? URL {
      guard url.pathExtension == "app" else { continue }
      applications.append(url)
      enumerator.skipDescendants()
    }
  }
  return applications
}

public enum ScreenEdge: CaseIterable, Sendable {
  case top, right, bottom, left

  var key: String {
    switch self {
    case .top: "outer_top_gap"
    case .right: "outer_right_gap"
    case .bottom: "outer_bottom_gap"
    case .left: "outer_left_gap"
    }
  }

  func override(in layout: LayoutConfig) -> Double? {
    switch self {
    case .top: layout.outerTopGap
    case .right: layout.outerRightGap
    case .bottom: layout.outerBottomGap
    case .left: layout.outerLeftGap
    }
  }

  func override(in layout: MonitorLayoutConfig) -> Double? {
    switch self {
    case .top: layout.outerTopGap
    case .right: layout.outerRightGap
    case .bottom: layout.outerBottomGap
    case .left: layout.outerLeftGap
    }
  }

  func value(in layout: LayoutConfig) -> Double {
    override(in: layout) ?? layout.gaps
  }
}

/// Rules naming an app by its exact bundle identifier that `isInstalled` does not find. A suffix or a
/// rule without an app never counts: nothing says which app it means.
/// A rule also matches by suffix either way, as `Rule.matches` does, so one found that way in `known`
/// is installed too.
func uninstalledRuleIndices(_ rules: [Rule], known: [String] = [], isInstalled: (String) -> Bool) -> [Int] {
  let known = known.map { $0.lowercased() }
  return rules.indices.filter { index in
    guard let appID = rules[index].appID, appID.contains("."), !appID.hasPrefix("."), !appID.hasSuffix(".")
    else { return false }
    let candidate = appID.lowercased()
    return !known.contains { $0.hasSuffix(candidate) || candidate.hasSuffix($0) } && !isInstalled(appID)
  }
}

@MainActor
func applicationIsInstalled(_ bundleIdentifier: String) -> Bool {
  NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
}
