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
      // Idle warming adds only windows the ribbon has not noted: its distances (in view or
      // not) decide every landing's refresh, and a blanket 1 left windows in view stale.
      windows += requested.filter { window in !windows.contains { $0.id == window.id } }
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
  mutating func due(at now: CFTimeInterval, afterLanding: Bool,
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
      // Aged pictures refresh only with a landing, or at a sign of the next motion.
      // Outstanding Overview refreshes stay selected across passes until attempted.
      let age = now - picture.capturedAt
      return (isCard && (!canCaptureDirect || age > ribbonProxyPictureFreshness))
        || (afterLanding && age > (window.distance == 0 ? ribbonProxyPictureFreshness : 60))
    }.sorted { $0.distance < $1.distance }
    // A card still fresh needs nothing more from this opening.
    overviewRefreshes.formIntersection(due.map(\.id))
    return due
  }
}

/// Whether a picture is too old for a motion that may follow. The app worked in changes most; windows beside it age longer.
func windowPictureIsDue(age: CFTimeInterval, isFrontmost: Bool, maximumAge: CFTimeInterval? = nil) -> Bool {
  age > maximumAge ?? (isFrontmost ? 2.5 : 6)
}
