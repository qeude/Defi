import DefiModel
import QuartzCore
import Testing
@testable import DefiMacOS

struct WheelGlideTests {
  @Test
  func `Notches 50 ms apart draw as one motion that never jumps, stops or turns back`() {
    var glide = WheelGlide(), frames: [Double] = []
    glide.target = 100
    #expect(glide.advance(to: nil) == 0 && glide.isDrawn)
    for frame in 0...120 {
      if [6, 12, 18].contains(frame) { glide.target += 100 }
      frames.append(glide.advance(to: 5 + Double(frame) / 120))
    }
    let steps = zip(frames, frames.dropFirst()).map { $1 - $0 }
    #expect(frames[0] == 0, "The clock starts with the first frame drawn")
    #expect(steps.allSatisfy { $0 >= 0 && $0 < 20 })
    #expect(steps[2..<20].allSatisfy { $0 > 4 }, "Moves on between notches")
    #expect(frames[42] > 390 && frames.last == 400)
  }

  /// The notch that starts a pan comes before its ends are known.
  @Test
  func `A first notch past the end of the strip draws nothing past it`() {
    let track = RibbonProxyPointerTrack(), layer = CALayer()
    track.setPanTravel((id: 7, travel: -300), at: 0.5)
    // The same id again: a new configuration counts them from the start.
    track.setPanTravel((id: 7, travel: 100), at: 1, isWheel: true, starts: true)
    track.set(.pan(RibbonProxyPan(id: 7, area: Rect(x: 0, y: 0, width: 1500, height: 900), ribbon: [(layer, .zero)],
      vertical: false, start: 0, scale: 1, bounds: -500...0, dimension: 1500, stiffness: 0.55)))
    for frame in 0...60 { track.move(to: .zero, at: 5 + Double(frame) / 120) }
    #expect(layer.position.x == 0)
    #expect(track.wheelTravel((id: 7, travel: 100)) == 0)
  }
}
