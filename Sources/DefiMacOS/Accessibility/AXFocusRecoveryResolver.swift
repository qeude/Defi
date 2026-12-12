import ApplicationServices
import Darwin
import DefiModel
import Foundation

struct AXFocusRecoveryResolution: @unchecked Sendable {
  let element: AXUIElement
  let application: AXUIElement
}

private struct AXFocusRecoveryLookup: Sendable {
  let windowID: WindowID
  let processID: pid_t?
}

final class AXFocusRecoveryResolver: @unchecked Sendable {
  private let queue = DispatchQueue(
    label: "com.qeude.defi.ax-focus-recovery",
    qos: .userInitiated
  )
  private let lock = NSLock()
  private var generation: UInt64 = 0

  func resolve(
    windowID: WindowID,
    processID: pid_t?,
    completion: @escaping @Sendable (pid_t?, AXFocusRecoveryResolution?) -> Void
  ) {
    let lookup = AXFocusRecoveryLookup(
      windowID: windowID,
      processID: processID
    )
    let requestGeneration = lock.withLock {
      generation &+= 1
      return generation
    }
    queue.async { [weak self] in
      guard let self else { return }
      guard self.isCurrent(requestGeneration) else { return }
      let processID = lookup.processID ?? copyCGWindows().first {
        $0.id == CGWindowID(exactly: lookup.windowID.rawValue)
      }?.processID
      let resolution = processID.flatMap {
        self.resolveElement(windowID: lookup.windowID, processID: $0)
      }
      guard self.isCurrent(requestGeneration) else { return }
      completion(processID, resolution)
    }
  }

  func invalidate() {
    lock.withLock { generation &+= 1 }
  }

  private func isCurrent(_ requestGeneration: UInt64) -> Bool {
    lock.withLock { requestGeneration == generation }
  }

  private func resolveElement(
    windowID: WindowID,
    processID: pid_t
  ) -> AXFocusRecoveryResolution? {
    guard let targetCGWindowID = CGWindowID(exactly: windowID.rawValue),
      let target = copyCGWindows().first(where: {
        $0.id == targetCGWindowID && $0.processID == processID
      })
    else {
      return nil
    }
    let application = AXUIElementCreateApplication(processID)
    guard let windows = AXMessagingTimeoutAccess.shared.withTimeout(
      0.025,
      elements: [application],
      perform: { copyAXAttribute(application, name: kAXWindowsAttribute) as? [AXUIElement] }
    ) else { return nil }
    let candidates = windows.compactMap { element in
      boundedWindowDescription(element).map {
        (element, $0.frame, $0.title)
      }
    }
    guard let index = closestFocusRecoveryWindowIndex(
      target: (target.frame, target.title),
      candidates: candidates.map { ($0.1, $0.2) }
    ) else {
      return nil
    }
    return AXFocusRecoveryResolution(
      element: candidates[index].0,
      application: application
    )
  }

  private func boundedWindowDescription(
    _ element: AXUIElement
  ) -> (frame: Rect, title: String)? {
    AXMessagingTimeoutAccess.shared.withTimeout(0.01, elements: [element]) {
      guard let positionValue = copyAXAttribute(element, name: kAXPositionAttribute),
        let sizeValue = copyAXAttribute(element, name: kAXSizeAttribute),
        let frame = frameFromAXValues(positionValue: positionValue, sizeValue: sizeValue)
      else { return nil }
      return (frame, copyAXAttribute(element, name: kAXTitleAttribute) as? String ?? "")
    }
  }
}
