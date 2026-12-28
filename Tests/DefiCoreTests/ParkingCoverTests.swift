import DefiModel
import Testing

@testable import DefiCore

struct ParkingCoverTests {
  private let display = Rect(x: 0, y: 0, width: 2_560, height: 1_440)
  private let cornerRight = Rect(x: 2_559, y: 1_408, width: 1_200, height: 900)
  private let tile = Rect(x: 1_352, y: 38, width: 1_200, height: 1_394)

  private func window(_ id: UInt64, _ frame: Rect, hidden: Bool = false) -> ParkingStackWindow {
    ParkingStackWindow(id: WindowID(rawValue: id), frame: frame, hidden: hidden)
  }

  @Test
  func `A corner is covered up to the reach of the shadows, right above the frontmost parked window`() throws {
    let covers = parkingCovers(windows: [window(1, tile), window(2, cornerRight, hidden: true),
      window(3, cornerRight, hidden: true)], display: display)
    let cover = try #require(covers[.right])
    #expect(covers[.left] == nil)
    #expect(cover.above == WindowID(rawValue: 2))
    #expect(cover.area == Rect(x: 2_512, y: 1_380, width: 48, height: 60))
    #expect(cover.openings.isEmpty && cover.buried.isEmpty)
  }

  @Test
  func `Visible windows stacked behind a parked one are raised back to front, and never drawn over`() throws {
    let crossing = Rect(x: 1_900, y: 38, width: 1_200, height: 1_394)
    let far = Rect(x: 20, y: 38, width: 1_200, height: 1_394)
    let cover = try #require(parkingCovers(windows: [window(1, cornerRight, hidden: true), window(2, crossing),
      window(3, far), window(4, tile), window(5, tile, hidden: true)], display: display)[.right])
    #expect(cover.buried == [WindowID(rawValue: 4), WindowID(rawValue: 2)])
    #expect(cover.openings == [crossing, tile])
  }

  @Test
  func `A window on its way to its parking spot, or parked on another display, needs no cover`() {
    let other = Rect(x: 2_560, y: 1_440, width: 1_280, height: 800)
    let covers = parkingCovers(windows: [window(1, tile, hidden: true),
      window(2, Rect(x: other.x - 1_199, y: 2_200, width: 1_200, height: 900), hidden: true)], display: display)
    #expect(covers.isEmpty)
  }

  @Test
  func `Windows parked along a side edge share one cover over their whole reach`() throws {
    let cover = try #require(parkingCovers(windows: [
      window(1, Rect(x: -1_199, y: 38, width: 1_200, height: 900), hidden: true),
      window(2, Rect(x: -799, y: 400, width: 800, height: 700), hidden: true)], display: display)[.left])
    #expect(cover.area == Rect(x: 0, y: 10, width: 48, height: 1_162))
  }
}
