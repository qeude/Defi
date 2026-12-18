import DefiCore
import DefiModel
import Testing

struct DisplayArrangementTests {
  let laptop = MonitorID(rawValue: 1)
  let external = MonitorID(rawValue: 2)

  @Test
  func fastPointerCrossingDoesNotWaitForAnotherEventAtTheClampedEdge() throws {
    let desk = [
      laptop: Rect(x: 0, y: 0, width: 1_000, height: 700),
      external: Rect(x: 1_000, y: 0, width: 1_000, height: 700),
    ]
    let technical = isolatedDisplayArrangement(desk, primary: laptop)
    let destination = try #require(displayPointerDestination(
      x: 1_008, y: 350, deltaX: 16, deltaY: 0,
      technical: technical, desk: desk
    ))
    #expect(destination.monitorID == external)
    #expect(destination.x == 1_008)
    #expect(destination.y == -350)
  }

  @Test
  func `Pointer crosses the physical desk edge without bouncing or crossing a gap`() throws {
    let desk = [
      laptop: Rect(x: -1_512, y: 50, width: 1_512, height: 982),
      external: Rect(x: 0, y: 0, width: 1_920, height: 1_080),
    ]
    let technical = isolatedDisplayArrangement(desk, primary: external)
    let left = try #require(technical[laptop])
    let destination = try #require(displayPointerDestination(
      x: left.x + left.width - 1, y: left.y + 200, deltaX: 10, deltaY: 0,
      technical: technical, desk: desk
    ))
    #expect(destination.monitorID == external)
    #expect(destination.x == 2)
    #expect(destination.y == 250)
    #expect(displayPointerDestination(
      x: destination.x, y: destination.y, deltaX: 10, deltaY: 0,
      technical: technical, desk: desk
    ) == nil)
    #expect(displayPointerDestination(
      x: 0, y: 10, deltaX: -10, deltaY: 0, technical: technical, desk: desk
    ) == nil)
    let back = try #require(displayPointerDestination(
      x: 0, y: 250, deltaX: -10, deltaY: 0, technical: technical, desk: desk
    ))
    #expect(back.monitorID == laptop)
    #expect(back.y == left.y + 200)
    // One pixel short of the edge (a resize handle, the Dock), the pointer stays.
    #expect(displayPointerDestination(
      x: 1, y: 250, deltaX: -1, deltaY: 0, technical: technical, desk: desk
    ) == nil)
    #expect(displayPointerDestination(
      x: left.x + left.width - 2, y: left.y + 200, deltaX: 1, deltaY: 0,
      technical: technical, desk: desk
    ) == nil)
  }

  @Test
  func diagonalOvershootUsesTheEdgeIntersectionForAdjacency() {
    let desk = [
      laptop: Rect(x: 0, y: 0, width: 1_000, height: 700),
      external: Rect(x: 1_000, y: 650, width: 1_000, height: 700),
    ]
    let technical = [
      laptop: desk[laptop]!,
      external: Rect(x: 1_000, y: -700, width: 1_000, height: 700),
    ]
    #expect(displayPointerDestination(
      x: 1_010, y: 720, deltaX: 20, deltaY: 160,
      technical: technical, desk: desk
    ) == nil) // The pointer crossed the right edge at y=640, above the neighbor.
    #expect(displayPointerDestination(
      x: 1_010, y: 720, deltaX: 20, deltaY: 40,
      technical: technical, desk: desk
    ) == nil) // Touching the source's bottom corner is not a shared edge.
    #expect(displayPointerDestination(
      x: 1_010, y: 720, deltaX: 20, deltaY: 140,
      technical: technical, desk: desk
    )?.monitorID == external) // Here the edge intersection is y=650.
  }

  @Test
  func `Partial ribbon remains visible without crossing another display`() throws {
    let desk = [
      laptop: Rect(x: -1_512, y: 50, width: 1_512, height: 982),
      external: Rect(x: 0, y: 0, width: 1_920, height: 1_080),
    ]
    let isolated = isolatedDisplayArrangement(desk, primary: external)
    for id in [laptop, external] {
      let owner = try #require(isolated[id])
      let neighbor = try #require(isolated[id == laptop ? external : laptop])
      for x in [owner.x - owner.width * 0.6, owner.x + owner.width * 0.8] {
        let partial = FrameAssignment(windowID: WindowID(rawValue: 1), frame: Rect(
          x: x, y: owner.y + 40, width: owner.width * 0.8, height: owner.height - 80
        ))
        let strip = continuousStripFramesForActiveWorkspace(
          [partial], viewport: owner,
          park: { parkedFrame($0.frame, display: owner, visibleFrame: owner, otherDisplays: [neighbor]) }
        )
        #expect(strip.parkedWindowIDs.isEmpty)
        #expect(strip.frames == [partial])
        let overlapX = max(0, min(partial.frame.x + partial.frame.width, neighbor.x + neighbor.width) - max(partial.frame.x, neighbor.x))
        let overlapY = max(0, min(partial.frame.y + partial.frame.height, neighbor.y + neighbor.height) - max(partial.frame.y, neighbor.y))
        #expect(overlapX * overlapY == 0)
      }
    }
    #expect(isolated[external]?.x == 0)
    #expect(isolated[external]?.y == 0)
    #expect(spatialMonitor(from: laptop, toward: .right, frames: desk) == external)
  }

  @Test
  func `Only Defi's own staircase shape is recognized as a staircase`() {
    let third = MonitorID(rawValue: 3)
    let staircase = [
      external: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      laptop: Rect(x: 2_560, y: -982, width: 1_512, height: 982),
    ]
    let sideBySide = [
      external: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      laptop: Rect(x: 2_560, y: 0, width: 1_512, height: 982),
    ]
    let threeDisplays = [
      external: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      third: Rect(x: 2_560, y: -1_080, width: 1_920, height: 1_080),
      laptop: Rect(x: 4_480, y: -2_062, width: 1_512, height: 982),
    ]
    let vertical = [
      external: Rect(x: 0, y: 0, width: 2_560, height: 1_440),
      laptop: Rect(x: 0, y: -982, width: 1_512, height: 982),
    ]
    #expect(isDisplayStaircase(staircase, primary: external))
    #expect(!isDisplayStaircase(sideBySide, primary: external))
    #expect(isDisplayStaircase(threeDisplays, primary: external))
    #expect(!isDisplayStaircase(vertical, primary: external))
    #expect(!isDisplayStaircase([external: staircase[external]!], primary: external))
    #expect(isolatedDisplayArrangement(sideBySide, primary: external) == staircase)
  }
}
