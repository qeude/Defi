import AppKit
import DefiCore
import DefiModel
import SwiftUI

struct TabMorphItem: Identifiable, Equatable {
  let id: WindowID
  let title: String
  let icon: NSImage?
}

@MainActor
@Observable
final class TabMorphModel {
  var items: [TabMorphItem] = []
  var selectedIndex: Int = 0
  var isExpanded: Bool = false
  var isVisible = true
}

/// Morphs the tab rail into a compact Liquid Glass list during keyboard tab switches.
@MainActor
final class TabRailMorphPanel {
  private let panel: NSPanel
  private let model = TabMorphModel()
  private var collapseTask: Task<Void, Never>?
  private var collapseGeneration: UInt64 = 0
  private(set) var isActive = false
  private static let canvasPadX = 16.0
  private static let canvasWidth = 280.0

  init() {
    panel = makeOverlayPanel(level: .popUpMenu)
    let hosting = NSHostingView(rootView: TabRailMorphRootView(model: model))
    hosting.sizingOptions = []
    panel.contentView = hosting
  }

  @discardableResult
  func show(placement: TabIndicatorPlacement, railScreenFrame: CGRect) -> Bool {
    collapseTask?.cancel()
    collapseTask = nil
    collapseGeneration &+= 1

    let items = placement.indicator.tabs.indices.map { index -> TabMorphItem in
      let id = placement.indicator.tabs[index]
      let label = placement.labels.indices.contains(index) ? placement.labels[index] : nil
      let app = label?.processID.flatMap { NSRunningApplication(processIdentifier: $0) }
      let title = (label?.title.isEmpty == false ? label?.title : nil) ?? app?.localizedName ?? ""
      return TabMorphItem(id: id, title: title, icon: app?.icon)
    }
    guard items.contains(where: { !$0.title.isEmpty }) else {
      hideImmediately()
      return false
    }

    let expandedHeight = Double(items.count) * 25.0 + 16.0
    let canvasHeight = max(expandedHeight, railScreenFrame.height) + 32.0
    let targetFrame = CGRect(
      x: (railScreenFrame.minX - Self.canvasPadX).rounded(),
      y: (railScreenFrame.midY - canvasHeight / 2).rounded(),
      width: Self.canvasWidth,
      height: canvasHeight.rounded())
    if panel.frame != targetFrame { panel.setFrame(targetFrame, display: true) }

    let reduceMotion = overlaySkipsFades()
    model.isVisible = true
    if !isActive {
      isActive = true
      model.items = items
      model.selectedIndex = placement.indicator.selected
      model.isExpanded = reduceMotion
      panel.alphaValue = 1
      panel.orderFrontRegardless()
      if !reduceMotion {
        DispatchQueue.main.async { [weak self] in
          guard let self, self.isActive else { return }
          withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
            self.model.isExpanded = true
          }
        }
      }
    } else if reduceMotion {
      model.items = items
      model.selectedIndex = placement.indicator.selected
      model.isExpanded = true
    } else {
      withAnimation(.spring(response: 0.20, dampingFraction: 0.86)) {
        model.items = items
        model.selectedIndex = placement.indicator.selected
        model.isExpanded = true
      }
    }
    return true
  }

  func collapse(onFinished: @escaping @MainActor () -> Void) {
    guard isActive else {
      onFinished()
      return
    }
    collapseTask?.cancel()
    collapseGeneration &+= 1
    let generation = collapseGeneration
    if overlaySkipsFades() {
      hideImmediately()
      onFinished()
      return
    }
    withAnimation(.spring(response: 0.22, dampingFraction: 0.88)) {
      model.isExpanded = false
    }
    collapseTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(240))
      guard !Task.isCancelled, let self, self.collapseGeneration == generation else { return }
      self.hideImmediately()
      onFinished()
    }
  }

  /// Its column moves or lost the focus, and shows its own rail again: the list fades where it stands.
  func fadeOut() {
    guard isActive, !overlaySkipsFades() else { return hideImmediately() }
    collapseTask?.cancel()
    collapseGeneration &+= 1
    let generation = collapseGeneration
    isActive = false
    withAnimation(.easeOut(duration: 0.12)) { model.isVisible = false }
    collapseTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(140))
      guard !Task.isCancelled, let self, collapseGeneration == generation else { return }
      hideImmediately()
    }
  }

  func hideImmediately() {
    collapseTask?.cancel()
    collapseTask = nil
    collapseGeneration &+= 1
    isActive = false
    model.isExpanded = false
    panel.orderOut(nil)
  }
}

private struct TabRailMorphRootView: View {
  let model: TabMorphModel

  var body: some View {
    ZStack(alignment: .leading) {
      if #available(macOS 26, *) {
        ListRailGlassMorphView(model: model)
      } else {
        FallbackListMorphView(model: model)
      }
    }
    .opacity(model.isVisible ? 1 : 0)
    .padding(.leading, 16)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }
}

@available(macOS 26, *)
private struct ListRailGlassMorphView: View {
  let model: TabMorphModel
  @Namespace private var glassNS

  var body: some View {
    let expanded = model.isExpanded
    GlassEffectContainer(spacing: 8) {
      VStack(alignment: .leading, spacing: expanded ? 1.5 : tabRailGap) {
        ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
          ListRailRow(
            item: item,
            isSelected: index == model.selectedIndex,
            isExpanded: expanded,
            namespace: glassNS)
        }
      }
      .padding(expanded ? 4 : tabRailInset)
      .frame(maxWidth: expanded ? 218 : nil, alignment: .leading)
      .fixedSize(horizontal: true, vertical: true)
      .glassEffect(.regular, in: .rect(cornerRadius: expanded ? 11 : tabIndicatorWidth / 2))
      .glassEffectID("tab-rail-list", in: glassNS)
    }
  }
}

private struct ListRailRow: View {
  let item: TabMorphItem
  let isSelected: Bool
  let isExpanded: Bool
  let namespace: Namespace.ID

  var body: some View {
    let collapsedWidth = tabIndicatorWidth - 2 * tabRailInset
    HStack(spacing: isExpanded ? 6 : 0) {
      TabIconView(image: item.icon, size: tabRailIcon, isSelected: isSelected)
      if isExpanded {
        Text(item.title)
          .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
          .foregroundStyle(isSelected ? .primary : .secondary)
          .lineLimit(1)
          .truncationMode(.tail)
          .transition(.opacity)
      }
    }
    .padding(.horizontal, isExpanded ? 6 : 0)
    .padding(.vertical, isExpanded ? 3.5 : 0)
    .frame(
      maxWidth: isExpanded ? .infinity : collapsedWidth,
      alignment: isExpanded ? .leading : .center)
    .background {
      if isExpanded && isSelected {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .fill(Color.primary.opacity(0.11))
          .matchedGeometryEffect(id: "selection-pill", in: namespace)
      }
    }
  }
}

private struct FallbackListMorphView: View {
  let model: TabMorphModel

  var body: some View {
    let expanded = model.isExpanded
    VStack(alignment: .leading, spacing: expanded ? 1.5 : tabRailGap) {
      ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
        let isSelected = index == model.selectedIndex
        HStack(spacing: expanded ? 6 : 0) {
          TabIconView(image: item.icon, size: tabRailIcon, isSelected: isSelected)
          if expanded {
            Text(item.title)
              .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
              .foregroundStyle(isSelected ? .primary : .secondary)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        .padding(.horizontal, expanded ? 6 : 0)
        .padding(.vertical, expanded ? 3.5 : 0)
        .frame(maxWidth: expanded ? 210 : tabIndicatorWidth - 2 * tabRailInset, alignment: .leading)
      }
    }
    .padding(expanded ? 4 : tabRailInset)
    .fixedSize(horizontal: true, vertical: true)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: expanded ? 11 : 10, style: .continuous))
  }
}

private struct TabIconView: View {
  let image: NSImage?
  let size: Double
  let isSelected: Bool

  var body: some View {
    if let image {
      Image(nsImage: image)
        .resizable()
        .interpolation(.high)
        .aspectRatio(contentMode: .fit)
        .frame(width: size, height: size)
        .opacity(isSelected ? 1 : 0.55)
    } else {
      Circle()
        .fill(Color.primary.opacity(isSelected ? 0.85 : 0.35))
        .frame(width: size * 0.45, height: size * 0.45)
        .frame(width: size, height: size)
    }
  }
}
