import Testing
@testable import DefiMacOS

struct WheelGlideTests {
  @Test
  func `Notches 50 ms apart draw as one motion that never jumps, stops or turns back`() {
    var glide = WheelGlide(), frames: [Double] = []
    glide.target = 100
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
}
