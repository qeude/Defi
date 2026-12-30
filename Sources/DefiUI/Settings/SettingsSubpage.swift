import AppKit
import SwiftUI
import DefiMacOS

/// The subpage open on the current settings page, which the window title names beside a back button.
@MainActor @Observable
final class SettingsSubpageNavigator {
  fileprivate(set) var title: Text?
  fileprivate var close: (() -> Void)?
  fileprivate var discard: (() -> Void)?

  /// Goes back one level. Without the slide, leaves every level at once, as when the page itself changes.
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
  /// An item with a parent opens over it, and closing it goes back there.
  func settingsSubpage<Item: Identifiable, Destination: View>(
    item: Binding<Item?>, parent: @escaping (Item) -> Item? = { _ in nil }, title: @escaping (Item) -> Text,
    @ViewBuilder destination: @escaping (Item) -> Destination
  ) -> some View {
    modifier(SettingsSubpageModifier(item: item, parent: parent, title: title, destination: destination))
  }
}

let settingsSubpageAnimation = Animation.smooth(duration: 0.3)

private struct SettingsSubpageModifier<Item: Identifiable, Destination: View>: ViewModifier {
  @Binding var item: Item?
  let parent: (Item) -> Item?
  let title: (Item) -> Text
  let destination: (Item) -> Destination
  @Environment(SettingsSubpageNavigator.self) private var navigator
  @State private var slide = SubpageSlide()
  @State private var closing = false

  func body(content: Content) -> some View {
    let open = item != nil
    let below = item.flatMap(parent)
    let levels = [below, item].compactMap { $0 }
    let binding = $item
    let closingBinding = $closing
    let slide = slide
    let close = {
      guard let id = binding.wrappedValue?.id, !closingBinding.wrappedValue else { return }
      withAnimation(settingsSubpageAnimation) { closingBinding.wrappedValue = true }
      slide.slideOut(AnyHashable(id)) { binding.wrappedValue = below }
    }
    ZStack {
      content
        .opacity(open && !(closing && below == nil) ? 0 : 1)
        .allowsHitTesting(!open)
        .accessibilityHidden(open)
      ForEach(levels) { level in
        let top = level.id == item?.id
        SubpageHost(slide: slide, id: AnyHashable(level.id), content: destination(level)
          .environment(\.closeSettingsSubpage, CloseSettingsSubpageAction(id: AnyHashable(level.id), action: close))
          .onExitCommand(perform: close))
          .opacity(top || closing ? 1 : 0)
          .allowsHitTesting(top)
          .accessibilityHidden(!top)
      }
    }
    .clipped()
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

/// Slides a subpage with Core Animation on its own layer. A SwiftUI offset moves every AppKit control
/// inside the editor on the main thread each frame, which held the slide well under 120 Hz.
@MainActor
private final class SubpageSlide {
  private struct Level { weak var view: NSView? }
  private var levels: [AnyHashable: Level] = [:]

  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func add(_ view: NSView, id: AnyHashable) { levels[id] = Level(view: view) }

  func slideIn(_ id: AnyHashable) {
    guard let view = levels[id]?.view, let layer = view.layer else { return }
    let offset = reduceMotion ? 0 : view.bounds.width
    layer.add(Self.animation("transform.translation.x", from: offset, to: 0), forKey: "slide")
    layer.add(Self.animation("opacity", from: 0, to: 1), forKey: "fade")
  }

  func slideOut(_ id: AnyHashable, _ done: @escaping @MainActor () -> Void) {
    guard let view = levels.removeValue(forKey: id)?.view, let layer = view.layer else { return done() }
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
  let id: AnyHashable
  let content: Content

  func makeNSView(context: Context) -> NSHostingView<Content> {
    let view = NSHostingView(rootView: content)
    view.sizingOptions = []
    view.wantsLayer = true
    slide.add(view, id: id)
    // After the first layout, so the slide knows the page width.
    DispatchQueue.main.async { slide.slideIn(id) }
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
