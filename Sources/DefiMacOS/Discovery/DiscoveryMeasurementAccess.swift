import ApplicationServices
import DefiModel

struct DiscoveryMeasurementAccess: Sendable {
  var snapshotCGWindows: (@Sendable () -> [CGWindowRecord]?)? = nil
  var nativeFocus: (@Sendable ([Window]) -> WindowID?)? = nil
  var runningProcessIDs: (@Sendable () -> [pid_t])? = nil
  var cachedWindowState: (@Sendable (AXUIElement) -> (error: AXError, minimized: Bool?))? = nil
  /// Fails the batched attribute read, which `windowAttributes` otherwise replaces.
  var batchedAttributeReadError: (@Sendable (AXUIElement) -> AXError)? = nil
  var leftMouseButtonDown: (@Sendable () -> Bool)? = nil
  var now: @Sendable () -> TimeInterval
  var applicationWindows: @Sendable (AXUIElement, pid_t) -> [AXUIElement]?
  var windowAttributes: @Sendable (AXUIElement, pid_t) -> AXWindowAttributes
  var relationships: @Sendable (AXUIElement) -> (parent: AXUIElement?, sheets: [AXUIElement])
}

extension SnapshotEngine {
  var discoveryNow: TimeInterval {
    self.discoveryMeasurementAccess?.now() ?? ProcessInfo.processInfo.systemUptime
  }

  func readDiscoveryApplicationWindows(_ element: AXUIElement, processID: pid_t) -> [AXUIElement]? {
    if let access = self.discoveryMeasurementAccess { return access.applicationWindows(element, processID) }
    return copyAttribute(element, name: kAXWindowsAttribute, processID: processID).value as? [AXUIElement]
  }

  func readDiscoveryRelationships(
    _ element: AXUIElement, processID: pid_t
  ) -> (parent: AXUIElement?, sheets: [AXUIElement]) {
    if let access = self.discoveryMeasurementAccess { return access.relationships(element) }
    return (
      axElementValue(copyAttribute(element, name: kAXParentAttribute, processID: processID).value),
      copyAttribute(element, name: "AXSheets", processID: processID).value as? [AXUIElement] ?? []
    )
  }

  func readDiscoveryParent(_ element: AXUIElement, processID: pid_t) -> AXUIElement? {
    if let access = self.discoveryMeasurementAccess { return access.relationships(element).parent }
    return axElementValue(copyAttribute(element, name: kAXParentAttribute, processID: processID).value)
  }

}
