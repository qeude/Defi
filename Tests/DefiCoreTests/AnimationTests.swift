import DefiCore
import DefiModel
import Testing

struct AnimationTests {
  @Test
  func `Scroll animation uses ease out cubic and finishes exactly`() {
    #expect(animatedScalar(from: 0, to: 1, elapsed: 0, duration: 0.08) == 0)
    #expect(abs((animatedScalar(from: 0, to: 1, elapsed: 0.04, duration: 0.08)) - (0.875)) <= 0.000_1)
    #expect(animatedScalar(from: 0, to: 1, elapsed: 0.08, duration: 0.08) == 1)
  }
}
