import Foundation

public struct Window: Equatable, Codable, Sendable {
  public let id: WindowID
  public var appID: String
  public var title: String
  public var role: String?
  public var subrole: String?
  public var processID: Int32?
  public var transientOwnerID: WindowID?
  public var isModal: Bool
  public var monitorID: MonitorID?
  public var frame: Rect
  public var floating: Bool
  public var floatingOrigin: FloatingOrigin?
  public var forceTiling: Bool
  public var intrinsicSize: Bool
  public var minimumTiledWidth: Double?
  /// The part of `minimumTiledWidth` the app declares; anything above it was learned from a refusal.
  public var declaredMinimumTiledWidth: Double?
  public var maximumTiledWidth: Double?
  public var minimumTiledHeight: Double?
  public var maximumTiledHeight: Double?
  public var tiledSizeAcceptance: TiledSizeAcceptance?
  public var floatingWidthRequest: FloatingWidthRequest?

  public init(
    id: WindowID,
    appID: String,
    title: String,
    frame: Rect,
    role: String? = nil,
    subrole: String? = nil,
    processID: Int32? = nil,
    transientOwnerID: WindowID? = nil,
    isModal: Bool = false,
    monitorID: MonitorID? = nil,
    floating: Bool = false,
    floatingOrigin: FloatingOrigin? = nil,
    forceTiling: Bool = false,
    intrinsicSize: Bool = false,
    minimumTiledWidth: Double? = nil,
    maximumTiledWidth: Double? = nil,
    maximumTiledHeight: Double? = nil,
    minimumTiledHeight: Double? = nil
  ) {
    self.id = id
    self.appID = appID
    self.title = title
    self.role = role
    self.subrole = subrole
    self.processID = processID
    self.transientOwnerID = transientOwnerID
    self.isModal = isModal
    self.monitorID = monitorID
    self.frame = frame
    self.floating = floating
    self.floatingOrigin = floatingOrigin
    self.forceTiling = forceTiling
    self.intrinsicSize = intrinsicSize
    self.minimumTiledWidth = minimumTiledWidth
    self.declaredMinimumTiledWidth = minimumTiledWidth
    self.maximumTiledWidth = maximumTiledWidth
    self.maximumTiledHeight = maximumTiledHeight
    self.minimumTiledHeight = minimumTiledHeight
  }
}

public enum FloatingOrigin: String, Equatable, Codable, Sendable {
  case automatic
  case configured
  case user
}

/// Requires a complete window list for the process. Cached or partial snapshots
/// can hide siblings; discovery callers must prove uniqueness with a fresh read
/// (see `SnapshotEngine.singleFreshWindowID`) before using this fallback.
public func singleManagedWindowID(
  processID: Int32?,
  in windows: [Window]
) -> WindowID? {
  guard let processID else { return nil }
  var match: WindowID?
  for window in windows where window.processID == processID {
    guard match == nil else { return nil }
    match = window.id
  }
  return match
}

/// The last width a command asked of a floating window, and the width the app settled at
/// when it kept another one. It says nothing once the window has yet another width.
/// `centerX` is where the window was centred, kept whatever width the app chooses.
public struct FloatingWidthRequest: Equatable, Codable, Sendable {
  public let requested: Double
  public let centerX: Double
  public var accepted: Double?

  public init(requested: Double, centerX: Double) {
    self.requested = requested
    self.centerX = centerX
  }
}

/// A successful native resize can still be clamped by the application.
/// This observation applies only to the same requested size and native mode.
public struct TiledSizeAcceptance: Equatable, Codable, Sendable {
  public let requested: Rect
  public let accepted: Rect

  public init(requested: Rect, accepted: Rect) {
    self.requested = requested
    self.accepted = accepted
  }
}

