import CDefi
import DefiCore
import DefiModel
import Foundation

/// SplitMix64, so a seed names the same cases on every run.
struct Random: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
  mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
  /// Whole points most of the time, as macOS reports them.
  mutating func points(_ range: ClosedRange<Double>) -> Double {
    let value = Double.random(in: range, using: &self)
    return chance(0.8) ? value.rounded() : value
  }
  mutating func rect(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>, _ w: ClosedRange<Double>, _ h: ClosedRange<Double>) -> Rect {
    Rect(x: points(x), y: points(y), width: points(w), height: points(h))
  }
}

func numbers(_ r: Rect) -> [Double] { [r.x, r.y, r.width, r.height] }

/// How many cases reached each branch worth reaching, so agreement on trivial layouts cannot pass.
var coverage: [String: Int] = [:]
@MainActor func cover(_ name: String, _ hit: Bool) { if hit { coverage[name, default: 0] += 1 } }

func trapped(_ what: String) -> Never { fail("Blood trapped (\(blood_last_trap_code())) in \(what)") }
func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

struct LayoutCase {
  var workspace: Workspace
  var viewport: Rect
  var windows: [Window]
  var settings: LayoutSettings

  init(_ random: inout Random) {
    settings = LayoutSettings()
    if random.chance(0.6) {
      let gaps = (0..<6).map { _ in random.chance(0.05) ? -4 : random.points(0...40) }
      settings.innerHorizontalGap = gaps[0]; settings.innerVerticalGap = gaps[1]
      settings.outerTopGap = gaps[2]; settings.outerRightGap = gaps[3]
      settings.outerBottomGap = gaps[4]; settings.outerLeftGap = gaps[5]
    }
    viewport = random.rect(-3_000...3_000, -1_500...1_500, 600...3_840, 200...2_160)
    var next: UInt64 = 1
    var columns: [Column] = []
    windows = []
    for _ in 0..<Int.random(in: 0...6, using: &random) {
      let ids = (0..<[1, 1, 1, 2, 3, 4].randomElement(using: &random)!).map { _ -> WindowID in
        defer { next += 1 }
        return WindowID(rawValue: next)
      }
      let width: ColumnWidth = random.chance(0.8)
        ? .fraction([0.25, 0.33, 0.5, 0.66, 0.8, 1].randomElement(using: &random)!)
        : .pixels(random.points(80...2_000))
      var column = Column(windows: ids, focusedWindow: 0, width: width, display: random.chance(0.2) ? .tabbed : nil)
      if random.chance(0.25) { column.pin = random.chance(0.5) ? .left : .right }
      if random.chance(0.3) {
        column.windowHeights = [:]
        for id in ids where random.chance(0.7) {
          column.windowHeights![id] = random.chance(0.1) ? 0 : Double.random(in: 0.05...2, using: &random)
        }
      }
      columns.append(column)
      for id in ids where random.chance(0.9) {
        var window = Window(
          id: id, appID: "app", title: "", frame: random.rect(0...2_000, 0...1_000, 0...2_000, 0...1_500),
          intrinsicSize: random.chance(0.08),
          minimumTiledWidth: random.chance(0.15) ? random.points(100...1_600) : nil,
          maximumTiledWidth: random.chance(0.15) ? random.points(200...1_800) : nil)
        if random.chance(0.15) { window.minimumTiledHeight = random.points(40...900) }
        if random.chance(0.15) { window.maximumTiledHeight = random.points(100...1_200) }
        windows.append(window)
      }
    }
    workspace = Workspace(
      id: WorkspaceID(rawValue: "1"), columns: columns,
      scrollOffset: random.chance(0.4) ? 0 : Double.random(in: -0.5...3, using: &random))
    settle(&random)
  }

  /// Gives some windows a size their app settled at for the very frame Defi asks of them.
  private mutating func settle(_ random: inout Random) {
    let asked = Dictionary(uniqueKeysWithValues: swift().map { ($0.windowID, $0.frame) })
    for index in windows.indices where random.chance(0.35) {
      guard let requested = asked[windows[index].id] else { continue }
      var accepted = requested
      if random.chance(0.75) {
        accepted.width += random.points(-16...16)
        accepted.height += random.points(-16...16)
      } else {
        accepted.width *= 0.6
        accepted.height *= 0.7
      }
      var request = requested
      if random.chance(0.2) { request.height += settings.outerTopGap - settings.innerVerticalGap }
      if random.chance(0.1) { request.width += 5 }
      windows[index].tiledSizeAcceptance = TiledSizeAcceptance(requested: request, accepted: accepted)
    }
  }

  func swift() -> [FrameAssignment] {
    computeLayout(workspace: workspace, viewport: viewport, windows: windows, settings: settings)
  }

  func blood() -> [Rect] {
    let ids = workspace.columns.flatMap(\.windows).map(\.rawValue)
    let place = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, Double($0)) })
    let absent = Double.nan
    var input = numbers(viewport) + [
      workspace.scrollOffset,
      settings.innerHorizontalGap, settings.innerVerticalGap,
      settings.outerTopGap, settings.outerRightGap, settings.outerBottomGap, settings.outerLeftGap,
      Double(windows.count), Double(workspace.columns.count),
    ]
    let none = Rect(x: 0, y: 0, width: 0, height: 0)
    for w in windows {
      input += [place[w.id.rawValue]!] + numbers(w.frame) + [
        w.intrinsicSize ? 1 : 0,
        w.minimumTiledWidth ?? absent, w.maximumTiledWidth ?? absent,
        w.minimumTiledHeight ?? absent, w.maximumTiledHeight ?? absent,
        w.tiledSizeAcceptance == nil ? 0 : 1,
      ] + numbers(w.tiledSizeAcceptance?.requested ?? none) + numbers(w.tiledSizeAcceptance?.accepted ?? none)
    }
    for c in workspace.columns {
      let width: (Double, Double) = switch c.width { case .fraction(let f): (0, f); case .pixels(let p): (1, p) }
      input += [width.0, width.1, c.pin == .left ? 1 : c.pin == .right ? 2 : 0, c.isTabbed ? 1 : 0, Double(c.windows.count)]
      for id in c.windows { input += [place[id.rawValue]!, c.windowHeights?[id] ?? absent] }
    }
    var out = [Double](repeating: 0, count: max(ids.count * 4, 1))
    let count = Int(defi_layout(ids, ids.count, input, input.count, &out, out.count))
    if count != ids.count { trapped("\(self)") }
    return (0..<count).map { Rect(x: out[$0 * 4], y: out[$0 * 4 + 1], width: out[$0 * 4 + 2], height: out[$0 * 4 + 3]) }
  }
}

@MainActor func checkLayout(_ random: inout Random, seed: Int) {
  let test = LayoutCase(&random)
  let expected = test.swift().map(\.frame), got = test.blood()
  guard expected == got else {
    fail("layout \(seed) differs\nswift: \(expected)\nblood: \(got)\ncase:  \(test)")
  }
  let columns = test.workspace.columns
  let pins = pinnedColumnIndices(columns)
  cover("empty", columns.isEmpty)
  cover("one pin", pins.count == 1)
  cover("two pins", pins.count == 2)
  cover("tabs", columns.contains { $0.isTabbed && $0.windows.count > 1 })
  cover("stacks", columns.contains { !$0.isTabbed && $0.windows.count > 1 })
  cover("intrinsic", test.windows.contains(where: \.intrinsicSize))
  let accepted = Dictionary(uniqueKeysWithValues: test.windows.map { ($0.id, $0.tiledSizeAcceptance?.accepted) })
  cover("accepted size applied", test.swift().contains { assignment in
    accepted[assignment.windowID]?.map { $0.width == assignment.frame.width && $0.height == assignment.frame.height } ?? false
  })
}

@MainActor func checkParking(_ random: inout Random, seed: Int) {
  let display = random.rect(-2_000...2_000, -1_000...1_000, 800...3_840, 600...2_160)
  var visible = display
  visible.y += 30
  visible.height -= 30 + (random.chance(0.5) ? 70 : 0)
  if random.chance(0.3) {
    visible.width -= 46
    if random.chance(0.5) { visible.x += 46 }
  }
  let others = (0..<Int.random(in: 0...3, using: &random)).map { _ -> Rect in
    var other = random.rect(-4_000...4_000, -2_000...2_000, 800...3_840, 600...2_160)
    // Real displays touch.
    switch Int.random(in: 0..<5, using: &random) {
    case 0: other.x = display.x + display.width
    case 1: other.x = display.x - other.width
    case 2: other.y = display.y + display.height
    case 3: other.y = display.y - other.height
    default: break
    }
    return other
  }
  let window = random.rect(-3_000...4_000, -1_500...2_500, 100...3_000, 60...2_000)
  let expected = parkedFrame(window, display: display, visibleFrame: visible, otherDisplays: others)
  let input = ([window, display, visible] + others).flatMap(numbers)
  var out = [0.0, 0, 0, 0]
  if defi_park(input, input.count, &out, 4) != 1 { trapped("parking \(seed)") }
  let got = Rect(x: out[0], y: out[1], width: out[2], height: out[3])
  guard expected == got else {
    fail("parking \(seed) differs\nswift: \(expected)\nblood: \(got)\nwindow: \(window) display: \(display) visible: \(visible) others: \(others)")
  }
  cover("parked off the near edge", !others.isEmpty && got.y != min(max(window.y, visible.y), visible.y + visible.height - 32))
}

let arguments = CommandLine.arguments.dropFirst().compactMap { Int($0) }
let first = arguments.first ?? 0, cases = arguments.count > 1 ? arguments[1] : 20_000
guard blood_thread_enter() == 0 else { fail("cannot enter the Blood runtime") }
checkSpecs()
for seed in first..<first + cases {
  var random = Random(state: UInt64(seed))
  checkLayout(&random, seed: seed)
  checkParking(&random, seed: seed)
  checkShares(&random, seed: seed)
  checkFloating(&random, seed: seed)
  checkDisplays(&random, seed: seed)
  checkStrip(&random, seed: seed)
  checkEdits(&random, seed: seed)
  checkOverview(&random, seed: seed)
  checkVerbs(&random)
  checkConfig(&random)
  checkRuntime(&random)
  checkSurfaces(&random)
  checkDiscovery(&random)
  checkIntents(&random)
  checkEchoes(&random)
  checkFrames(&random)
  checkChrome(&random)
  checkInputs(&random)
  checkCursor(&random)
  checkBorders(&random)
  checkLook(&random)
  checkOverlay(&random)
  if seed % 40 == 0 { checkSettings(&random) }
}
blood_thread_leave()
/// Branches that take several unlikely steps in a row.
let rare: Set = [
  "pan cancelled",
  "height learned", "workspace removed", "width retried", "retry accepted", "aimed at a full stack", "command focus rolled back", "workspace focus rolled back",
  "pointer focus gave back",
]
let missing = [
  "empty", "one pin", "two pins", "tabs", "stacks", "intrinsic", "accepted size applied", "parked off the near edge",
  "focus moved the strip", "width cycled", "joined", "unjoined", "swapped", "pin toggled", "pin resize followed",
  "stack separated", "stack refused", "available width", "centered offset", "pointer crossed", "staircase",
  "window under a pin", "card over workspaces", "drop in a stack", "drop floating", "drop between workspaces",
  "verb parsed", "verb refused", "config read", "config refused", "rule matched", "workspace removed",
  "display left", "display returned", "window renumbered", "relocated", "hid", "came back", "full screen", "left full screen",
  "rule memory", "command changed the state", "floating resized", "scratchpad shown", "command failed", "resize refused",
  "width learned", "bound learned", "height learned", "pointer focused", "pointer refused by a dialog", "gesture settled",
  "event workspaces-changed", "event monitors-changed", "event workspace-activated", "event window-closed", "event window-moved", "event window-changed", "event window-opened", "event focus-changed", "event overview-opened", "event overview-closed",
  "returning app shown", "restarted", "width retried", "retry accepted", "switcher narrowed", "cheatsheet held", "dragged to another place", "dragged to another display",
  "aimed at a column", "aimed at a stack", "aimed at a full stack", "aimed at a display", "dropped", "scrolled at an edge", "release settled",
  "edited from a card", "edited by window", "edit refused", "card landed new", "card landed floating", "card landed column", "card landed stack", "card refused",
  "click followed", "focus preserved after a close", "command focus rolled back", "command focus retried", "workspace focus rolled back",
  "surface matched", "surface unsure", "fullscreen seen", "fullscreen shown", "fullscreen kept", "video opened", "video playing", "video returned", "mission control", "window tiles", "window cannot grow", "window is a text accessory", "tab replaced", "tab hidden", "watchdog rests", "retry spent",
  "activation pending", "focus recovered", "echo consumed", "echo superseded", "resized after its move", "sliver kept", "frame landing", "slow app", "overview exit ready", "width answered", "drift held",
  "pointer asked for focus", "pointer focus resumed", "pointer focus landed", "pointer focus gave back", "focus queued again", "focus followed a new number",
  "ring planned", "dim planned", "ring in front", "ring under a floating window", "dim raised", "dim held", "card ring",
  "motion settled", "display left still", "tab tucked", "floating window carried", "window opens a column", "entered mid-flight", "landed", "positioned only",
  "picture dropped", "columns swapped", "strip under a pin",
  "tap command", "tap overview key", "tap filter", "tap switcher", "tap drag", "tap closes", "tap recorded", "pan", "pan ended", "pan cancelled", "wheel column", "wheel workspace", "swipe opened", "swipe closed", "swipe committed", "swipe scrolled", "pointer over a window", "pointer blocked", "pointer through an overlay",
  "glide settled", "glide moving", "panned freely", "wheel stopped at an end", "filter found", "filter refused",
  "mark crossfaded", "mark clicked", "cell replaced", "rail drawn", "sheet row joined",
].filter { coverage[$0, default: 0] < cases / (rare.contains($0) ? 4_000 : 200) }
guard missing.isEmpty else { fail("too few cases reached: \(missing) \(coverage)") }
print("identical on seeds \(first)..<\(first + cases)")
