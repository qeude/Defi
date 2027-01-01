import CoreGraphics
import DefiModel
import Foundation

/// `kCGSSpaceFullscreen`: the Space type macOS gives a window sent to native fullscreen.
let fullscreenSpaceType = 4

/// `kCGSSpaceUser`: a desktop of Mission Control.
private let desktopSpaceType = 0

/// `CGSSpaceMask.all`: every Space a window can live in.
private let allSpacesMask: Int32 = 0x7

struct SkyLightDisplaySpace: Equatable, Sendable {
  let displayUUID: String
  let currentSpaceType: Int?
  let currentSpaceID: UInt64?
  var desktopSpaceIDs: Set<UInt64> = []
}

enum SkyLightSpaceParser {
  /// A row this reader does not recognize returns `nil`, so callers keep the public fallback
  /// instead of reporting a desktop Space for a fullscreen display.
  static func displaySpaces(from rows: [NSDictionary]) -> [SkyLightDisplaySpace]? {
    var spaces: [SkyLightDisplaySpace] = []
    for row in rows {
      guard let displayUUID = row["Display Identifier"] as? String,
        let currentSpace = row["Current Space"] as? NSDictionary
      else { return nil }
      let type = (currentSpace["type"] as? NSNumber)?.intValue
      let spaceID = spaceIdentifier(currentSpace)
      guard type != nil || spaceID != nil else { return nil }
      spaces.append(SkyLightDisplaySpace(
        displayUUID: displayUUID,
        currentSpaceType: type,
        currentSpaceID: spaceID,
        desktopSpaceIDs: Set((row["Spaces"] as? [NSDictionary] ?? []).compactMap { space in
          (space["type"] as? NSNumber)?.intValue == desktopSpaceType ? spaceIdentifier(space) : nil
        })
      ))
    }
    return spaces
  }

  private static func spaceIdentifier(_ space: NSDictionary) -> UInt64? {
    (space["id64"] as? NSNumber)?.uint64Value ?? (space["ManagedSpaceID"] as? NSNumber)?.uint64Value
  }
}

/// Read-only Space metadata from SkyLight, behind injectable readers so its parsing stays testable
/// without a WindowServer. Every reader returns `nil` rather than guessing when the symbols or the
/// data are unavailable, and callers then use the public WindowServer surface check.
struct SkyLightSpaceObserver: Sendable {
  let displaySpaces: @Sendable () -> [SkyLightDisplaySpace]?
  let spaceType: @Sendable (UInt64) -> Int?
  let displayUUID: @Sendable (MonitorID) -> String?
  let spaceIDsForWindow: @Sendable (UInt32) -> [UInt64]?
}

extension SkyLightSpaceObserver {
  /// Displays whose current Space is native fullscreen, or `nil` when SkyLight cannot answer.
  func fullscreenDisplayIDs(
    among displayIDs: Set<MonitorID>,
    mainDisplayID: MonitorID = MonitorID(rawValue: UInt64(CGMainDisplayID()))
  ) -> Set<MonitorID>? {
    guard let spaces = displaySpaces() else { return nil }
    var typeByDisplayUUID: [String: Int] = [:]
    for space in spaces {
      if let knownType = space.currentSpaceType {
        typeByDisplayUUID[space.displayUUID.uppercased()] = knownType
      } else if let spaceID = space.currentSpaceID, let type = spaceType(spaceID) {
        typeByDisplayUUID[space.displayUUID.uppercased()] = type
      } else {
        return nil
      }
    }
    var fullscreen: Set<MonitorID> = []
    var matchedAnyDisplay = false
    let mainRowType = typeByDisplayUUID["MAIN"]
    let sharedMainSpaceType = typeByDisplayUUID.count == 1 ? mainRowType : nil
    for displayID in displayIDs {
      let type = displayUUID(displayID).flatMap { typeByDisplayUUID[$0.uppercased()] }
        ?? (displayID == mainDisplayID ? mainRowType : nil)
        ?? sharedMainSpaceType
      guard let type else { continue }
      matchedAnyDisplay = true
      if type == fullscreenSpaceType { fullscreen.insert(displayID) }
    }
    return matchedAnyDisplay ? fullscreen : nil
  }

  /// Windows living in a native fullscreen Space, or `nil` when SkyLight cannot answer at all.
  func fullscreenWindowIDs(among windowIDs: Set<WindowID>) -> Set<WindowID>? {
    guard !windowIDs.isEmpty else { return [] }
    var fullscreen: Set<WindowID> = []
    var queriedAny = false
    var queriedAnySpaceType = false
    var resolvedAnySpaceType = false
    for windowID in windowIDs {
      guard let rawWindowID = UInt32(exactly: windowID.rawValue),
        let spaceIDs = spaceIDsForWindow(rawWindowID)
      else { continue }
      queriedAny = true
      for spaceID in spaceIDs {
        queriedAnySpaceType = true
        guard let type = spaceType(spaceID) else { continue }
        resolvedAnySpaceType = true
        guard type == fullscreenSpaceType else { continue }
        fullscreen.insert(windowID)
        break
      }
    }
    return queriedAny && (!queriedAnySpaceType || resolvedAnySpaceType) ? fullscreen : nil
  }

  /// Windows on a desktop that its display does not show, because it shows another desktop. Empty when
  /// SkyLight cannot answer, and for a display in native fullscreen: its desktop is only covered.
  /// A closed window whose surface WindowServer keeps has no Space, so it never counts.
  func windowIDsOnOtherDesktops(among windowIDs: Set<WindowID>) -> Set<WindowID> {
    guard !windowIDs.isEmpty, let displays = displaySpaces() else { return [] }
    var otherDesktops = Set<UInt64>()
    for display in displays {
      guard let current = display.currentSpaceID, display.desktopSpaceIDs.contains(current) else { continue }
      otherDesktops.formUnion(display.desktopSpaceIDs.subtracting([current]))
    }
    guard !otherDesktops.isEmpty else { return [] }
    return windowIDs.filter { windowID in
      guard let id = UInt32(exactly: windowID.rawValue), let spaces = spaceIDsForWindow(id), !spaces.isEmpty
      else { return false }
      return otherDesktops.isSuperset(of: spaces)
    }
  }
}

func activeDisplayIDs() -> Set<MonitorID> {
  var count: UInt32 = 0
  guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
  var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
  guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
  return Set(displays.prefix(Int(count)).map { MonitorID(rawValue: UInt64($0)) })
}

extension SkyLightSpaceObserver {
  static let live = SkyLightSpaceObserver(
    displaySpaces: liveSkyLightDisplaySpaces,
    spaceType: liveSkyLightSpaceType,
    displayUUID: liveSkyLightDisplayUUID,
    spaceIDsForWindow: liveSkyLightSpaceIDs
  )
}

private typealias CopyManagedDisplaySpacesFunc = @convention(c) (Int32) -> UnsafeMutableRawPointer?
private typealias SpaceGetTypeFunc = @convention(c) (Int32, UInt64) -> Int32
private typealias CopySpacesForWindowsFunc =
  @convention(c) (Int32, Int32, UnsafeRawPointer?) -> UnsafeMutableRawPointer?

private enum SkyLightSpaceSymbols {
  static let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFunc? = SkyLight.symbol(
    "SLSCopyManagedDisplaySpaces", "CGSCopyManagedDisplaySpaces")
  static let spaceGetType: SpaceGetTypeFunc? = SkyLight.symbol(
    "SLSSpaceGetType", "CGSSpaceGetType")
  static let copySpacesForWindows: CopySpacesForWindowsFunc? = SkyLight.symbol(
    "SLSCopySpacesForWindows", "CGSCopySpacesForWindows")
}

private func liveSkyLightDisplaySpaces() -> [SkyLightDisplaySpace]? {
  guard let mainConnectionID = SkyLight.mainConnectionID,
    let copyManagedDisplaySpaces = SkyLightSpaceSymbols.copyManagedDisplaySpaces,
    let rows = copyManagedDisplaySpaces(mainConnectionID())
  else { return nil }
  let array = Unmanaged<CFArray>.fromOpaque(rows).takeRetainedValue() as NSArray
  guard let dictionaries = array as? [NSDictionary] else { return nil }
  return SkyLightSpaceParser.displaySpaces(from: dictionaries)
}

private func liveSkyLightSpaceType(_ spaceID: UInt64) -> Int? {
  guard let mainConnectionID = SkyLight.mainConnectionID,
    let spaceGetType = SkyLightSpaceSymbols.spaceGetType
  else { return nil }
  return Int(spaceGetType(mainConnectionID(), spaceID))
}

private func liveSkyLightSpaceIDs(_ windowID: UInt32) -> [UInt64]? {
  guard let mainConnectionID = SkyLight.mainConnectionID,
    let copySpacesForWindows = SkyLightSpaceSymbols.copySpacesForWindows
  else { return nil }
  let windowIDs = NSArray(object: NSNumber(value: windowID))
  guard let spaces = copySpacesForWindows(
    mainConnectionID(), allSpacesMask, Unmanaged.passUnretained(windowIDs).toOpaque())
  else { return nil }
  let array = Unmanaged<CFArray>.fromOpaque(spaces).takeRetainedValue() as NSArray
  return array.compactMap { ($0 as? NSNumber)?.uint64Value }
}

private func liveSkyLightDisplayUUID(_ monitorID: MonitorID) -> String? {
  guard let displayID = CGDirectDisplayID(exactly: monitorID.rawValue) else { return nil }
  return stableDisplayIdentifier(displayID)
}
