import AppKit
import DefiConfig
import DefiModel
import SwiftUI
import DefiMacOS

@MainActor
public struct DefiSettingsView: View {
  private let configURL: URL
  private let managesActivationPolicy: Bool
  @State private var holder = Holder()

  /// Built once, when the window first shows: the menu bar's App body rebuilds this view value
  /// on every workspace change, and a model per value parsed the whole config each time.
  private final class Holder {
    var model: DefiSettingsModel?
  }

  public init(configURL: URL = Config.defaultURL, managesActivationPolicy: Bool = true) {
    self.configURL = configURL
    self.managesActivationPolicy = managesActivationPolicy
  }

  public var body: some View {
    DefiSettingsPane(
      model: holder.model ?? {
        let model = DefiSettingsModel(configURL: configURL)
        model.followKeyboardLayout()
        holder.model = model
        return model
      }(),
      managesActivationPolicy: managesActivationPolicy
    )
  }
}

@MainActor
private struct DefiSettingsPane: View {
  @State private var model: DefiSettingsModel
  private let managesActivationPolicy: Bool
  @State private var selection = SettingsRevealRequest(destination: .page(.general))
  @State private var sidebarQuery = ""
  /// What the results show; follows the field a beat later, so a keystroke draws before the list changes.
  @State private var appliedQuery = ""
  @State private var searchCache = SettingsSearchCache()
  @FocusState private var resultsFocused: Bool

  init(model: DefiSettingsModel, managesActivationPolicy: Bool) {
    _model = State(initialValue: model)
    self.managesActivationPolicy = managesActivationPolicy
  }

  var body: some View {
    let query = appliedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let results = query.isEmpty ? [] : searchCache.results(matching: query, model: model)

    NavigationSplitView(columnVisibility: .constant(.all)) {
      List(selection: Binding<SettingsDestination?>(
        get: { query.isEmpty ? .page(selection.destination.page) : selection.destination },
        set: { if let destination = $0 { select(destination) } }
      )) {
        if query.isEmpty {
          ForEach(SettingsPage.sidebarGroups, id: \.pages) { group in
            if let title = group.title {
              Section(title) { sidebarRows(group.pages) }
            } else {
              sidebarRows(group.pages)
            }
          }
        } else {
          ForEach(results) { result in
            Button {
              select(result.destination)
            } label: {
              VStack(alignment: .leading, spacing: 3) {
                Text(result.title).lineLimit(2)
                Text(result.context).font(.caption).foregroundStyle(.secondary)
                if !result.detail.isEmpty {
                  Text(result.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .tag(result.destination)
            .help([result.title, result.context, result.detail].filter { !$0.isEmpty }.joined(separator: " · "))
          }
        }
      }
      .listStyle(.sidebar)
      .background(SidebarSlidingSelection(revision: AnyHashable([query, "\(selection.destination)"])))
      .focused($resultsFocused)
      .safeAreaInset(edge: .top, spacing: 0) {
        SettingsSearchField(text: $sidebarQuery, moveToResults: results.first.map { result in
          {
            select(result.destination)
            resultsFocused = true
          }
        })
        .frame(height: 24)
        .padding(8)
      }
      .overlay {
        if !query.isEmpty && results.isEmpty {
          VStack(spacing: 6) {
            Text("No matching settings")
              .font(.headline)
            Text("Try another term or clear Search.")
              .foregroundStyle(.secondary)
          }
          .multilineTextAlignment(.center)
          .padding()
        }
      }
      .navigationTitle("Settings")
      .navigationSplitViewColumnWidth(min: 190, ideal: 215, max: 280)
      // The column width alone leaves the sidebar too narrow for "Mouse & Trackpad".
      .frame(minWidth: 190)
      .toolbar(removing: .sidebarToggle)
    } detail: {
      SettingsPageView(request: selection, model: model)
        .navigationTitle(selection.destination.page.title)
    }
    // System Settings floats the traffic lights over a sidebar that runs to the
    // window's top edge, with no title bar of its own.
    .toolbar(removing: .title)
    .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
    // The desktop tints the whole window through its glass, as in the sidebar.
    .containerBackground(.regularMaterial, for: .window)
    .task(id: sidebarQuery) {
      if !sidebarQuery.isEmpty { try? await Task.sleep(for: .milliseconds(30)) }
      guard !Task.isCancelled else { return }
      let searched = !query.isEmpty
      appliedQuery = sidebarQuery
      // A link that clears the search has already cleared the query and set its own destination.
      if searched && sidebarQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        selection = SettingsRevealRequest(destination: .page(selection.destination.page))
      }
    }
    .onChange(of: model.config) { _, config in
      if !SettingsSearchCatalog.contains(selection.destination, config: config, shortcuts: model.shortcutRows) {
        select(.page(selection.destination.page))
      }
    }
    .frame(minWidth: 860, idealWidth: 920, minHeight: 620, idealHeight: 740)
    .background(ResizableSettingsWindow())
    .task {
      model.startWatching()
    }
    .onAppear {
      consumeRequest()
      guard managesActivationPolicy else { return }
      NSApplication.shared.setActivationPolicy(.regular)
      NotificationCenter.default.post(name: defiActivationPolicyDidChange, object: nil)
      NSApplication.shared.activate()
    }
    .onChange(of: DefiSettingsRuntimeStatus.shared.requestedSettings) { _, _ in
      consumeRequest()
    }
    .onDisappear {
      model.stopWatching()
      guard managesActivationPolicy else { return }
      NSApplication.shared.setActivationPolicy(.accessory)
      NotificationCenter.default.post(name: defiActivationPolicyDidChange, object: nil)
    }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
    ) { _ in
      model.refreshDisplays()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    { _ in
      model.refreshSystemStatusInBackground()
    }
    .alert(
      "Defi Settings",
      isPresented: Binding(
        get: { model.message != nil },
        set: { if !$0 { model.dismissMessage() } }
      )
    ) {
      Button("Open Configuration File") { model.openConfiguration() }
      Button("OK", role: .cancel) { model.dismissMessage() }
    } message: {
      Text(model.message ?? "")
    }
  }

  private func sidebarRows(_ pages: [SettingsPage]) -> some View {
    ForEach(pages) { page in
      Label {
        Text(page.title)
      } icon: {
        SettingsIcon(symbol: page.symbol, color: page.color, size: 24)
      }
      .padding(.vertical, 3)
      .tag(SettingsDestination.page(page))
    }
  }

  private func select(_ destination: SettingsDestination) {
    let exists = SettingsSearchCatalog.contains(destination, config: model.config, shortcuts: model.shortcutRows)
    selection = SettingsRevealRequest(destination: exists ? destination : .page(destination.page))
  }

  private func consumeRequest() {
    guard let destination = DefiSettingsRuntimeStatus.shared.requestedSettings else { return }
    DefiSettingsRuntimeStatus.shared.requestedSettings = nil
    sidebarQuery = ""
    appliedQuery = ""
    select(destination)
  }
}

/// SwiftUI keeps the Settings window fixed-size; resizable, Defi tiles it as a column.
private struct ResizableSettingsWindow: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { WindowView() }
  func updateNSView(_ nsView: NSView, context: Context) {}

  final class WindowView: NSView {
    private var styleObservation: NSKeyValueObservation?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // The Settings scene's preference style centers toolbar items; the title belongs at the leading edge.
      window?.toolbarStyle = .unified
      // Pages fade out under the title; the title bar's own background would cut them at its edge.
      window?.titlebarAppearsTransparent = true
      window?.titlebarSeparatorStyle = .none
      keepResizable()
      // The scene reapplies its fixed-size style mask whenever its toolbar updates.
      styleObservation = window?.observe(\.styleMask) { [weak self] _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.keepResizable() } }
      }
    }

    private func keepResizable() {
      guard let window, !window.styleMask.contains(.resizable) else { return }
      window.styleMask.insert(.resizable)
    }
  }
}

extension SettingsPage {
  /// The page's row in the sidebar, counting group titles.
  static func sidebarRowIndex(of page: SettingsPage) -> Int? {
    var row = 0
    for group in sidebarGroups {
      if group.title != nil { row += 1 }
      if let index = group.pages.firstIndex(of: page) { return row + index }
      row += group.pages.count
    }
    return nil
  }

  /// Sidebar sections in page order; the first has no title.
  static let sidebarGroups: [(title: String?, pages: [SettingsPage])] = [
    (nil, [.general]),
    (String(localized: "Windows"), [.columns, .spacing, .workspaces, .appRules]),
    (String(localized: "Interface"), [.appearance, .overview, .menuBar]),
    (String(localized: "Input"), [.shortcuts, .input]),
    ("Defi", [.about]),
  ]
}

private extension SettingsPage {
  var color: Color {
    switch self {
    case .general: .gray
    case .columns: .teal
    case .spacing: .green
    case .workspaces: .indigo
    case .appRules: .orange
    case .appearance: .purple
    case .overview: .pink
    case .menuBar: .cyan
    case .shortcuts: .gray
    case .input: .blue
    case .about: .gray
    }
  }
  var symbol: String {
    switch self {
    case .general: "gearshape"
    case .columns: "rectangle.split.3x1"
    case .spacing: "square.dashed"
    case .workspaces: "rectangle.3.group"
    case .appRules: "app"
    case .appearance: "paintpalette"
    case .overview: "square.grid.2x2"
    case .menuBar: "menubar.rectangle"
    case .shortcuts: "keyboard"
    case .input: "computermouse"
    case .about: "info.circle"
    }
  }
}

struct SettingsIcon: View {
  let symbol: String
  let color: Color
  let size: CGFloat

  var body: some View {
    Image(systemName: symbol)
      .resizable()
      .scaledToFit()
      .foregroundStyle(.white)
      .frame(width: size * 0.62, height: size * 0.62)
      .frame(width: size, height: size)
      .background(color.gradient, in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
  }
}

@MainActor
private struct SettingsPageView: View {
  let request: SettingsRevealRequest
  let model: DefiSettingsModel
  @State private var navigator = SettingsSubpageNavigator()

  var body: some View {
    let page = request.destination.page
    // Pages stay alive once built, so going back to one shows it at once; only the selection slides.
    SettingsPageStack(page: page, request: request) { page, request, visibility in
      AnyView(content(page, request: request)
        .scrollContentBackground(.hidden)
        .environment(navigator)
        .environment(visibility))
    }
    .ignoresSafeArea(.container, edges: .top)
    // The title sits in the toolbar beside the traffic lights: content under the toolbar gets no clicks.
    .toolbar { pageTitle(page) }
    .onChange(of: request) { old, new in
      if old.destination.page != new.destination.page {
        navigator.pop(animated: false)
      } else if new.destination.anchor == nil {
        // A page reveals its own options, some of them inside a subpage.
        navigator.pop()
      }
    }
  }

  @ToolbarContentBuilder private func pageTitle(_ page: SettingsPage) -> some ToolbarContent {
    if #available(macOS 26, *) {
      ToolbarItem(placement: .navigation) { header(page) }
        .sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .navigation) { header(page) }
    }
  }

  /// The page title, or a back button and the subpage title while one is open.
  private func header(_ page: SettingsPage) -> some View {
    HStack(spacing: 10) {
      if navigator.title != nil {
        Button { navigator.pop() } label: {
          HStack(spacing: 6) {
            Image(systemName: "chevron.backward")
              .font(.title3.weight(.semibold))
              .foregroundStyle(.secondary)
            SettingsIcon(symbol: page.symbol, color: page.color, size: 30)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Back to \(page.title)")
        .accessibilityLabel("Back to \(page.title)")
      } else {
        SettingsIcon(symbol: page.symbol, color: page.color, size: 30)
          .accessibilityHidden(true)
      }
      (navigator.title ?? Text(page.title))
        .font(.title2.bold())
        .lineLimit(1)
        .accessibilityAddTraits(.isHeader)
    }
    // Lines the icon up with the cards' edge below it.
    .padding(.leading, 15)
    // Animating a toolbar item relays out the whole toolbar every frame; only the content slides.
    .transaction { $0.animation = nil }
  }

  @ViewBuilder private func content(_ page: SettingsPage, request: SettingsRevealRequest) -> some View {
    switch page {
    case .general: GeneralSettingsView(model: model, request: request)
    case .columns: ColumnsSettingsView(model: model, request: request)
    case .spacing: SpacingSettingsView(model: model, request: request)
    case .workspaces: WorkspaceSettingsView(model: model, request: request)
    case .appRules: AppRulesSettingsView(model: model, request: request)
    case .appearance: AppearanceSettingsView(model: model, request: request)
    case .overview: OverviewSettingsView(model: model, request: request)
    case .menuBar: MenuBarSettingsView(model: model, request: request)
    case .shortcuts: ShortcutsSettingsView(model: model, request: request)
    case .input: PointerSettingsView(model: model, request: request)
    case .about: AboutSettingsView(request: request)
    }
  }
}

/// False while a page sits built but hidden behind another, so its demos stop animating. An object
/// rather than an environment value, so showing a page updates only the views that read it.
@MainActor @Observable
final class SettingsPageVisibility {
  var visible: Bool

  init(visible: Bool) { self.visible = visible }
}

/// One hosting view per page, built the first time it shows or while the window idles, then only hidden.
/// Rebuilding a page on every switch cost 50 to 150 ms of layout before the new page could draw.
/// SwiftUI never frees a closed Settings window, so the hidden pages go a while after it closes.
struct SettingsPageStack: NSViewRepresentable {
  let page: SettingsPage
  let request: SettingsRevealRequest
  let content: (SettingsPage, SettingsRevealRequest, SettingsPageVisibility) -> AnyView

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    context.coordinator.container = view
    context.coordinator.followWindow()
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    context.coordinator.content = content
    context.coordinator.show(page, request: request)
    context.coordinator.prebuildSoon()
  }

  @MainActor final class Coordinator {
    weak var container: NSView?
    var content: ((SettingsPage, SettingsRevealRequest, SettingsPageVisibility) -> AnyView)?
    private var pages: [SettingsPage: (host: NSHostingView<AnyView>, request: SettingsRevealRequest,
      visibility: SettingsPageVisibility)] = [:]
    private var current: SettingsPage?
    private var prebuild: Task<Void, Never>?
    private var release: Task<Void, Never>?
    /// SwiftUI still updates a closed window, which must not build its pages again.
    private var closed = false
    /// Long enough for a window closed by mistake to come back whole.
    static var releaseDelay = Duration.seconds(30)
    static var prebuildPauses = (first: Duration.milliseconds(600), next: Duration.milliseconds(120))

    func followWindow() {
      let center = NotificationCenter.default
      center.addObserver(self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: nil)
      center.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    @objc private func windowWillClose(_ notification: Notification) {
      guard let window = container?.window, notification.object as? NSWindow === window else { return }
      closed = true
      prebuild?.cancel()
      prebuild = nil
      release?.cancel()
      release = Task { [weak self] in
        try? await Task.sleep(for: Self.releaseDelay)
        guard let self, !Task.isCancelled else { return }
        for (page, built) in self.pages where page != self.current {
          built.host.removeFromSuperview()
          self.pages[page] = nil
        }
      }
    }

    @objc private func windowBecameKey(_ notification: Notification) {
      guard let window = container?.window, notification.object as? NSWindow === window else { return }
      closed = false
      release?.cancel()
      release = nil
      prebuildSoon()
    }

    func show(_ page: SettingsPage, request: SettingsRevealRequest) {
      if let built = pages[page], built.request != request {
        // Only a new request for this page, such as a search result, changes its content.
        built.host.rootView = content?(page, request, built.visibility) ?? AnyView(EmptyView())
        pages[page]?.request = request
      } else if pages[page] == nil {
        build(page, request: request, visible: true)
      }
      guard current != page else { return }
      if let current, let old = pages[current] {
        old.host.isHidden = true
        old.visibility.visible = false
      }
      if let shown = pages[page] {
        shown.host.isHidden = false
        shown.visibility.visible = true
      }
      current = page
    }

    @discardableResult
    private func build(_ page: SettingsPage, request: SettingsRevealRequest, visible: Bool) -> NSHostingView<AnyView> {
      let visibility = SettingsPageVisibility(visible: visible)
      let host = NSHostingView(rootView: content?(page, request, visibility) ?? AnyView(EmptyView()))
      host.sizingOptions = []
      host.isHidden = !visible
      if let container {
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
      }
      pages[page] = (host, request, visibility)
      return host
    }

    /// Builds the remaining pages one at a time while the window idles.
    func prebuildSoon() {
      guard prebuild == nil, !closed else { return }
      prebuild = Task { @MainActor [weak self] in
        try? await Task.sleep(for: Self.prebuildPauses.first)
        for page in SettingsPage.allCases {
          guard let self, !Task.isCancelled else { return }
          guard self.pages[page] == nil else { continue }
          self.build(page, request: SettingsRevealRequest(destination: .page(page)), visible: false)
            .layoutSubtreeIfNeeded()
          try? await Task.sleep(for: Self.prebuildPauses.next)
        }
      }
    }

    deinit {
      prebuild?.cancel()
      release?.cancel()
    }
  }
}

extension SettingsRevealRequest {
  /// A search result points at one of these options, so it must show even where its switch hides it.
  func reveals(_ options: SettingsOption...) -> Bool {
    if case .option(let option) = destination { return options.contains(option) }
    return false
  }
}

@MainActor
struct SettingsRevealModifier: ViewModifier {
  let request: SettingsRevealRequest
  var ready = true
  var prepare: () -> Void = {}

  private struct RenderRequest: Equatable {
    let request: SettingsRevealRequest
    let ready: Bool
  }

  func body(content: Content) -> some View {
    ScrollViewReader { proxy in
      content
        .onChange(of: request, initial: true) { _, _ in prepare() }
        .task(id: RenderRequest(request: request, ready: ready)) {
          guard ready, let anchor = request.destination.anchor else { return }
          await Task.yield()
          guard !Task.isCancelled else { return }
          let alignment: UnitPoint
          switch anchor {
          case .keyboardShortcuts, .option(.widthPresets), .option(.heightPresets), .option(.namedWorkspaces),
            .option(.appRules):
            alignment = .top
          default:
            alignment = .center
          }
          proxy.scrollTo(anchor, anchor: alignment)
        }
    }
  }
}

extension View {
  func settingsSearchTarget(_ option: SettingsOption) -> some View {
    id(SettingsSearchAnchor.option(option))
  }
}
