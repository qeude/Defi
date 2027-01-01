import Darwin
import DefiCore
import DefiModel
import Foundation

/// How long a client waits for a response before the socket read fails. A daemon that
/// defers a reply must answer inside this budget; `DeferredCommandReply` derives its own
/// deadline from it.
public let ipcResponseTimeoutSeconds = 2.0

public struct CommandRequest: Codable, Equatable, Sendable {
  public let command: String
  public let monitorIndex: Int?

  public init(command: String, monitorIndex: Int? = nil) {
    self.command = command
    self.monitorIndex = monitorIndex
  }
}

public struct WorkspaceStateSnapshot: Codable, Equatable, Sendable {
  public let version: Int
  public let focusedMonitorID: UInt64?
  public let monitors: [MonitorWorkspaceSnapshot]
  /// The Overview panel is open.
  public let overviewOpen: Bool

  public init(
    version: Int = 2,
    focusedMonitorID: UInt64?,
    monitors: [MonitorWorkspaceSnapshot],
    overviewOpen: Bool = false
  ) {
    self.version = version
    self.focusedMonitorID = focusedMonitorID
    self.monitors = monitors
    self.overviewOpen = overviewOpen
  }
}

public struct MonitorWorkspaceSnapshot: Codable, Equatable, Sendable {
  public let id: UInt64
  public let display: Int
  public let focused: Bool
  public let activeWorkspace: String
  public let workspaces: [WorkspaceSnapshot]
  /// The active workspace shows at least one scratchpad window.
  public let scratchpadShown: Bool
  /// The display's name and frames; only `list-workspaces --json` reports geometry.
  public var name: String? = nil
  public var frame: Rect? = nil
  /// The area columns fill: the frame less the menu bar, Dock, and reserved edges.
  public var visibleFrame: Rect? = nil

  public init(
    id: UInt64,
    display: Int,
    focused: Bool,
    activeWorkspace: String,
    workspaces: [WorkspaceSnapshot],
    scratchpadShown: Bool = false
  ) {
    self.id = id
    self.display = display
    self.focused = focused
    self.activeWorkspace = activeWorkspace
    self.workspaces = workspaces
    self.scratchpadShown = scratchpadShown
  }
}

public struct WorkspaceSnapshot: Codable, Equatable, Sendable {
  public let id: String
  public let position: Int
  public let name: String?
  public let icon: String?
  public let kind: WorkspaceKind
  public let active: Bool
  public let windowCount: Int
  public let occupied: Bool
  public let applications: [String]
  public let focusedApplication: String?
  /// The selected window on an active workspace, if any.
  public let selectedWindowID: UInt64?
  public let windows: [WorkspaceWindowSnapshot]
  public var columns: [ColumnSnapshot] = []
  /// How far the strip is scrolled, in points; only `list-workspaces --json` reports it.
  public var scrollOffset: Double? = nil

  public init(
    id: String,
    position: Int,
    name: String?,
    kind: WorkspaceKind,
    active: Bool,
    windowCount: Int,
    applications: [String],
    focusedApplication: String?,
    icon: String? = nil,
    selectedWindowID: UInt64?,
    windows: [WorkspaceWindowSnapshot]
  ) {
    self.id = id
    self.position = position
    self.name = name
    self.icon = icon
    self.kind = kind
    self.active = active
    self.windowCount = windowCount
    self.occupied = windowCount > 0
    self.applications = applications
    self.focusedApplication = focusedApplication
    self.selectedWindowID = selectedWindowID
    self.windows = windows
  }
}

public struct ColumnSnapshot: Codable, Equatable, Sendable {
  /// 1-based, like `column` in window entries.
  public let index: Int
  public let windows: [UInt64]
  /// A share of the usable width, or points of window width.
  public let widthFraction: Double?
  public let widthPoints: Double?
  /// 1-based row of the column's selected window, or of the shown tab.
  public let focusedRow: Int
  public let tabbed: Bool
  /// `left` or `right` for the pinned column.
  public let pinned: String?
}

/// Display frames and scroll offsets that `list-workspaces --json` adds to the snapshot.
public struct WorkspaceGeometry: Sendable {
  public let names: [MonitorID: String]
  public let frames: [MonitorID: Rect]
  public let visibleFrames: [MonitorID: Rect]

  public init(names: [MonitorID: String], frames: [MonitorID: Rect], visibleFrames: [MonitorID: Rect]) {
    self.names = names
    self.frames = frames
    self.visibleFrames = visibleFrames
  }
}

public struct WorkspaceWindowSnapshot: Codable, Equatable, Sendable {
  public let id: UInt64
  public let appID: String
  /// 1-based column and row in the strip; nil for floating windows.
  public let column: Int?
  public let row: Int?
  public let floating: Bool
  /// In the scratchpad, shown as a floating window or parked until the scratchpad shows.
  public let scratchpad: Bool
  /// In a pinned column. One shown on every workspace is listed under the active one.
  public let pinned: Bool
  public let selected: Bool
  public let nativeFullscreen: Bool
  /// In a tabbed column: "shown" for the tab on screen, "hidden" for the others.
  public var tab: String? = nil
  /// The column's width, as `set-column-width` takes it; nil for floating windows.
  public var columnWidth: String? = nil
  /// The share of a stacked column the window asks for, as `set-window-height` takes it.
  public var windowHeight: String? = nil
  /// `left` or `right` in the pinned column, as `pin-column` takes it.
  public var pinEdge: String? = nil
  /// `display` when the pinned column shows on every workspace, `workspace` when on its own only.
  public var pinScope: String? = nil
}

public func makeWorkspaceStateSnapshot(
  monitors: [Monitor],
  windows: [WindowID: Window],
  displayOrder: [MonitorID],
  focusedMonitorID: MonitorID?,
  workspaceIcons: [String: String] = [:],
  nativeFullscreenWindowIDs: Set<WindowID> = [],
  scratchpadWindowIDs: Set<WindowID> = [],
  overviewOpen: Bool = false,
  layout: (MonitorID) -> LayoutSettings = { _ in LayoutSettings() },
  geometry: WorkspaceGeometry? = nil
) -> WorkspaceStateSnapshot {
  WorkspaceStateSnapshot(
    focusedMonitorID: focusedMonitorID?.rawValue,
    monitors: orderedMonitors(monitors, displayOrder: displayOrder).map { display, monitor in
      let activeWorkspace = monitor.workspaces.first { $0.id == monitor.activeWorkspace }
      let scratchpadShown =
        !scratchpadWindowIDs.isEmpty
        && activeWorkspace?.floatingWindows.contains(where: scratchpadWindowIDs.contains) == true
      return MonitorWorkspaceSnapshot(
        id: monitor.id.rawValue,
        display: display,
        focused: monitor.id == focusedMonitorID,
        activeWorkspace: monitor.activeWorkspace.rawValue,
        workspaces: monitor.workspaces.enumerated().map { offset, workspace in
          let active = workspace.id == monitor.activeWorkspace
          let selectedWindow =
            active ? workspace.selectedWindowID.flatMap { windows[$0] } : nil
          let settings = layout(monitor.id)
          let presentations = workspaceWindowPresentations(
            workspace, nativeFullscreenWindowIDs: nativeFullscreenWindowIDs, settings: settings)
          var workspaceWindows: [WorkspaceWindowSnapshot] = []
          forEachWorkspaceWindow(in: workspace) { windowID, column, row in
            guard let window = windows[windowID] else { return }
            let presentation = presentations[windowID]
            workspaceWindows.append(WorkspaceWindowSnapshot(
              id: windowID.rawValue, appID: window.appID, column: column, row: row,
              floating: column == nil, scratchpad: scratchpadWindowIDs.contains(windowID),
              pinned: presentation?.pinEdge != nil,
              selected: windowID == selectedWindow?.id,
              nativeFullscreen: nativeFullscreenWindowIDs.contains(windowID),
              tab: presentation?.tab,
              columnWidth: presentation?.columnWidth,
              windowHeight: presentation?.windowHeight,
              pinEdge: presentation?.pinEdge,
              pinScope: presentation?.pinScope
            ))
          }
          // The display's pinned columns and the scratchpad ride every workspace, so they occupy none.
          let occupyingWindows = workspaceWindows.filter { $0.pinScope != "display" && !$0.scratchpad }
          var snapshot = WorkspaceSnapshot(
            id: workspace.id.rawValue,
            position: offset + 1,
            name: workspace.name,
            kind: workspace.kind,
            active: active,
            windowCount: occupyingWindows.count,
            applications: Array(Set(occupyingWindows.map(\.appID))).sorted(),
            focusedApplication: selectedWindow?.appID,
            icon: workspace.name.flatMap { workspaceIcons[$0] },
            selectedWindowID: selectedWindow?.id.rawValue,
            windows: workspaceWindows
          )
          snapshot.columns = workspace.columns.enumerated().map { offset, column in
            var fraction: Double?, points: Double?
            switch column.width {
            case .fraction(let value): fraction = value
            case .pixels(let value): points = windowPoints(value, in: column, settings: settings)
            }
            return ColumnSnapshot(
              index: offset + 1, windows: column.windows.map(\.rawValue),
              widthFraction: fraction, widthPoints: points, focusedRow: column.focusedWindow + 1,
              tabbed: column.isTabbed, pinned: column.pin?.edgeName)
          }
          if geometry != nil { snapshot.scrollOffset = workspace.targetScrollOffset }
          return snapshot
        },
        scratchpadShown: scratchpadShown
      )
      .withGeometry(geometry, monitorID: monitor.id)
    },
    overviewOpen: overviewOpen
  )
}

extension MonitorWorkspaceSnapshot {
  func withGeometry(_ geometry: WorkspaceGeometry?, monitorID: MonitorID) -> MonitorWorkspaceSnapshot {
    guard let geometry else { return self }
    var snapshot = self
    snapshot.name = geometry.names[monitorID]
    snapshot.frame = geometry.frames[monitorID]
    snapshot.visibleFrame = geometry.visibleFrames[monitorID]
    return snapshot
  }
}

/// What a workspace's columns add to each of their windows beyond its placement.
struct WorkspaceWindowPresentation {
  let tab: String?
  let columnWidth: String
  let windowHeight: String?
  let pinEdge: String?
  let pinScope: String?
}

func workspaceWindowPresentations(
  _ workspace: Workspace, nativeFullscreenWindowIDs: Set<WindowID>, settings: LayoutSettings
) -> [WindowID: WorkspaceWindowPresentation] {
  var result: [WindowID: WorkspaceWindowPresentation] = [:]
  for column in workspace.columns {
    let width = switch column.width {
    case .fraction(let value): commandNumber(value * 100) + "%"
    case .pixels(let value): commandNumber(windowPoints(value, in: column, settings: settings))
    }
    // The windows height commands act on: a tab or a lone window fills the column.
    let stack = column.isTabbed ? [] : column.windows.filter { !nativeFullscreenWindowIDs.contains($0) }
    let shares = stack.count > 1
      ? stackWindowShares(
        stack, proportions: column.windowHeights, windowsByID: [:], viewport: nil, settings: settings) : []
    let heights = Dictionary(zip(stack, shares), uniquingKeysWith: { first, _ in first })
    for (row, windowID) in column.windows.enumerated() {
      result[windowID] = WorkspaceWindowPresentation(
        tab: column.isTabbed ? (row == column.focusedWindow ? "shown" : "hidden") : nil,
        columnWidth: width,
        windowHeight: heights[windowID].map { commandNumber($0 * 100) + "%" },
        pinEdge: column.pin?.edgeName,
        pinScope: column.pin.map { $0.staysOnWorkspace ? "workspace" : "display" })
    }
  }
  return result
}

/// The window width `set-column-width` takes; a stored point width includes the column's gaps.
private func windowPoints(_ stored: Double, in column: Column, settings: LayoutSettings) -> Double {
  withoutRoundingNoise(stored - columnHorizontalGaps(column, settings: settings))
}

/// `55`, not `55.00000000000001`.
private func withoutRoundingNoise(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }

/// Digits a size command parses back.
private func commandNumber(_ value: Double) -> String {
  let rounded = withoutRoundingNoise(value)
  return rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(rounded)
}

/// Monitors in AppKit display order, each with its 1-based display index.
func orderedMonitors(
  _ monitors: [Monitor],
  displayOrder: [MonitorID]
) -> [(display: Int, monitor: Monitor)] {
  let monitorByID = Dictionary(uniqueKeysWithValues: monitors.map { ($0.id, $0) })
  let orderedIDs =
    displayOrder.filter { monitorByID[$0] != nil }
    + monitors.map(\.id).filter { displayOrder.contains($0) == false }
  return orderedIDs.enumerated().compactMap { offset, monitorID in
    monitorByID[monitorID].map { (offset + 1, $0) }
  }
}

func forEachWorkspaceWindow(
  in workspace: Workspace,
  _ visit: (WindowID, Int?, Int?) -> Void
) {
  for (columnOffset, column) in workspace.columns.enumerated() {
    for (rowOffset, windowID) in column.windows.enumerated() {
      visit(windowID, columnOffset + 1, rowOffset + 1)
    }
  }
  for windowID in workspace.floatingWindows + (workspace.scratchpadWindows ?? []) {
    visit(windowID, nil, nil)
  }
}

public struct CommandResponse: Codable, Equatable, Sendable {
  public let ok: Bool
  public let message: String
  /// A stable name for a failure, such as `not-found` or `timeout`; absent from older daemons.
  public var code: String?

  public init(ok: Bool, message: String, code: String? = nil) {
    self.ok = ok
    self.message = message
    self.code = code
  }

  public static func success(_ message: String = "ok") -> CommandResponse {
    CommandResponse(ok: true, message: message)
  }

  public static func failure(_ message: String, code: String = "failed") -> CommandResponse {
    CommandResponse(ok: false, message: message, code: code)
  }
}

/// Bumped when a client needs to know a daemon understands new verbs or fields.
public let ipcProtocolVersion = 2

/// What `version` reports, for the daemon and the CLI alike.
public struct VersionInfo: Codable, Equatable, Sendable {
  public let version: String
  public let build: String?
  public let commit: String?
  public let protocolVersion: Int

  public init(bundle: Bundle = .main) {
    version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    commit = bundle.object(forInfoDictionaryKey: "DefiGitCommit") as? String
    protocolVersion = ipcProtocolVersion
  }

  public var description: String {
    [version + (build.map { "+\($0)" } ?? ""), commit.map { "(\($0))" }].compactMap(\.self).joined(separator: " ")
  }
}

private let maximumIPCRequestBytes = 65_536
/// Large enough for `list-windows --json` with hundreds of long titles.
let maximumIPCResponseBytes = 4 << 20

public let subscribeCommand = "subscribe"

func encodedResponseForIPC(_ response: CommandResponse) throws -> Data {
  let encoder = JSONEncoder()
  let encoded = try encoder.encode(response)
  guard encoded.count > maximumIPCResponseBytes else { return encoded }
  return try encoder.encode(CommandResponse.failure("IPC response too large"))
}

public enum IPCError: Error, CustomStringConvertible, Sendable {
  case invalidSocketPath
  case systemCall(String, Int32)
  case invalidResponse
  case requestTooLarge
  case readTimeout
  case rejected(String)

  public var description: String {
    switch self {
    case .invalidSocketPath:
      "invalid Unix socket path"
    case .systemCall(let name, let code):
      "\(name) failed: \(String(cString: strerror(code)))"
    case .invalidResponse:
      "invalid daemon response"
    case .requestTooLarge:
      "IPC request too large"
    case .readTimeout:
      "IPC request read timed out"
    case .rejected(let message):
      message
    }
  }
}

public enum SocketPath {
  public static var defaultURL: URL {
    URL(filePath: NSTemporaryDirectory())
      .appending(path: "defi-\(getuid()).sock")
  }
}

public enum DaemonLockPath {
  public static var defaultURL: URL {
    URL(filePath: NSTemporaryDirectory())
      .appending(path: "defi-\(getuid()).lock")
  }

  /// A stopping daemon closes its socket before it restores the displays; the kernel
  /// releases this lock only when the process exits.
  public static func isHeld(at url: URL = defaultURL) -> Bool {
    let descriptor = open(url.path, O_RDONLY)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
    flock(descriptor, LOCK_UN)
    return false
  }
}

public final class UnixSocketServer: @unchecked Sendable {
  public let url: URL
  private let descriptor: Int32

  public var listeningFileDescriptor: Int32 { descriptor }

  public init(url: URL = SocketPath.defaultURL) throws {
    self.url = url
    descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else {
      throw IPCError.systemCall("socket", errno)
    }

    do {
      try configureNoSigPipe(descriptor)
      unlink(url.path)
      try withSocketAddress(path: url.path) { address, length in
        guard bind(descriptor, address, length) == 0 else {
          throw IPCError.systemCall("bind", errno)
        }
      }
      guard listen(descriptor, 16) == 0 else {
        throw IPCError.systemCall("listen", errno)
      }
      let flags = fcntl(descriptor, F_GETFL)
      guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
        throw IPCError.systemCall("fcntl", errno)
      }
    } catch {
      Darwin.close(descriptor)
      throw error
    }
  }

  deinit {
    Darwin.close(descriptor)
    removeSocketFile()
  }

  public func removeSocketFile() {
    unlink(url.path)
  }

  @discardableResult
  public func poll(
    on clientQueue: DispatchQueue? = nil,
    handler: @escaping @Sendable (CommandRequest) -> CommandResponse,
    completion: (@Sendable (CommandRequest) -> Void)? = nil,
    subscriber: (@Sendable (Int32) -> Void)? = nil
  ) throws -> Bool {
    let client = accept(descriptor, nil, nil)
    if client < 0 {
      if errno == EAGAIN || errno == EWOULDBLOCK {
        return false
      }
      throw IPCError.systemCall("accept", errno)
    }
    do {
      try configureNoSigPipe(client)
      try configureBlocking(client)
      try configureTimeouts(client)
    } catch {
      Darwin.close(client)
      throw error
    }
    if let clientQueue {
      clientQueue.async {
        try? self.serve(client, handler: handler, completion: completion, subscriber: subscriber)
      }
    } else {
      try serve(client, handler: handler, completion: completion, subscriber: subscriber)
    }
    return true
  }

  private func serve(
    _ client: Int32,
    handler: @Sendable (CommandRequest) -> CommandResponse,
    completion: (@Sendable (CommandRequest) -> Void)?,
    subscriber: (@Sendable (Int32) -> Void)?
  ) throws {
    var handedOff = false
    defer { if !handedOff { Darwin.close(client) } }
    var completedRequest: CommandRequest?
    defer {
      if let completedRequest {
        completion?(completedRequest)
      }
    }
    do {
      let requestData = try readLine(from: client, limit: maximumIPCRequestBytes)
      let request = try JSONDecoder().decode(CommandRequest.self, from: requestData)
      if request.command == subscribeCommand, let subscriber {
        handedOff = true
        subscriber(client)
        return
      }
      completedRequest = request
      var data = try encodedResponseForIPC(handler(request))
      data.append(0x0A)
      try writeAll(data, to: client)
    } catch {
      var data = try encodedResponseForIPC(
        CommandResponse.failure(String(describing: error))
      )
      data.append(0x0A)
      try writeAll(data, to: client)
    }
  }
}

/// How long the daemon may take to answer this command line; a few verbs wait on purpose.
public func replyTimeoutSeconds(for command: String) -> Double {
  switch try? parseVerb(command) {
  case .daemon(.waitIdle(let seconds)): seconds + 1
  case .daemon(.checkForUpdates): 30
  default: ipcResponseTimeoutSeconds
  }
}

public func sendCommand(
  _ command: String,
  monitorIndex: Int? = nil,
  to url: URL = SocketPath.defaultURL
) throws -> CommandResponse {
  let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else {
    throw IPCError.systemCall("socket", errno)
  }
  defer { Darwin.close(descriptor) }

  try connectAndSend(
    CommandRequest(command: command, monitorIndex: monitorIndex),
    on: descriptor, to: url, readTimeout: replyTimeoutSeconds(for: command)
  )
  let responseData = try readLine(from: descriptor, limit: maximumIPCResponseBytes)
  guard let response = try? JSONDecoder().decode(CommandResponse.self, from: responseData) else {
    throw IPCError.invalidResponse
  }
  return response
}

public func subscribeToEvents(
  to url: URL = SocketPath.defaultURL,
  output: (Data) -> Void
) throws {
  let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else {
    throw IPCError.systemCall("socket", errno)
  }
  defer { Darwin.close(descriptor) }
  try connectAndSend(
    CommandRequest(command: subscribeCommand), on: descriptor, to: url, readTimeout: nil
  )
  // A daemon without the stream answers with one failed command response.
  var firstLine: Data? = Data()
  var buffer = [UInt8](repeating: 0, count: 65_536)
  while true {
    let count = Darwin.read(descriptor, &buffer, buffer.count)
    if count < 0, errno == EINTR { continue }
    if count < 0 { throw IPCError.systemCall("read", errno) }
    if count == 0 { return }
    let chunk = Data(buffer[..<count])
    guard var line = firstLine else {
      output(chunk)
      continue
    }
    line.append(chunk)
    guard let newline = line.firstIndex(of: 0x0A) else {
      guard line.count <= maximumIPCResponseBytes else { throw IPCError.invalidResponse }
      firstLine = line
      continue
    }
    if let response = try? JSONDecoder().decode(CommandResponse.self, from: line[..<newline]) {
      throw IPCError.rejected(response.message)
    }
    firstLine = nil
    output(line)
  }
}

private func connectAndSend(
  _ request: CommandRequest,
  on descriptor: Int32,
  to url: URL,
  readTimeout: Double?
) throws {
  try configureNoSigPipe(descriptor)
  try withSocketAddress(path: url.path) { address, length in
    guard connect(descriptor, address, length) == 0 else {
      throw IPCError.systemCall("connect", errno)
    }
  }
  // Before the write: once the daemon has replied and closed, setsockopt fails.
  if let readTimeout { try configureTimeouts(descriptor, seconds: readTimeout) }
  var data = try JSONEncoder().encode(request)
  data.append(0x0A)
  try writeAll(data, to: descriptor)
}

private func withSocketAddress<Result>(
  path: String,
  body: (UnsafePointer<sockaddr>, socklen_t) throws -> Result
) throws -> Result {
  let bytes = Array(path.utf8)
  var address = sockaddr_un()
  let capacity = MemoryLayout.size(ofValue: address.sun_path)
  guard bytes.count + 1 <= capacity else {
    throw IPCError.invalidSocketPath
  }
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) { buffer in
    buffer.initializeMemory(as: UInt8.self, repeating: 0)
    buffer.copyBytes(from: bytes)
  }
  return try withUnsafePointer(to: &address) {
    try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
}

private func readLine(from descriptor: Int32, limit: Int) throws -> Data {
  var data = Data()
  var buffer = [UInt8](repeating: 0, count: 4_096)
  while data.count <= limit {
    let count = Darwin.read(descriptor, &buffer, buffer.count)
    if count < 0 {
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK {
        throw IPCError.readTimeout
      }
      throw IPCError.systemCall("read", errno)
    }
    if count == 0 { break }
    if let newline = buffer[..<count].firstIndex(of: 0x0A) {
      data.append(contentsOf: buffer[..<newline])
      return data
    }
    data.append(contentsOf: buffer[..<count])
  }
  guard data.count <= limit else {
    throw IPCError.requestTooLarge
  }
  return data
}

func configureNoSigPipe(_ descriptor: Int32) throws {
  var enabled: Int32 = 1
  guard
    setsockopt(
      descriptor,
      SOL_SOCKET,
      SO_NOSIGPIPE,
      &enabled,
      socklen_t(MemoryLayout<Int32>.size)
    ) == 0
  else {
    throw IPCError.systemCall("setsockopt", errno)
  }
}

func configureBlocking(_ descriptor: Int32) throws {
  let flags = fcntl(descriptor, F_GETFL)
  guard flags >= 0, fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) == 0 else {
    throw IPCError.systemCall("fcntl", errno)
  }
}

/// A blocked write then fails with EAGAIN, so a peer that stops reading cannot hang the writer.
func configureTimeouts(_ descriptor: Int32, seconds: Double = ipcResponseTimeoutSeconds) throws {
  var timeout = timeval(
    tv_sec: __darwin_time_t(seconds),
    tv_usec: __darwin_suseconds_t((seconds - seconds.rounded(.down)) * 1_000_000)
  )
  for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
    guard
      setsockopt(descriptor, SOL_SOCKET, option, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0
    else {
      throw IPCError.systemCall("setsockopt", errno)
    }
  }
}

func writeAll(_ data: Data, to descriptor: Int32) throws {
  try data.withUnsafeBytes { rawBuffer in
    guard let baseAddress = rawBuffer.baseAddress else { return }
    var written = 0
    while written < rawBuffer.count {
      let count = Darwin.write(
        descriptor,
        baseAddress.advanced(by: written),
        rawBuffer.count - written
      )
      if count < 0 {
        if errno == EINTR { continue }
        throw IPCError.systemCall("write", errno)
      }
      written += count
    }
  }
}
