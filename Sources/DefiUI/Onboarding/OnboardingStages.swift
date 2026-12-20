import AppKit
import DefiConfig
import DefiMacOS
import SwiftUI

/// Rounded, luminous showcase stage framed like a flagship Settings preview card.
/// Keeps `SettingsStageBackground` mounted across steps so transitions never flash.
struct OnboardingStageCard<Content: View>: View {
  let height: CGFloat
  @ViewBuilder let content: () -> Content

  var body: some View {
    ZStack {
      SettingsStageBackground()
      content()
    }
    .frame(maxWidth: .infinity)
    .frame(height: height)
    .environment(\.colorScheme, .dark)
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(
          LinearGradient(
            colors: [.white.opacity(0.24), .white.opacity(0.06)],
            startPoint: .top, endPoint: .bottom
          ),
          lineWidth: 0.75
        )
    }
    .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
  }
}

// MARK: - Step 1: Welcome Living Strip

struct OnboardingWelcomeStage: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var activeState
  private static let period = 7.0

  var body: some View {
    OnboardingStageCard(height: 244) {
      ZStack {
        DefiColumnsLight()
          .frame(height: 190)
          .frame(maxHeight: .infinity, alignment: .bottom)
          .opacity(0.6)

        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion || activeState == .inactive)) { timeline in
          let t = reduceMotion ? 0.25 : timeline.date.timeIntervalSinceReferenceDate
          let phase = t.truncatingRemainder(dividingBy: Self.period) / Self.period
          Canvas { context, size in
            drawStrip(in: &context, size: size, phase: phase)
          }
        }
        .mask {
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0),
              .init(color: .black, location: 0.09),
              .init(color: .black, location: 0.91),
              .init(color: .clear, location: 1),
            ],
            startPoint: .leading, endPoint: .trailing
          )
        }
        .padding(.vertical, 20)

        // Subtle floating caption pills along the bottom of the stage.
        HStack(spacing: 8) {
          StageFeatureTag(symbol: "rectangle.split.3x1", text: "120fps Strip")
          StageFeatureTag(symbol: "square.stack.3d.up", text: "Workspaces")
          StageFeatureTag(symbol: "hand.draw", text: "Keyboard & Trackpad")
        }
        .frame(maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 12)
      }
    }
    .accessibilityHidden(true)
  }

  private func drawStrip(in context: inout GraphicsContext, size: CGSize, phase: Double) {
    let travel = Self.smoothWave(phase)
    let focusedIndex = Int((1 + travel).rounded())
    let gap: CGFloat = 14
    let cardHeight = min(size.height - 44, 152)
    let cardWidth = cardHeight * 1.5
    let pitch = cardWidth + gap
    let originX = size.width / 2 - cardWidth / 2 - pitch * (1 + travel)
    let y = (size.height - cardHeight) / 2 - 12
    let tints: [Color] = [.green, .blue, .orange, .purple, .pink]

    for index in 0..<5 {
      let rect = CGRect(x: originX + CGFloat(index) * pitch, y: y, width: cardWidth, height: cardHeight)
      guard rect.maxX > -24, rect.minX < size.width + 24 else { continue }
      let distance = abs(Double(index) - (1 + travel))
      let focus = max(0, 1 - distance)
      drawSettingsMockWindow(
        in: &context, rect: rect, radius: 11, tint: tints[index], shadow: true, dot: 6.5
      )
      if focus > 0.02 {
        let border = Path(roundedRect: rect.insetBy(dx: -2, dy: -2), cornerRadius: 13)
        context.stroke(border, with: .color(.white.opacity(0.95 * focus)), lineWidth: 2.2)
      }
      if index != focusedIndex || focus < 0.98 {
        context.fill(
          Path(roundedRect: rect, cornerRadius: 11),
          with: .color(.black.opacity(0.32 * (1 - focus)))
        )
      }
    }
  }

  private static func smoothWave(_ phase: Double) -> Double {
    func step(_ x: Double, _ a: Double, _ b: Double) -> Double {
      let u = min(max((x - a) / (b - a), 0), 1)
      return u * u * (3 - 2 * u)
    }
    return step(phase, 0.08, 0.24) + step(phase, 0.35, 0.51)
      - step(phase, 0.61, 0.77) - step(phase, 0.83, 0.96)
  }
}

private struct StageFeatureTag: View {
  let symbol: String
  let text: LocalizedStringResource

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: symbol)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Color(hex: 0x70BEFF))
      Text(text)
        .font(.caption.weight(.medium))
        .foregroundStyle(.white.opacity(0.88))
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background(.black.opacity(0.36), in: Capsule())
    .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.75))
  }
}

// MARK: - Step 2: Permissions Stage

struct OnboardingPermissionsStage: View {
  let accessibilityGranted: Bool
  let screenRecordingGranted: Bool
  var compact: Bool = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var pulse = false

  var body: some View {
    OnboardingStageCard(height: compact ? 116 : 162) {
      ZStack {
        DefiColumnsLight()
          .frame(height: compact ? 100 : 140)
          .frame(maxHeight: .infinity, alignment: .bottom)
          .opacity(0.55)

        VStack(spacing: compact ? 8 : 14) {
          ZStack(alignment: .bottomTrailing) {
            // Subtle breathing halo while waiting for Accessibility
            if !accessibilityGranted && !reduceMotion {
              Circle()
                .fill(Color(hex: 0x2B6DF2).opacity(pulse ? 0.32 : 0.12))
                .frame(width: compact ? 64 : 82, height: compact ? 64 : 82)
                .blur(radius: 14)
                .scaleEffect(pulse ? 1.15 : 0.95)
            }
            Image(nsImage: NSApplication.shared.applicationIconImage)
              .resizable()
              .scaledToFit()
              .frame(width: compact ? 48 : 68, height: compact ? 48 : 68)
              .shadow(color: .black.opacity(0.38), radius: 14, y: 5)
            Image(systemName: accessibilityGranted && screenRecordingGranted ? "checkmark.shield.fill" : "lock.shield.fill")
              .font(.system(size: compact ? 19 : 24))
              .symbolRenderingMode(.palette)
              .foregroundStyle(.white, accessibilityGranted ? Color.green : Color(hex: 0x2B6DF2))
              .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
              .offset(x: 6, y: 4)
              .contentTransition(.symbolEffect(.replace))
          }

          HStack(spacing: 10) {
            PermissionStageBadge(
              title: AccessibilityPermissionCopy.displayName,
              symbol: "accessibility",
              granted: accessibilityGranted
            )
            PermissionStageBadge(
              title: "Screen Recording",
              symbol: "record.circle",
              granted: screenRecordingGranted
            )
          }
        }
      }
      .onAppear {
        guard !reduceMotion else { return }
        withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
          pulse = true
        }
      }
      .animation(.spring(response: 0.34, dampingFraction: 0.76), value: accessibilityGranted)
      .animation(.spring(response: 0.34, dampingFraction: 0.76), value: screenRecordingGranted)
    }
    .accessibilityHidden(true)
  }
}

private struct PermissionStageBadge: View {
  let title: LocalizedStringResource
  let symbol: String
  let granted: Bool

  var body: some View {
    HStack(spacing: 7) {
      Image(systemName: granted ? "checkmark.circle.fill" : symbol)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(granted ? Color.green : Color.white.opacity(0.8))
        .contentTransition(.symbolEffect(.replace))
      Text(title)
        .font(.callout.weight(.medium))
        .foregroundStyle(.white.opacity(granted ? 1 : 0.86))
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 6)
    .background(
      granted ? Color.green.opacity(0.22) : Color.black.opacity(0.32),
      in: Capsule()
    )
    .overlay(
      Capsule().strokeBorder(
        granted ? Color.green.opacity(0.6) : Color.white.opacity(0.16),
        lineWidth: 1
      )
    )
    .scaleEffect(granted ? 1.02 : 1)
  }
}

// MARK: - Step 3: Interactive Fake Strip Playground & Live Cheatsheet

struct OnboardingModKeyStage: View {
  let state: OnboardingState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var vector: AnimatableVector {
    AnimatableVector(values: [
      Double(state.playgroundFocusedColumn),
      state.playgroundColumnWide ? 1.0 : 0.0,
      state.playgroundOverviewOpen ? 1.0 : 0.0,
      Double(state.playgroundWorkspace),
    ])
  }

  var body: some View {
    OnboardingStageCard(height: 184) {
      ZStack {
        DefiColumnsLight()
          .frame(height: 140)
          .frame(maxHeight: .infinity, alignment: .bottom)
          .opacity(0.45)

        PlaygroundStripCanvas(vector: vector)
          .animation(
            reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.84),
            value: vector
          )
          .mask {
            LinearGradient(
              stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.07),
                .init(color: .black, location: 0.93),
                .init(color: .clear, location: 1),
              ],
              startPoint: .leading, endPoint: .trailing
            )
          }

        // Live miniature Cheatsheet HUD overlay when holding Mod
        if state.playgroundCheatsheetVisible {
          Color.black.opacity(0.28)
            .transition(.opacity)
          MiniCheatsheetPreview(modSymbolText: state.modSymbolText)
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
      }
      .animation(.spring(response: 0.28, dampingFraction: 0.84), value: state.playgroundCheatsheetVisible)
    }
  }
}

private struct PlaygroundStripCanvas: View, Animatable {
  var vector: AnimatableVector

  nonisolated var animatableData: AnimatableVector {
    get { vector }
    set { vector = newValue }
  }

  var body: some View {
    Canvas { context, size in
      draw(in: &context, size: size)
    }
  }

  private func draw(in context: inout GraphicsContext, size: CGSize) {
    let focused = vector[0]
    let wide = vector[1]
    let overview = vector[2]
    let workspaceShift = vector[3]
    let scale = 1.0 - 0.36 * overview
    let gap: CGFloat = 12 * scale
    let baseWidth = size.width * 0.42 * scale
    let cardHeight = (size.height - 46) * scale
    let workspacePitch = cardHeight + (overview > 0.02 ? 12 : 26)
    let baseY = (size.height - cardHeight) / 2 - CGFloat(overview) * 14
    let workspacePalettes: [[Color]] = [
      [.green, .blue, .orange, .purple],
      [.teal, .pink, .indigo, .yellow],
    ]

    let widths: [CGFloat] = (0..<4).map { index in
      let proximity = max(0, 1 - abs(Double(index) - focused))
      return baseWidth * (1 + CGFloat(wide * 0.42 * proximity))
    }

    var xs: [CGFloat] = [0]
    for index in 1..<4 {
      xs.append(xs[index - 1] + widths[index - 1] + gap)
    }
    let low = max(0, min(3, Int(floor(focused))))
    let high = max(0, min(3, Int(ceil(focused))))
    let frac = CGFloat(focused - Double(low))
    let centerLow = xs[low] + widths[low] / 2
    let centerHigh = xs[high] + widths[high] / 2
    let focusedCenter = centerLow + (centerHigh - centerLow) * frac
    let shiftX = size.width / 2 - focusedCenter

    for wsIndex in 0..<2 {
      let y = baseY + (CGFloat(wsIndex) - CGFloat(workspaceShift)) * workspacePitch
      guard y + cardHeight > -10, y < size.height + 10 else { continue }
      let wsActive = max(0, 1 - abs(Double(wsIndex) - workspaceShift))
      let tints = workspacePalettes[wsIndex]
      for index in 0..<4 {
        let rect = CGRect(x: xs[index] + shiftX, y: y, width: widths[index], height: cardHeight)
        guard rect.maxX > -30, rect.minX < size.width + 30 else { continue }
        let focus = max(0, 1 - abs(Double(index) - focused)) * wsActive
        let radius: CGFloat = 10 * scale
        var layer = context
        layer.opacity = overview > 0.02 ? max(0.65, wsActive) : 1
        drawSettingsMockWindow(
          in: &layer, rect: rect, radius: radius, tint: tints[index], shadow: wsActive > 0.5, dot: 5.5 * scale
        )
        if focus > 0.02 {
          let border = Path(roundedRect: rect.insetBy(dx: -1.8, dy: -1.8), cornerRadius: radius + 1.8)
          layer.stroke(border, with: .color(.white.opacity(0.95 * focus)), lineWidth: 2)
        }
        if focus < 0.98 {
          layer.fill(
            Path(roundedRect: rect, cornerRadius: radius),
            with: .color(.black.opacity(0.32 * (1 - focus)))
          )
        }
      }
    }
  }
}

private struct MiniCheatsheetPreview: View {
  let modSymbolText: String

  private var rows: [(String, LocalizedStringResource)] {
    [
      ("← →", "Focus column"),
      ("↑ ↓", "Switch workspace"),
      ("R", "Cycle width"),
      ("O", "Toggle Overview"),
    ]
  }

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6.5) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        GridRow {
          HStack(spacing: 4) {
            MiniKeyCap(label: modSymbolText)
            MiniKeyCap(label: row.0)
          }
          .gridColumnAlignment(.trailing)
          Text(row.1)
            .font(.callout)
            .foregroundStyle(.white.opacity(0.94))
        }
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
    )
    .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
  }
}

private struct MiniKeyCap: View {
  let label: String

  var body: some View {
    Text(label)
      .font(.system(size: 11.5, weight: .semibold))
      .foregroundStyle(.white)
      .padding(.horizontal, 6)
      .frame(minWidth: 22, minHeight: 21)
      .background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
  }
}

// MARK: - Step 4: Scrolling & Menu Bar Stage

struct OnboardingNavigationStage: View {
  let config: Config
  let modSymbolText: String
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var activeState
  @Environment(\.colorSchemeContrast) private var contrast
  private static let period = 4.2

  var body: some View {
    let menuLayout = menuBarLayout(
      SettingsMenuBarPreview.sampleMonitors(config, displays: 1),
      config: config.menuBar,
      increaseContrast: contrast == .increased
    )
    let menuImage = menuBarImage(menuLayout)

    OnboardingStageCard(height: 176) {
      VStack(spacing: 0) {
        // Real macOS menu bar strip at the top of the card, using Defi's real menuBarImage renderer.
        HStack(spacing: 12) {
          Image(systemName: "applelogo").font(.system(size: 11.5, weight: .semibold))
          Text(verbatim: "Finder").fontWeight(.bold)
          Text("File")
          Text("Edit")
          Spacer(minLength: 8)
          Image(nsImage: menuImage)
            .resizable()
            .renderingMode(.template)
            .frame(width: menuImage.size.width * 1.25, height: menuImage.size.height * 1.25)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(hex: 0x2B6DF2).opacity(0.45), in: Capsule())
            .overlay(Capsule().strokeBorder(Color(hex: 0x70BEFF).opacity(0.9), lineWidth: 1))
          Image(systemName: "wifi")
          Image(systemName: "battery.75percent")
          Text(verbatim: "9:41").monospacedDigit()
        }
        .font(.system(size: 11))
        .foregroundStyle(.white.opacity(0.92))
        .padding(.horizontal, 14)
        .frame(height: 27)
        .background(.black.opacity(0.36))

        TimelineView(.animation(minimumInterval: nil, paused: reduceMotion || activeState == .inactive)) { timeline in
          let t = reduceMotion ? Self.period * 0.35 : timeline.date.timeIntervalSinceReferenceDate
          let phase = t.truncatingRemainder(dividingBy: Self.period) / Self.period
          let (_, moving) = Self.swipe(phase)
          ZStack(alignment: .bottomTrailing) {
            Canvas { context, size in
              drawDisplayAndTrackpad(in: &context, size: size, phase: phase)
            }
            // Synchronized Mod badge that lights up in time with the 3-finger trackpad swipe.
            HStack(spacing: 5) {
              Text(modSymbolText)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                  moving ? Color(hex: 0x2B6DF2) : Color.white.opacity(0.18),
                  in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
              Text("+ swipe")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.white.opacity(moving ? 0.96 : 0.7))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.42), in: Capsule())
            .overlay(
              Capsule().strokeBorder(
                moving ? Color(hex: 0x70BEFF).opacity(0.8) : .white.opacity(0.14),
                lineWidth: 0.75
              )
            )
            .padding(.trailing, 20)
            .padding(.bottom, 10)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .accessibilityHidden(true)
  }

  private func drawDisplayAndTrackpad(in context: inout GraphicsContext, size: CGSize, phase: Double) {
    let height = size.height - 30
    let display = CGSize(width: height * 1.62, height: height)
    let pad = CGSize(width: height * 0.78 * 1.42, height: height * 0.78)
    let gap: CGFloat = 34
    let left = (size.width - display.width - gap - pad.width) / 2
    let displayRect = CGRect(origin: CGPoint(x: left, y: 14), size: display)
    let padRect = CGRect(
      origin: CGPoint(x: left + display.width + gap, y: 14 + (height - pad.height) / 2 - 4),
      size: pad
    )

    let (travel, moving) = Self.swipe(phase)
    let focused = 1 + Int(travel.rounded())
    let touch = CGPoint(x: 0.7 - travel * 0.4, y: 0.5)
    let start = CGPoint(x: phase < 0.5 ? 0.7 : 0.3, y: 0.5)

    drawDisplay(in: &context, display: displayRect, travel: travel, focused: focused)
    drawTrackpad(in: &context, pad: padRect, fingers: 3, touch: touch, from: start, touching: moving)
  }

  private func drawDisplay(in context: inout GraphicsContext, display: CGRect, travel: Double, focused: Int) {
    let bezel = Path(roundedRect: display, cornerRadius: 10)
    var shadowed = context
    shadowed.addFilter(.shadow(color: .black.opacity(0.45), radius: 12, y: 6))
    shadowed.fill(bezel, with: .color(Color(hex: 0x0D0E12)))
    let screen = display.insetBy(dx: 5, dy: 5)
    var inner = context
    inner.clip(to: Path(roundedRect: screen, cornerRadius: 6))
    inner.fill(Path(screen), with: .linearGradient(
      Gradient(colors: [Color(hex: 0x14295F), Color(hex: 0x0B1330)]),
      startPoint: CGPoint(x: screen.minX, y: screen.minY),
      endPoint: CGPoint(x: screen.maxX, y: screen.maxY)
    ))

    let gap: CGFloat = 5
    let cardWidth = screen.width * 0.45
    let cardHeight = screen.height - 14
    let pitch = cardWidth + gap
    let originX = screen.midX - cardWidth / 2 - pitch * (1 + travel)
    let y = screen.midY - cardHeight / 2
    let tints: [Color] = [.green, .blue, .orange, .purple, .pink]

    for index in 0..<5 {
      let rect = CGRect(x: originX + CGFloat(index) * pitch, y: y, width: cardWidth, height: cardHeight)
      drawSettingsMockWindow(in: &inner, rect: rect, radius: 5.5, tint: tints[index], shadow: false)
      if index == focused {
        inner.stroke(
          Path(roundedRect: rect.insetBy(dx: -1.5, dy: -1.5), cornerRadius: 7),
          with: .color(.white), lineWidth: 1.8
        )
      } else {
        inner.fill(Path(roundedRect: rect, cornerRadius: 5.5), with: .color(.black.opacity(0.35)))
      }
    }
    context.stroke(bezel, with: .color(.white.opacity(0.14)), lineWidth: 1)
  }

  private func drawTrackpad(
    in context: inout GraphicsContext, pad: CGRect, fingers: Int, touch: CGPoint, from start: CGPoint, touching: Bool
  ) {
    let shape = Path(roundedRect: pad, cornerRadius: pad.height * 0.09, style: .continuous)
    var shadowed = context
    shadowed.addFilter(.shadow(color: .black.opacity(0.5), radius: 12, y: 6))
    shadowed.fill(shape, with: .linearGradient(
      Gradient(colors: [Color(hex: 0xE9EAED), Color(hex: 0xC6C8CD)]),
      startPoint: CGPoint(x: pad.midX, y: pad.minY),
      endPoint: CGPoint(x: pad.midX, y: pad.maxY)
    ))
    context.stroke(
      Path(roundedRect: pad.insetBy(dx: 0.5, dy: 0.5), cornerRadius: pad.height * 0.09, style: .continuous),
      with: .color(.white.opacity(0.7)), lineWidth: 1
    )

    let spread = pad.width * 0.135
    func point(_ unit: CGPoint) -> CGPoint {
      CGPoint(x: pad.minX + pad.width * unit.x, y: pad.minY + pad.height * unit.y)
    }
    let center = point(touch)
    let origin = point(start)
    for finger in 0..<fingers {
      let offset = CGFloat(finger) - CGFloat(fingers - 1) / 2
      let shift = CGPoint(x: offset * spread, y: abs(offset) * spread * 0.28)
      let tipCenter = CGPoint(x: center.x + shift.x, y: center.y + shift.y)
      if touching {
        var trail = Path()
        trail.move(to: CGPoint(x: origin.x + shift.x, y: origin.y + shift.y))
        trail.addLine(to: tipCenter)
        context.stroke(
          trail,
          with: .linearGradient(
            Gradient(colors: [Color(hex: 0x2B6DF2).opacity(0.0), Color(hex: 0x2B6DF2).opacity(0.28)]),
            startPoint: CGPoint(x: origin.x + shift.x, y: origin.y + shift.y),
            endPoint: tipCenter
          ),
          style: StrokeStyle(lineWidth: 6, lineCap: .round)
        )
      }
      // Crisp, well-separated touch halo + translucent fingertip dot.
      let haloRadius: CGFloat = touching ? 8.5 : 7
      let halo = CGRect(
        x: tipCenter.x - haloRadius, y: tipCenter.y - haloRadius,
        width: haloRadius * 2, height: haloRadius * 2
      )
      context.fill(Path(ellipseIn: halo), with: .color(Color(hex: 0x2B6DF2).opacity(touching ? 0.22 : 0.12)))
      let dotRadius: CGFloat = touching ? 4.8 : 4.2
      let dot = CGRect(
        x: tipCenter.x - dotRadius, y: tipCenter.y - dotRadius,
        width: dotRadius * 2, height: dotRadius * 2
      )
      context.fill(Path(ellipseIn: dot), with: .color(Color(hex: 0x2B6DF2).opacity(touching ? 0.92 : 0.6)))
      context.stroke(Path(ellipseIn: dot), with: .color(.white.opacity(0.85)), lineWidth: 1)
    }
  }

  private static func swipe(_ phase: Double) -> (Double, Bool) {
    func window(_ p: Double, _ a: Double, _ b: Double) -> Double { min(max((p - a) / (b - a), 0), 1) }
    func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
    if phase < 0.5 {
      return (smooth(window(phase, 0.08, 0.32)), (0.08..<0.32).contains(phase))
    }
    return (1 - smooth(window(phase, 0.58, 0.82)), (0.58..<0.82).contains(phase))
  }
}
