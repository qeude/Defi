import DefiConfig
import DefiCore
import DefiModel
import DefiRuntime

func wid(_ raw: UInt64) -> WindowID { WindowID(rawValue: raw) }
func mid(_ raw: UInt64) -> MonitorID { MonitorID(rawValue: raw) }

/// The workspaces that hold a window: more than one lays it out twice, which stops the daemon.
func homes(of windowID: WindowID, in state: RuntimeState) -> [WorkspaceID] {
  state.monitors.flatMap(\.workspaces).filter {
    ($0.columns.flatMap(\.windows) + $0.floatingWindows + ($0.scratchpadWindows ?? [])).contains(windowID)
  }.map(\.id)
}

func makeSingleMonitorState(
  _ monitorID: MonitorID = MonitorID(rawValue: 1),
  config: Config = Config()
) -> RuntimeState {
  var state = RuntimeState(config: config)
  state.attachMonitor(monitorID)
  return state
}

func testWindow(
  _ rawID: UInt64,
  appID: String = "app",
  title: String? = nil,
  frame: Rect = Rect(x: 0, y: 0, width: 500, height: 700),
  role: String? = nil,
  subrole: String? = nil,
  processID: Int32? = nil,
  transientOwnerID: WindowID? = nil,
  isModal: Bool = false,
  monitorID: MonitorID? = MonitorID(rawValue: 1),
  floating: Bool = false,
  floatingOrigin: FloatingOrigin? = nil,
  forceTiling: Bool = false,
  intrinsicSize: Bool = false,
  minimumTiledWidth: Double? = nil,
  maximumTiledWidth: Double? = nil,
  minimumTiledHeight: Double? = nil,
  maximumTiledHeight: Double? = nil
) -> Window {
  Window(
    id: WindowID(rawValue: rawID),
    appID: appID,
    title: title ?? "Window \(rawID)",
    frame: frame,
    role: role,
    subrole: subrole,
    processID: processID,
    transientOwnerID: transientOwnerID,
    isModal: isModal,
    monitorID: monitorID,
    floating: floating,
    floatingOrigin: floatingOrigin,
    forceTiling: forceTiling,
    intrinsicSize: intrinsicSize,
    minimumTiledWidth: minimumTiledWidth,
    maximumTiledWidth: maximumTiledWidth,
    maximumTiledHeight: maximumTiledHeight,
    minimumTiledHeight: minimumTiledHeight
  )
}

func makeTwoMonitorState(
  sourceID: MonitorID = MonitorID(rawValue: 1),
  targetID: MonitorID = MonitorID(rawValue: 2),
  config: Config = Config(workspaces: WorkspacesConfig(names: ["dev"]))
) -> RuntimeState {
  var state = RuntimeState(config: config)
  state.attachMonitor(sourceID)
  state.attachMonitor(targetID)
  return state
}

func makeRuntimeState(
  windowCount: Int,
  monitorID: MonitorID = MonitorID(rawValue: 1),
  config: Config = Config(),
  appID: (Int) -> String = { _ in "editor" },
  windowFrame: Rect = Rect(x: 0, y: 0, width: 784, height: 684),
  minimumTiledHeight: Double? = nil
) throws -> RuntimeState {
  var state = RuntimeState(config: config)
  state.attachMonitor(monitorID)
  for rawID in 1...windowCount {
    let window = testWindow(
      UInt64(rawID), appID: appID(rawID), frame: windowFrame,
      monitorID: monitorID, minimumTiledHeight: minimumTiledHeight
    )
    try discoverWindow(window, decision: RuleDecision(followFocus: true), isNativelyFocused: true, state: &state)
  }
  return state
}

func layoutFrames(
  for workspace: Workspace,
  in state: RuntimeState,
  viewport: Rect,
  settings: LayoutSettings? = nil
) -> [WindowID: Rect] {
  Dictionary(
    uniqueKeysWithValues: computeLayout(
      workspace: workspace,
      viewport: viewport,
      windows: workspace.columns.flatMap(\.windows).compactMap { state.windows[$0] },
      settings: settings ?? state.layout
    ).map { ($0.windowID, $0.frame) }
  )
}
