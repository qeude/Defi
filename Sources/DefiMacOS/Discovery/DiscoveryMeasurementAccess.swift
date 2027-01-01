import ApplicationServices
import DefiModel

struct DiscoveryMeasurementAccess: Sendable {
  var snapshotCGWindows: (@Sendable () -> [CGWindowRecord]?)? = nil
  var nativeFocus: (@Sendable ([Window]) -> WindowID?)? = nil
  var runningProcessIDs: (@Sendable () -> [pid_t])? = nil
  var cachedWindowState: (@Sendable (AXUIElement) -> (error: AXError, minimized: Bool?))? = nil
  /// Fails the batched attribute read, which `windowAttributes` otherwise replaces.
  var batchedAttributeReadError: (@Sendable (AXUIElement) -> AXError)? = nil
  var closeButton: (@Sendable (AXUIElement) -> WindowButtonRead)? = nil
  var leftMouseButtonDown: (@Sendable () -> Bool)? = nil
  var spaces: SkyLightSpaceObserver? = nil
  var now: @Sendable () -> TimeInterval
  var applicationWindows: @Sendable (AXUIElement, pid_t) -> [AXUIElement]?
  var windowAttributes: @Sendable (AXUIElement, pid_t) -> AXWindowAttributes
  var relationships: @Sendable (AXUIElement) -> (parent: AXUIElement?, sheets: [AXUIElement])
}

extension SnapshotEngine {
  var discoveryNow: TimeInterval {
    self.discoveryMeasurementAccess?.now() ?? ProcessInfo.processInfo.systemUptime
  }

  var spaceObserver: SkyLightSpaceObserver? {
    self.discoveryMeasurementAccess == nil ? .live : self.discoveryMeasurementAccess?.spaces
  }

  func readDiscoveryApplicationWindows(_ element: AXUIElement, processID: pid_t) -> [AXUIElement]? {
    if let access = self.discoveryMeasurementAccess {
      return readUnlessUnresponsive(processID) {
        let windows = access.applicationWindows(element, processID)
        return (windows == nil ? .cannotComplete : .success, windows)
      }.value
    }
    return copyAttribute(element, name: kAXWindowsAttribute, processID: processID) as? [AXUIElement]
  }

  func readDiscoveryRelationships(_ element: AXUIElement) -> (parent: AXUIElement?, sheets: [AXUIElement]) {
    if let access = self.discoveryMeasurementAccess { return access.relationships(element) }
    return copyTransientOwnerRelationships(element)
  }

  func readDiscoveryParent(_ element: AXUIElement) -> AXUIElement? {
    if let access = self.discoveryMeasurementAccess { return access.relationships(element).parent }
    guard let parent = copyAttribute(element, name: kAXParentAttribute),
      CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
    return (parent as! AXUIElement)
  }

}
