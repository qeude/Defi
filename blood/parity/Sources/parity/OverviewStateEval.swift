import CDefi
import DefiConfig
import DefiCore
import DefiModel
@testable import DefiUI
import Foundation

/// Where the Overview looks after a scroll, a pinch or a glide, and what its filter finds.
@MainActor func checkLook(_ random: inout Random) {
  func some(_ r: ClosedRange<Double>) -> Double { Double.random(in: r, using: &random) }
  let bounds = random.rect(0...0, 0...120, 600...3_840, 400...2_160), size = NSSize(width: bounds.width, height: bounds.height)
  let zoom = some(0.1...0.75), next = some(0.1...0.75)
  let count = Int.random(in: 1...7, using: &random), active = Int.random(in: 0..<count, using: &random)
  let ids = (0..<count).map { WorkspaceID(rawValue: "\($0)") }
  func strips(_ r: ClosedRange<Double>) -> [Double] { ids.map { _ in random.chance(0.4) ? 0 : some(r) } }
  func view(_ row: Double, _ pan: Double, _ offsets: [Double]) -> OverviewViewport {
    OverviewViewport(workspaceOffset: row, horizontalOffsets: Dictionary(uniqueKeysWithValues: zip(ids, offsets)), pan: pan)
  }
  func list(_ v: OverviewViewport) -> [Double] { [v.workspaceOffset, v.pan] + ids.map { v.horizontalOffsets[$0]! } }
  let row = some(Double(-active)...Double(count - active - 1)), pan = random.chance(0.5) ? 0 : some(-3...3)
  let offsets = strips(-0.5...4), ends = strips(0...3), arrival = strips(-0.5...4), launch = strips(-20...20)
  let delta = NSPoint(x: random.chance(0.2) ? 0 : some(-300...300), y: random.chance(0.2) ? 0 : some(-300...300))
  let precise = random.chance(0.5), free = random.chance(0.5)
  let strip = random.chance(0.1) ? -1 : Int.random(in: 0..<count, using: &random)
  let anchor = NSPoint(x: some(0...bounds.width), y: some(0...bounds.height + bounds.y))
  let display = random.rect(0...0, 0...0, 600...3_840, 400...2_160)
  let to = (row: random.chance(0.3) ? row : some(-3...3), pan: some(-2...2)), elapsed = some(-0.01...0.8)
  let spring = AnimationConfig(stiffness: some(100...2_000), dampingRatio: random.chance(0.3) ? 1 : some(0.3...1.4))

  let monitorSize = NSSize(width: display.width, height: display.height)
  let look = view(row, pan, offsets), pans = Array(zip(offsets, ends)).map { (offset: $0, maximum: $1) }
  var want = list(overviewViewportAfterScroll(look, delta: delta, hasPreciseScrollingDeltas: precise, viewSize: size, monitorSize: monitorSize, zoom: zoom,
    activeWorkspaceIndex: active, workspaceCount: count, horizontalWorkspaceID: strip < 0 ? nil : ids[strip],
    maximumHorizontalOffset: strip < 0 ? nil : ends[strip], panStrips: free ? pans : nil))
  let range = overviewPanRange(strips: pans, workspaceOffset: row, activeWorkspaceIndex: active, viewSize: size, monitorSize: monitorSize, zoom: zoom)
  want += [range.lowerBound, range.upperBound]
  want += list(overviewViewportAfterZoom(look, from: zoom, to: next, anchor: anchor,
    bounds: NSRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height),
    monitorSize: monitorSize, activeWorkspaceIndex: active, workspaceCount: count))
  let swiped = overviewScrollDelta(travelX: delta.x, travelY: delta.y, viewSize: size, monitorSize: monitorSize, zoom: zoom)
  want += [swiped.x, swiped.y, overviewSideScrollSpeed(x: anchor.x, width: bounds.width), overviewViewportStop(spring)]
  let glide = OverviewViewportAnimation(from: look, to: view(to.row, to.pan, arrival), velocity: view(delta.x, delta.y, launch), startedAt: 5, spring: spring)
  let settled = glide.isSettled(at: 5 + elapsed)
  want += list(glide.viewport(at: 5 + elapsed)) + list(glide.velocity(at: 5 + elapsed)) + [settled ? 1 : 0]

  let words = ["Safari", "Xcode", "GitHub", "visual", "Studio", "Code", "été", "ÉCOLE", "v2", "Pull", "request", "#42", "iTerm2", "日本", "a", "sc", "vsc", "saf", "git", "dev", "HTTPServer", "ﬁle"]
  func phrase(_ n: ClosedRange<Int>) -> String {
    (0..<Int.random(in: n, using: &random)).map { _ in random.pick(words) }.joined(separator: random.pick([" ", " – ", "  ", "-", "."]))
  }
  let document = OverviewFilterDocument(title: phrase(0...4), appNames: (0..<Int.random(in: 0...2, using: &random)).map { _ in phrase(1...3) },
    appID: "com.\(phrase(1...1)).\(phrase(1...1))", keywords: (0..<Int.random(in: 0...3, using: &random)).map { _ in phrase(1...2) },
    workspaceName: random.chance(0.5) ? phrase(1...1) : nil)
  let query = random.chance(0.6) ? random.pick(words) : phrase(1...2)
  let score = overviewFilterScore(query: query, document: document)
  want.append(Double(score ?? -1))

  let settings: [Double] = [bounds.x, bounds.y, bounds.width, bounds.height, zoom, Double(count), Double(active), row, pan, delta.x, delta.y,
    precise ? 1 : 0, Double(strip), free ? 1 : 0, next, anchor.x, anchor.y, display.width, display.height, to.row, to.pan, elapsed,
    spring.stiffness, spring.dampingRatio]
  let fields = ["look", (settings + offsets + ends + arrival + launch).map { "\($0)" }.joined(separator: ","), query, document.title,
    document.appNames.joined(separator: ";"), document.appID, document.keywords.joined(separator: ";"), document.workspaceName ?? "-"]
  let got = blood(fields).split(separator: ",").map { Double($0)! }
  guard got.count == want.count, zip(got, want).allSatisfy({ abs($0 - $1) <= 1e-9 * max(1, abs($1)) }) else {
    let at = zip(got, want).enumerated().first { abs($1.0 - $1.1) > 1e-9 * max(1, abs($1.1)) }
    fail("\(fields.joined(separator: "\n"))\nfirst difference \(String(describing: at))\nswift: \(want)\nblood: \(got)")
  }
  cover("glide settled", settled); cover("glide moving", !settled); cover("panned freely", free && precise)
  cover("wheel stopped at an end", free && !precise); cover("filter found", (score ?? 0) > 0); cover("filter refused", score == nil)
}
