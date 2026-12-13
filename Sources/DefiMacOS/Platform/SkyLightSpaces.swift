import CoreGraphics
import DefiModel
import Foundation

/// `kCGSSpaceFullscreen`: the Space type macOS gives a window sent to native fullscreen.
let fullscreenSpaceType = 4

/// `CGSSpaceMask.all`: every Space a window can live in.
private let allSpacesMask: Int32 = 0x7

struct SkyLightDisplaySpace: Equatable, Sendable {
  let displayUUID: String
  let currentSpaceType: Int?
  let currentSpaceID: UInt64?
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
      let spaceID = (currentSpace["id64"] as? NSNumber)?.uint64Value
        ?? (currentSpace["ManagedSpaceID"] as? NSNumber)?.uint64Value
      guard type != nil || spaceID != nil else { return nil }
      spaces.append(SkyLightDisplaySpace(
        displayUUID: displayUUID,
        currentSpaceType: type,
        currentSpaceID: spaceID
      ))
    }
    return spaces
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
  func fullscreenDisplayIDs(among displayIDs: Set<MonitorID>) -> Set<MonitorID>? {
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
    let sharedMainSpaceType = typeByDisplayUUID.count == 1 ? typeByDisplayUUID["MAIN"] : nil
    for displayID in displayIDs {
      let type = displayUUID(displayID).flatMap { typeByDisplayUUID[$0.uppercased()] }
        ?? sharedMainSpaceType
      guard let type else { continue }
      matchedAnyDisplay = true
      if type == fullscreenSpaceType { fullscreen.insert(displayID) }
    }
    return matchedAnyDisplay ? fullscreen : nil
  }

  /// Windows living in a native fullscreen Space, or `nil` when SkyLight cannot answer for one of them.
  func fullscreenWindowIDs(among windowIDs: Set<WindowID>) -> Set<WindowID>? {
    var fullscreen: Set<WindowID> = []
    for windowID in windowIDs {
      guard let rawWindowID = UInt32(exactly: windowID.rawValue),
        let spaceIDs = spaceIDsForWindow(rawWindowID)
      else { return nil }
      for spaceID in spaceIDs {
        guard let type = spaceType(spaceID) else { return nil }
        guard type == fullscreenSpaceType else { continue }
        fullscreen.insert(windowID)
        break
      }
    }
    return fullscreen
  }
}

/// Known windows that SkyLight places in a fullscreen Space, united with the public surface check.
/// A window outside `knownWindowIDs` is never invented, and `nil` metadata leaves the result alone.
func nativeFullscreenWindowIDsAddingFullscreenSpaces(
  _ detected: Set<WindowID>,
  among knownWindowIDs: Set<WindowID>,
  spaceObserver: SkyLightSpaceObserver
) -> Set<WindowID> {
  guard let fullscreen = spaceObserver.fullscreenWindowIDs(among: knownWindowIDs) else {
    return detected
  }
  return detected.union(fullscreen)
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
