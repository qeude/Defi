import ApplicationServices
import Foundation

/// The timeout for an Accessibility read that must not stall a snapshot or a focus write.
let accessibilityReadTimeoutSeconds: Float = 0.05

/// Shares an element's messaging timeout between concurrent users: each runs only once the
/// element carries the longest timeout among them, so a short caller never cuts a long one.
final class AXMessagingTimeoutAccess: @unchecked Sendable {
  static let shared = AXMessagingTimeoutAccess()

  private struct Entry {
    var timeouts: [Float] = []
    var applied: Float = 0
    /// The timeout is being changed outside the registry lock; new users wait.
    var changing = false
  }

  private let timeoutSetter: (AXUIElement, Float) -> Void

  init(timeoutSetter: @escaping (AXUIElement, Float) -> Void = { element, timeout in
    AXUIElementSetMessagingTimeout(element, timeout)
  }) {
    self.timeoutSetter = timeoutSetter
  }

  private let registryLock = NSCondition()
  private var entries: [UInt: Entry] = [:]

  func withTimeout<Result>(
    _ timeout: Float,
    elements: [AXUIElement],
    observeWait: ((TimeInterval) -> Void)? = nil,
    perform: () throws -> Result
  ) rethrows -> Result {
    let waitingSince = observeWait.map { _ in ProcessInfo.processInfo.systemUptime }
    let unique = uniqueElements(elements)
    acquire(timeout, unique)
    if let waitingSince { observeWait?(ProcessInfo.processInfo.systemUptime - waitingSince) }
    defer { release(timeout, unique) }
    return try perform()
  }

  private func acquire(_ timeout: Float, _ elements: [(key: UInt, element: AXUIElement)]) {
    registryLock.lock()
    // A change blocks only new users of those elements, never unrelated apps.
    while elements.contains(where: { entries[$0.key]?.changing == true }) {
      registryLock.wait()
    }
    var raises: [(key: UInt, element: AXUIElement, timeout: Float)] = []
    for item in elements {
      var entry = entries[item.key] ?? Entry()
      entry.timeouts.append(timeout)
      if entry.timeouts.count == 1 || timeout > entry.applied {
        entry.changing = true
        raises.append((item.key, item.element, timeout))
      }
      entries[item.key] = entry
    }
    registryLock.unlock()
    apply(raises)
  }

  private func release(_ timeout: Float, _ elements: [(key: UInt, element: AXUIElement)]) {
    registryLock.lock()
    while elements.contains(where: { entries[$0.key]?.changing == true }) {
      registryLock.wait()
    }
    var changes: [(key: UInt, element: AXUIElement, timeout: Float)] = []
    for item in elements {
      guard var entry = entries[item.key],
        let index = entry.timeouts.firstIndex(of: timeout)
      else { continue }
      entry.timeouts.remove(at: index)
      // The last user resets the element; otherwise the longest remaining timeout applies.
      let next = entry.timeouts.max() ?? 0
      if next != entry.applied || entry.timeouts.isEmpty {
        entry.changing = true
        changes.append((item.key, item.element, next))
      }
      entries[item.key] = entry
    }
    registryLock.unlock()
    apply(changes)
  }

  private func apply(_ changes: [(key: UInt, element: AXUIElement, timeout: Float)]) {
    guard !changes.isEmpty else { return }
    for change in changes { timeoutSetter(change.element, change.timeout) }
    registryLock.lock()
    for change in changes {
      guard var entry = entries[change.key] else { continue }
      if entry.timeouts.isEmpty {
        entries[change.key] = nil
      } else {
        entry.applied = change.timeout
        entry.changing = false
        entries[change.key] = entry
      }
    }
    registryLock.broadcast()
    registryLock.unlock()
  }

  private func uniqueElements(_ elements: [AXUIElement]) -> [(key: UInt, element: AXUIElement)] {
    var seen = Set<UInt>()
    return elements.compactMap { element in
      let key = UInt(bitPattern: Unmanaged.passUnretained(element).toOpaque())
      return seen.insert(key).inserted ? (key, element) : nil
    }
  }
}
