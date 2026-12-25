import Foundation
import Testing
@testable import DefiMacOS

struct PanResamplerTests {
  /// What each refresh draws of fingers moving 2 points a millisecond until `stop`, reported every
  /// `report` milliseconds and arriving 5 to 9 ms later.
  private func drawn(report: Double, refresh: Double, stop: Double, until end: Double) -> [Double] {
    var resampler = PanResampler(), frames: [Double] = []
    let times = Array(stride(from: 0.0, through: stop, by: report))
    let reports: [(time: Double, arrival: Double)] = times.enumerated().map { index, time in
      (time, time + 5 + Double(index * 3 % 5))
    }
    var next = 0
    for frame in stride(from: 0, through: end, by: refresh) {
      while next < reports.count, reports[next].arrival <= frame {
        resampler.add(reports[next].time * 2, time: 100 + reports[next].time / 1_000,
          now: 100 + reports[next].arrival / 1_000)
        next += 1
      }
      frames.append(resampler.travel(at: 100 + frame / 1_000))
    }
    return frames
  }

  @Test(arguments: zip([60.0, 90, 125, 60], [120.0, 120, 60, 60]))
  func `Steady fingers move the strip by even steps, whatever the display's refresh`(reports: Double, refreshes: Double) {
    let refresh = 1_000 / refreshes
    let frames = drawn(report: 1_000 / reports, refresh: refresh, stop: 1_000, until: 900)
    let steps: [Double] = zip(frames, frames.dropFirst()).map { $1 - $0 }
    let even = 2 * refresh
    let uneven = steps.dropFirst(Int(200 / refresh)).filter { abs($0 - even) > 0.3 * even }
    #expect(uneven.isEmpty)
  }

  @Test
  func `Fingers that stop leave the strip exactly where they are`() {
    let frames = drawn(report: 10, refresh: 1_000 / 120.0, stop: 500, until: 600)
    #expect(frames.last == 1_000)
    // Drawn a little ahead of them, it eases back without a jump.
    #expect(zip(frames, frames.dropFirst()).allSatisfy { $0 - $1 < 5 })
    #expect(PanResampler().travel(at: 5) == 0)
  }
}
