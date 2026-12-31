import CoreFoundation
import DefiModel

/// The windows whose pictures are kept, and which of them the next capture pass takes.
struct WindowCaptureQueue {
  let canCaptureDirect: Bool
  private(set) var windows: [RibbonProxyRefresh] = []
  /// Overview cards in view, whatever distance the strip notes them at meanwhile: each is
  /// refreshed once per opening. ScreenCaptureKit refreshes nothing else that is merely old.
  private(set) var overviewRefreshes: Set<WindowID> = []

  /// Layouts carry only the windows they move: merged, so every window stays known
  /// (and warm) until it closes.
  mutating func note(_ noted: [RibbonProxyRefresh]) {
    let ids = Set(noted.map(\.id))
    windows = noted + windows.filter { !ids.contains($0.id) }
  }

  mutating func requestOverview(_ requested: [RibbonProxyRefresh], landing: Bool) {
    guard landing else {
      // The ribbon's distances (in view or not) decide every landing's refresh: idle warming keeps
      // them. It does follow sizes, which nothing else does with animations off: a picture that
      // never matched its window was taken again at every navigation.
      let known = Dictionary(windows.map { ($0.id, $0.distance) }) { first, _ in first }
      note(requested.map { window in
        RibbonProxyRefresh(id: window.id, appID: window.appID, processID: window.processID,
          frame: window.frame, distance: known[window.id] ?? window.distance)
      })
      return
    }
    note(requested)
    overviewRefreshes.formUnion(requested.filter { $0.distance == 0 }.map(\.id))
  }

  mutating func retain(_ alive: Set<WindowID>) {
    windows.removeAll { !alive.contains($0.id) }
  }

  /// A capture of this window was tried: its Overview refresh is spent, captured or not.
  mutating func attempted(_ id: WindowID) { overviewRefreshes.remove(id) }

  /// Missing or resized windows are captured at once; after a landing, windows in view
  /// and Overview cards are recaptured too, others when older than a minute.
  // shortcut: unchanged windows are recaptured too; a per-window damage signal would skip them.
  mutating func due(at now: CFTimeInterval, afterLanding: Bool, warm: Set<WindowID>,
    picture: (WindowID) -> WindowPicture?) -> [RibbonProxyRefresh] {
    let due = windows.filter { window in
      let isCard = overviewRefreshes.contains(window.id)
      guard let picture = picture(window.id),
        ribbonProxyPictureMatches(captured: picture.size, native: window.frame)
      else { return true }
      // Expired by an appearance change: recaptured at once.
      if picture.capturedAt == 0 { return true }
      // Reduced to fit the byte cap: recaptured once shown, not on every landing.
      if picture.isReduced && window.distance > 0 && !isCard { return false }
      // Aged pictures refresh only with a landing, or on screen while the user is active.
      // Outstanding Overview refreshes stay selected across passes until attempted.
      let age = now - picture.capturedAt
      return (isCard && (!canCaptureDirect || age > ribbonProxyPictureFreshness))
        || (afterLanding && age > (window.distance == 0 ? ribbonProxyPictureFreshness : 60))
        || warm.contains(window.id)
    }.sorted { $0.distance < $1.distance }
    // A card still fresh needs nothing more from this opening.
    overviewRefreshes.formIntersection(due.map(\.id))
    return due
  }
}
