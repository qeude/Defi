import CDefi
import DefiCore
import DefiModel
import Foundation

extension Numbers {
  mutating func add(_ p: OverviewProjection) {
    add(p.workspaces.count)
    for w in p.workspaces {
      add(Double(w.workspaceID.rawValue)!, Double(w.label)!)
      add(w.frame); add(w.visibleFrame)
      add(w.hiddenTiledWindowCountBefore); add(w.hiddenTiledWindowCountAfter)
      add(w.windows.count)
      for card in w.windows {
        add(card.windowID); add(card.frame)
        switch card.layer {
        case .tiled(let column, let row): add(column); add(row)
        case .floating: add(-1, -1)
        }
        add(card.isNativeFullscreen); add(card.canDrag); add(ids: card.tabs)
      }
    }
    add(p.overlayWindowID)
  }

  mutating func add(_ s: OverviewSnapshot) {
    add(s.monitors.count)
    for m in s.monitors { add(Int(m.id.rawValue)); add(s.monitorFrames[m.id]!) }
    add(s.monitors.count)
    for m in s.monitors {
      add(Int(m.id.rawValue)); add(Double(m.activeWorkspace.rawValue)!); add(m.workspaces.count)
      for w in m.workspaces { add(w, reading: true) }
    }
    add(s.windows.count)
    for w in s.windows.values {
      add(w.id); add(s.floatingFrames[w.id] ?? w.frame); add(w.transientOwnerID != nil)
      add(s.nativeFullscreenWindowIDs.contains(w.id))
    }
  }
}

@MainActor func checkOverview(_ random: inout Random, seed: Int) {
  var windows: [WindowID: Window] = [:]
  var next: UInt64 = 1, name = 1
  let settings = LayoutSettings(outerTopGap: random.points(0...30), defaultColumnDisplay: .normal)
  func workspace() -> Workspace {
    let test = LayoutCase(&random)
    let renamed = Dictionary(uniqueKeysWithValues: test.workspace.columns.flatMap(\.windows).map { id in
      defer { next += 1 }
      return (id, WindowID(rawValue: next))
    })
    for old in test.windows {
      var window = Window(id: renamed[old.id]!, appID: "app", title: "", frame: old.frame)
      if random.chance(0.1) { window.transientOwnerID = WindowID(rawValue: 1) }
      window.minimumTiledWidth = old.minimumTiledWidth
      windows[window.id] = window
    }
    var w = Workspace(id: WorkspaceID(rawValue: "\(name)"), kind: random.chance(0.4) ? .named : .ordinary)
    name += 1
    w.columns = test.workspace.columns.prefix(3).map { column in
      var column = column
      column.windows = column.windows.map { renamed[$0]! }
      column.windowHeights = nil
      column.focusedWindow = random.int(0...column.windows.count - 1)
      return column
    }
    if !w.columns.isEmpty { w.focusedColumn = random.int(0...w.columns.count - 1) }
    w.scrollOffset = test.workspace.scrollOffset
    w.targetScrollOffset = w.scrollOffset
    for _ in 0..<(random.chance(0.4) ? random.int(1...3) : 0) {
      let id = WindowID(rawValue: next)
      next += 1
      if random.chance(0.9) { windows[id] = Window(id: id, appID: "a", title: "", frame: random.rect(0...2_000, 0...1_200, 100...1_500, 100...1_000)) }
      w.floatingWindows.append(id)
    }
    return w
  }
  func monitor(_ id: UInt64, _ count: Int) -> Monitor {
    let all = (0..<count).map { _ in workspace() }
    return Monitor(id: MonitorID(rawValue: id), workspaces: all, activeWorkspace: all[random.int(0...count - 1)].id)
  }
  let id = MonitorID(rawValue: 1)
  let monitors = [monitor(1, random.int(1...4))] + (random.chance(0.4) ? [monitor(2, 1)] : [])
  var frames = [id: random.rect(-500...500, -200...200, 1_000...2_560, 600...1_440)]
  if monitors.count > 1 { frames[monitors[1].id] = Rect(x: 4_000, y: 0, width: 1_920, height: 1_080) }

  // The second state is what a drag, a close or a scroll makes of the first.
  var later = monitors
  let everyone = monitors[0].workspaces.flatMap { $0.columns.flatMap(\.windows) + $0.floatingWindows }
  let source = everyone.randomElement(using: &random) ?? WindowID(rawValue: 9_999)
  if random.chance(0.6) {
    let into = random.int(0...later[0].workspaces.count - 1)
    for i in later[0].workspaces.indices { _ = removeWindow(source, from: &later[0].workspaces[i], settings: settings) }
    if random.chance(0.7) {
      insertNewWindow(source, into: &later[0].workspaces[into], settings: settings)
    } else {
      later[0].workspaces[into].floatingWindows.append(source)
    }
  }
  if random.chance(0.3) {
    later[0].workspaces.insert(Workspace(id: WorkspaceID(rawValue: "\(name)"), kind: .ordinary), at: random.int(0...later[0].workspaces.count))
  }
  if random.chance(0.3) { later[0].activeWorkspace = random.pick(later[0].workspaces).id }
  let fullscreen = Set(windows.keys.sorted { $0.rawValue < $1.rawValue }.filter { _ in random.chance(0.08) })
  func snapshot(_ m: [Monitor]) -> OverviewSnapshot {
    OverviewSnapshot(monitors: m, monitorFrames: frames, windows: windows, nativeFullscreenWindowIDs: fullscreen)
  }

  let bounds = random.rect(-50...50, 0...40, 900...2_560, 600...1_440)
  var input = Numbers()
  input.add(6.0); input.add(1)
  // The windows' order must not matter.
  input.screen(bounds, Array(windows.values), settings)
  let before = snapshot(monitors), after = snapshot(later)
  input.add(before); input.add(after)
  func project(_ s: OverviewSnapshot) -> OverviewProjection {
    var viewport = OverviewViewport(workspaceOffset: random.chance(0.5) ? 0 : random.real(-2...2), pan: random.chance(0.8) ? 0 : random.real(-1...1))
    let zoom = random.chance(0.6) ? overviewDefaultZoom : random.real(0.3...1)
    let offscreen = random.chance(0.3)
    let shown = random.chance(0.4) ? everyone.randomElement(using: &random) : nil
    let dragged = random.chance(0.4) ? source : nil
    var scrolls: [(String, Double)] = []
    if random.chance(0.4) {
      let w = random.pick(s.monitors[0].workspaces), offset = random.real(-0.5...2)
      viewport.horizontalOffsets[w.id] = offset
      scrolls = [(w.id.rawValue, offset)]
    }
    input.add(bounds); input.add(viewport.workspaceOffset, viewport.pan, zoom); input.add(offscreen)
    input.add(shown); input.add(dragged); input.add(scrolls.count)
    for (id, offset) in scrolls { input.add(Double(id)!, offset) }
    return projectOverview(
      snapshot: s, monitorID: id, bounds: bounds, viewport: viewport, layout: settings, zoom: zoom,
      includeOffscreenContent: offscreen, shownTab: shown, draggedWindow: dragged)
  }
  let from = project(before), to = project(after)
  let progress = random.real(-0.1...1.1)
  input.add(progress); input.add(source)

  var o = Numbers()
  o.add(from); o.add(to)
  o.add(overviewProjectionReordersExistingCards(from: from, to: to))
  o.add(overviewProjectionResizesExistingCards(from: from, to: to))
  let mid = interpolateOverviewProjection(from: from, to: to, progress: progress, foregroundWindowID: source)
  o.add(mid)
  var moved = bounds
  moved.x = 1
  o.add(to.placing(OverviewWindowProjection(windowID: source, frame: bounds, layer: .floating, isNativeFullscreen: false, canDrag: true), at: moved))
  cover("card over workspaces", mid.overlayWindowID != nil)
  input.add(12)
  let cards = to.workspaces.flatMap(\.windows).map(\.frame)
  for _ in 0..<12 {
    var p = OverviewPoint(x: random.real(bounds.x - 20...bounds.x + bounds.width + 20), y: random.real(bounds.y - 20...bounds.y + bounds.height + 20))
    if random.chance(0.4), let card = cards.randomElement(using: &random) {
      p = OverviewPoint(x: card.x + card.width * random.pick([0, 0.2, 0.5, 0.8, 1]), y: card.y + card.height * random.pick([0, 0.4, 0.6, 1]))
    }
    input.add(p.x, p.y)
    switch mid.hitTest(p) {
    case .window(let id, _, let w)?: o.add(1.0); o.add(id); o.add(Double(w.rawValue)!)
    case .workspace(_, let w)?: o.add(2, Double(w.rawValue)!)
    case nil: o.add(0.0)
    }
    let target = overviewDropTarget(at: p, sourceWindowID: source, projection: to, snapshot: after)
    switch target {
    case .newColumn(_, let w, let column)?: o.add(1, Double(w.rawValue)!); o.add(column)
    case .stack(_, let w, let column, let row)?: o.add(2, Double(w.rawValue)!); o.add(column); o.add(row); cover("drop in a stack", true)
    case .floating(_, let w, let frame)?: o.add(3, Double(w.rawValue)!); o.add(frame); cover("drop floating", true)
    case .newWorkspace(_, let index)?: o.add(4.0); o.add(index); cover("drop between workspaces", true)
    case nil: o.add(0.0)
    }
  }
  compare("seed \(seed) overview", input, o)

  let w = random.pick(monitors[0].workspaces)
  let closed = random.chance(0.9) ? (w.columns.flatMap(\.windows) + w.floatingWindows).randomElement(using: &random) ?? source : source
  var remaining = w
  _ = removeWindow(closed, from: &remaining, settings: settings)
  var asked = Numbers()
  asked.add(7.0); asked.screen(Rect(x: 0, y: 0, width: 1_000, height: 1), [], settings); asked.add(w, reading: true); asked.add(closed)
  var answer = Numbers()
  answer.add(overviewNeighbor(ofClosed: closed, in: w, remaining: remaining))
  compare("seed \(seed) neighbor", asked, answer)
}
