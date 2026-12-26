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
  case setMap(table: String, key: String, values: [String: String])
  case appendRule(Rule)
  case removeRule(Int)
  case moveRule(from: Int, to: Int)
  case removeTable(String)
  case renameWorkspace(from: String, to: String)
  case removeWorkspace(String)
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
  /// Told of each configuration Settings has just written to the file.
  @ObservationIgnored public var onSave: ((Config) -> Void)?

  private init() {}

  public func updateHeldShortcuts(_ accelerators: [String]) { heldShortcuts = Set(accelerators) }
  public func updateKeyboardStatus(_ message: String?) { keyboardMessage = message }
  public func updateConfiguration(_ config: Config) { lastValidConfig = config }
}

/// What the Keyboard page reads instead of the configuration. The page stays built while hidden, so it must
/// change only when something the page shows does.
struct SettingsKeyboardState {
  struct Shown: Equatable {
    let mod: String
    let modifierAliases: [String: String]
    let showsCheatsheetOnModifierHold: Bool
    let workspaceNames: [String]
    let rows: [SettingsShortcutRow]
    // The rest decides the resolution, which is not Equatable.
    private let keys: [String: String]
    private let writtenKeys: Set<String>
    private let layout: KeyboardLayout?
    private let heldByAnotherApp: Set<String>

    init(config: Config, rows: [SettingsShortcutRow], layout: KeyboardLayout?, heldByAnotherApp: Set<String>) {
      mod = config.mod
      modifierAliases = config.modifierAliases
      showsCheatsheetOnModifierHold = config.showCheatsheetOnModifierHold
      workspaceNames = config.workspaces.names
      self.rows = rows
      keys = config.keys
      writtenKeys = Set(config.keyOverrides.keys)
      self.layout = layout
      self.heldByAnotherApp = heldByAnotherApp
    }
  }

  var shown = Shown(config: Config(), rows: [], layout: nil, heldByAnotherApp: [])
  var resolution = ShortcutResolution(config: Config(), layout: nil)
  /// Tells two states apart without comparing them.
  var version = 0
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
  private(set) var keyboard = SettingsKeyboardState()
  public private(set) var ruleRows: [SettingsRuleRow] = []
  /// Cached: every shortcut row in Settings reads it on each render.
  public private(set) var shortcutRows: [SettingsShortcutRow] = []
  public private(set) var displays: [SettingsDisplayOption] = []
  public private(set) var displayNames: [String] = []
  public private(set) var message: String?
  /// Keys of the file that Defi does not read, as dotted paths.
  private(set) var unknownKeys: [String] = []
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
  @ObservationIgnored private let onSave: ((Config) -> Void)?
  @ObservationIgnored private var lastWrittenData: Data? {
    didSet { unknownKeys = lastWrittenData.map(Config.unknownKeys(in:)) ?? [] }
  }
  @ObservationIgnored private var textInputObserver: CFRunLoopObserver?
  @ObservationIgnored private var configWatcher: ConfigFileWatcher?
  @ObservationIgnored private var layoutObserver: KeyboardLayoutObserver?
  @ObservationIgnored private var systemStatusGeneration = 0
  @ObservationIgnored private var applicationsGeneration = 0

  public init(configURL: URL = Config.defaultURL, onSave: ((Config) -> Void)? = nil) {
    self.configURL = configURL
    self.onSave = onSave ?? DefiSettingsRuntimeStatus.shared.onSave
    do {
      lastWrittenData = try Self.read(configURL)
      unknownKeys = lastWrittenData.map(Config.unknownKeys(in:)) ?? []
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
    let held = DefiSettingsRuntimeStatus.shared.heldShortcuts
    shortcutResolution = ShortcutResolution(config: config, layout: keyboardLayout, heldByAnotherApp: held)
    let shown = SettingsKeyboardState.Shown(
      config: config, rows: shortcutRows, layout: keyboardLayout, heldByAnotherApp: held)
    if keyboard.shown != shown {
      keyboard = SettingsKeyboardState(
        shown: shown, resolution: shortcutResolution, version: shortcutResolutionVersion)
    }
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
    let defaultsByCommand = Dictionary(grouping: inherited.keys.sorted()) { inherited[$0] }
    var rows = config.keys.filter { normalizedMouseAccelerator($0.key, aliases: config.modifierAliases) == nil }
      .sorted { $0.key < $1.key }.map { accelerator, command in
      // A command can have two defaults, such as `mod-h` and `mod-left`: a moved one came from the disabled one.
      let defaults = defaultsByCommand[command] ?? []
      let defaultAccelerator = defaults.first { sameAccelerator($0, accelerator) }
        ?? defaults.first(where: isDisabledKey) ?? defaults.first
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
    guard configWatcher == nil else { return }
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
    let watcher = ConfigFileWatcher(configURL: configURL) { [weak self] in
      Task { @MainActor in self?.refreshExternalChanges() }
    }
    do {
      try watcher.start()
      configWatcher = watcher
    } catch {
      message = String(localized: "Could not open the configuration file: \(String(describing: error))")
    }
  }

  public func stopWatching() {
    savePendingBorderColors()
    if let textInputObserver { CFRunLoopObserverInvalidate(textInputObserver) }
    textInputObserver = nil
    settingsTextInputFocused.withLock { $0 = false }
    configWatcher?.stop()
    configWatcher = nil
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
    guard value != layout.gaps else { return }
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
    if let appID = rule.appID, !appID.isEmpty { return application(appID)?.name ?? appID }
    if let title = rule.title, !title.isEmpty { return String(localized: "Title: \(title)") }
    if let role = rule.role, !role.isEmpty { return String(localized: "Role: \(role)") }
    return String(localized: "Rule \(index + 1)")
  }

  /// The installed app a rule names by its exact bundle identifier.
  func application(_ appID: String?) -> SettingsApplicationOption? {
    guard let appID, !appID.isEmpty else { return nil }
    return applications.first { $0.bundleIdentifier.caseInsensitiveCompare(appID) == .orderedSame }
      // Apps outside the scanned folders, such as one inside Xcode, still have a name and an icon.
      ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: appID).map {
        SettingsApplicationOption(
          id: appID, bundleIdentifier: appID, name: $0.deletingPathExtension().lastPathComponent, path: $0.path,
          openWindowCount: 0)
      }
  }

  public func rulesReferencingWorkspace(_ name: String) -> [String] {
    config.rules.enumerated().compactMap { index, rule in
      rule.workspace == name ? ruleName(rule, index: index) : nil
    }
  }

  /// Writes an app's rules at once, with the named workspaces its editor created. A new rule
  /// without a display goes first among those of its app, so narrower rules after it still win.
  public func saveRules(_ edits: [SettingsRuleEdit], addingWorkspaces names: [String] = []) {
    guard edits.compactMap(\.rule).allSatisfy(validateRule) else { return }
    guard edits.contains(where: { $0.rule != nil }) else {
      message = String(localized: "Choose at least one setting for this app.")
      return
    }
    var used = Set<Int>()
    var changed: [(index: Int, rule: Rule?)] = []
    for edit in edits {
      guard let original = edit.original else { continue }
      guard let index = config.rules.indices.first(where: { config.rules[$0] == original && !used.contains($0) }) else {
        message = String(localized: "This application rule changed or was removed in the configuration file.")
        return
      }
      used.insert(index)
      changed.append((index, edit.rule))
    }
    var operations: [SettingsTOMLOperation] = []
    let newNames = names.filter { !config.workspaces.names.contains($0) }
    if !newNames.isEmpty {
      operations.append(
        .set(table: "workspaces", key: "names", value: tomlStrings(config.workspaces.names + newNames)))
    }
    for (index, rule) in changed { if let rule { operations += ruleOperations(rule, at: index) } }
    let removed = changed.filter { $0.rule == nil }.map(\.index).sorted(by: >)
    operations += removed.map { .removeRule($0) }
    var count = config.rules.count - removed.count
    for edit in edits where edit.original == nil {
      guard let rule = edit.rule else { continue }
      operations.append(.appendRule(rule))
      if rule.monitor == nil, let first = used.min(), first < count {
        operations.append(.moveRule(from: count, to: first))
      }
      count += 1
    }
    if operations.isEmpty { message = nil } else { save(operations) }
  }

  /// The trimmed name when it can name a new workspace; else explains why in `message`.
  func newWorkspaceName(_ rawName: String) -> String? { validatedNewWorkspaceName(rawName) }

  public func removeRules(at indices: [Int]) {
    let valid = Set(indices.filter(config.rules.indices.contains))
    guard !valid.isEmpty else { return }
    // Last first, so each removal leaves the earlier indices in place.
    save(valid.sorted(by: >).map { .removeRule($0) })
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
    save([.setMap(table: "workspaces", key: "icons", values: icons.mapValues(tomlString))])
  }

  private func validatedNewWorkspaceName(_ rawName: String, unchangedFrom oldName: String? = nil) -> String? {
    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed != oldName else { return nil }
    do {
      return try config.validatedWorkspaceName(trimmed, renaming: oldName)
    } catch .exists(let name) {
      message = String(localized: "A workspace named ‘\(name)’ already exists.")
    } catch {
      message = String(localized: "Workspace names cannot contain spaces or use Defi’s reserved prefix.")
    }
    return nil
  }

  public func renameWorkspace(_ oldName: String, to rawName: String) {
    guard config.workspaces.names.contains(oldName),
      let name = validatedNewWorkspaceName(rawName, unchangedFrom: oldName)
    else { return }
    save([.renameWorkspace(from: oldName, to: name)])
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
      .setMap(table: "workspaces", key: "monitor_ids", values: tomlMonitorIDs(monitorIDs)),
      .setMap(table: "workspaces", key: "monitors", values: positions.mapValues(String.init)),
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
      .setMap(table: "workspaces", key: "monitor_ids", values: tomlMonitorIDs(monitorIDs))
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
      .setMap(table: "workspaces", key: "monitor_ids", values: tomlMonitorIDs(monitorIDs))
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
      .setMap(table: "workspaces", key: "monitors", values: positions.mapValues(String.init)),
      .setMap(table: "workspaces", key: "monitor_ids", values: tomlMonitorIDs(monitorIDs)),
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
    let shortcutReferences = config.shortcutsReferencingWorkspace(name)
    guard shortcutReferences.isEmpty else {
      message = String(localized: "These shortcuts still refer to ‘\(name)’: \(shortcutReferences.joined(separator: ", ")). Change them before deleting the workspace.")
      return
    }
    save([.removeWorkspace(name)])
  }

  public func saveMouseBinding(_ original: String?, accelerator: String, command: String) {
    let written = accelerator.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let normalized = normalizedMouseAccelerator(written, aliases: config.modifierAliases) else {
      message = String(localized: "Record a middle or additional mouse button.")
      return
    }
    if let conflict = config.mouseBindings.first(where: {
      $0.key != original && normalizedMouseAccelerator($0.key, aliases: config.modifierAliases) == normalized
    })?.value {
      message = String(localized: "This shortcut is already used by ‘\(conflict)’. Choose another combination.")
      return
    }
    var operations: [SettingsTOMLOperation] = []
    if let original, original != written { operations.append(.set(table: "keys", key: original, value: nil)) }
    operations.append(.set(table: "keys", key: written,
      value: tomlString(command.trimmingCharacters(in: .whitespacesAndNewlines))))
    save(operations)
  }

  public func removeMouseBinding(_ accelerator: String) {
    set(table: "keys", key: accelerator, value: nil)
  }

  public func moveShortcut(_ row: SettingsShortcutRow, to rawAccelerator: String) {
    let accelerator = rawAccelerator.trimmingCharacters(in: .whitespacesAndNewlines)
    if !accelerator.isEmpty { saveShortcut(row, accelerator: accelerator, command: row.command) }
  }

  /// False when the shortcut was refused; `message` says why.
  @discardableResult
  public func saveShortcut(_ row: SettingsShortcutRow?, accelerator rawAccelerator: String, command rawCommand: String) -> Bool {
    let accelerator = normalizedAccelerator(rawAccelerator.lowercased(), aliases: config.modifierAliases)
      ?? rawAccelerator.lowercased()
    let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !command.isEmpty else { message = String(localized: "Choose a command for this shortcut."); return false }
    if let conflict = config.keys.first(where: {
      sameAccelerator($0.key, accelerator) && $0.key != row?.accelerator
    })?.value ?? chordConflict(accelerator, excluding: row?.accelerator) {
      message = String(localized: "This shortcut is already used by ‘\(conflict)’. Choose another combination.")
      return false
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
    return message == nil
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
    guard rule.hasActions else {
      message = String(localized: "Choose at least one action for this application rule.")
      return false
    }
    return true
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

  private func apply(_ operation: SettingsTOMLOperation, to document: inout LosslessTOMLDocument) {
    switch operation {
    case .set(let table, let key, let value, let occurrence):
      document.set(table: table, key: key, value: value, occurrence: occurrence)
    case .setMap(let table, let key, let values):
      document.setMap(table: table, key: key, values: values)
    case .appendRule(let rule):
      document.appendArrayTable("rules", values: ruleValues(rule))
    case .removeRule(let index):
      document.removeArrayTable("rules", occurrence: index)
    case .moveRule(let from, let to):
      document.moveArrayTable("rules", from: from, to: to)
    case .removeTable(let table):
      document.removeTable(table)
    case .renameWorkspace(let oldName, let name):
      // Validated before it is queued.
      _ = try? document.renameWorkspace(oldName, to: name, in: config)
    case .removeWorkspace(let name):
      try? document.removeWorkspace(name, in: config, clearingRules: true)
    }
  }

  private func save(_ operations: [SettingsTOMLOperation]) {
    do {
      let baseData = try Self.read(configURL)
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
      let latestData = try Self.read(configURL)
      guard latestData == baseData else {
        refreshExternalChanges()
        message = String(localized: "The configuration changed outside Settings. Review the updated values and try again.")
        return
      }
      try FileManager.default.createDirectory(
        at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true
      )
      // An atomic write to the link itself would replace it with a plain file.
      try updatedData.write(to: configURL.resolvingSymlinksInPath(), options: .atomic)
      lastWrittenData = updatedData
      config = updatedConfig
      message = nil
      onSave?(updatedConfig)
      return
    } catch {
      message = String(localized: "Settings could not be saved: \(String(describing: error))")
    }
  }

  private struct UnreadableConfiguration: Error, CustomStringConvertible {
    let description: String
  }

  /// The file's bytes, or nil when it does not exist. An unreadable file throws, so it is never taken for a missing one and replaced.
  private static func read(_ url: URL) throws -> Data? {
    do {
      return try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      throw UnreadableConfiguration(description: error.localizedDescription)
    }
  }

  func refreshExternalChanges() {
    let currentData: Data?
    do {
      currentData = try Self.read(configURL)
    } catch {
      message = String(localized: "The configuration file is invalid. Defi keeps its last valid settings. \(String(describing: error))")
      return
    }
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
