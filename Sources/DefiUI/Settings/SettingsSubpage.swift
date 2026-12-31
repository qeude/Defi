import AppKit
import SwiftUI
import DefiMacOS

/// The subpage open on the current settings page, which the window title names beside a back button.
@MainActor @Observable
final class SettingsSubpageNavigator {
  fileprivate(set) var title: Text?
  fileprivate var close: (() -> Void)?
  fileprivate var discard: (() -> Void)?

  /// Goes back to the page, without the slide when the page itself changes.
  func pop(animated: Bool = true) {
    if animated { close?() } else { discard?() }
  }
}

/// Leaves the subpage an editor runs in; `dismiss` would close the whole Settings window.
struct CloseSettingsSubpageAction: Equatable {
  fileprivate let id: AnyHashable?
  fileprivate let action: () -> Void

  @MainActor func callAsFunction() { action() }

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension EnvironmentValues {
  @Entry var closeSettingsSubpage = CloseSettingsSubpageAction(id: nil, action: {})
}

extension View {
  /// Slides `destination` over the page while `item` is set, and keeps the page alive underneath.
  func settingsSubpage<Item: Identifiable, Destination: View>(
    item: Binding<Item?>, title: @escaping (Item) -> Text,
    @ViewBuilder destination: @escaping (Item) -> Destination
  ) -> some View {
    modifier(SettingsSubpageModifier(item: item, title: title, destination: destination))
  }
}

let settingsSubpageAnimation = Animation.smooth(duration: 0.3)

private struct SettingsSubpageModifier<Item: Identifiable, Destination: View>: ViewModifier {
  @Binding var item: Item?
  let title: (Item) -> Text
  let destination: (Item) -> Destination
  @Environment(SettingsSubpageNavigator.self) private var navigator
  @State private var slide = SubpageSlide()
  @State private var closing = false
  /// The window title's height, which a subpage scrolls under. Its own hosting view reports no safe area there.
  @State private var titleHeight: CGFloat = 0

  func body(content: Content) -> some View {
    let open = item != nil
    let binding = $item
    let closingBinding = $closing
    let slide = slide
    let close = {
      guard !closingBinding.wrappedValue else { return }
      withAnimation(settingsSubpageAnimation) { closingBinding.wrappedValue = true }
      let closed = item?.id
      slide.slideOut {
        // Another page or subpage may have opened during the slide.
        guard closingBinding.wrappedValue, binding.wrappedValue?.id == closed else { return }
        binding.wrappedValue = nil
      }
    }
    ZStack {
      content
        .opacity(open && !closing ? 0 : 1)
        .allowsHitTesting(!open)
        .accessibilityHidden(open)
      if let item {
        SubpageHost(slide: slide, content: destination(item)
          .environment(\.closeSettingsSubpage, CloseSettingsSubpageAction(id: AnyHashable(item.id), action: close))
          .onExitCommand(perform: close)
          .safeAreaPadding(.top, titleHeight))
          .id(item.id)
          .ignoresSafeArea(.container, edges: .top)
      }
    }
    .clipShape(SettingsPageClip())
    .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { titleHeight = $0 }
    .animation(settingsSubpageAnimation, value: item?.id)
    .onChange(of: item?.id, initial: true) { old, new in
      closing = false
      // A page built hidden has nothing to say about the title of the one on screen.
      guard old != nil || new != nil else { return }
      navigator.title = item.map(title)
      navigator.close = open ? close : nil
      navigator.discard = open ? { binding.wrappedValue = nil } : nil
    }
    .onDisappear {
      guard open else { return }
      navigator.title = nil
      navigator.close = nil
      navigator.discard = nil
    }
  }
}

/// Clips a sliding subpage at the page's sides, not where the page scrolls under the window title.
private struct SettingsPageClip: Shape {
  func path(in rect: CGRect) -> Path {
    Path(CGRect(x: rect.minX, y: rect.minY - 200, width: rect.width, height: rect.height + 200))
  }
}

/// Slides a subpage with Core Animation on its own layer. A SwiftUI offset moves every AppKit control
/// inside the editor on the main thread each frame, which held the slide well under 120 Hz.
@MainActor
private final class SubpageSlide {
  weak var view: NSView?

  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func slideIn() {
    guard let view, let layer = view.layer else { return }
    let offset = reduceMotion ? 0 : view.bounds.width
    layer.add(Self.animation("transform.translation.x", from: offset, to: 0), forKey: "slide")
    layer.add(Self.animation("opacity", from: 0, to: 1), forKey: "fade")
  }

  func slideOut(_ done: @escaping @MainActor () -> Void) {
    guard let view, let layer = view.layer else { return done() }
    let offset = reduceMotion ? 0 : view.bounds.width
    CATransaction.begin()
    CATransaction.setCompletionBlock { Task { @MainActor in done() } }
    layer.opacity = 0
    layer.add(Self.animation("transform.translation.x", from: 0, to: offset), forKey: "slide")
    layer.add(Self.animation("opacity", from: 1, to: 0), forKey: "fade")
    CATransaction.commit()
  }

  private static func animation(_ keyPath: String, from: CGFloat, to: CGFloat) -> CAAnimation {
    let animation = CASpringAnimation(keyPath: keyPath)
    animation.fromValue = from
    animation.toValue = to
    animation.damping = 35
    animation.stiffness = 300
    animation.mass = 1
    animation.duration = animation.settlingDuration
    animation.fillMode = .both
    animation.isRemovedOnCompletion = true
    return animation
  }
}

private struct SubpageHost<Content: View>: NSViewRepresentable {
  let slide: SubpageSlide
  let content: Content

  func makeNSView(context: Context) -> NSHostingView<Content> {
    let view = NSHostingView(rootView: content)
    view.sizingOptions = []
    view.wantsLayer = true
    slide.view = view
    // After the first layout, so the slide knows the page width.
    DispatchQueue.main.async { slide.slideIn() }
    return view
  }

  func updateNSView(_ view: NSHostingView<Content>, context: Context) {
    view.rootView = content
  }
}

/// Cancel and confirm buttons along the bottom of a subpage, where a sheet kept them in its toolbar.
struct SettingsSubpageActions<Actions: View>: View {
  @ViewBuilder let actions: Actions

  var body: some View {
    HStack {
      Spacer()
      actions
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 12)
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
  }
}

/// A whole row that opens a subpage or another page, with a chevron at its trailing edge.
struct SettingsNavigationButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 8) {
      configuration.label
        .foregroundStyle(.primary)
      Spacer(minLength: 8)
      Image(systemName: "chevron.forward")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.tertiary)
    }
    .contentShape(Rectangle())
    .opacity(configuration.isPressed ? 0.55 : 1)
  }
}

extension ButtonStyle where Self == SettingsNavigationButtonStyle {
  static var settingsNavigation: SettingsNavigationButtonStyle { SettingsNavigationButtonStyle() }
}

/// The row that adds an item to a list: tinted, so it reads as the list's action.
struct SettingsAddLabel: View {
  let title: LocalizedStringResource
  var iconWidth: CGFloat?

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: "plus.circle.fill")
        .font(.title2)
        .symbolRenderingMode(.hierarchical)
        .frame(width: iconWidth)
      Text(title).fontWeight(.medium)
    }
    .foregroundStyle(Color.accentColor)
  }
}
