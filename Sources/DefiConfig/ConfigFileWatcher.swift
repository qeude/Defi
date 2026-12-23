import Foundation

/// Reports a new, replaced, or edited in place configuration file.
package final class ConfigFileWatcher: @unchecked Sendable {
  private let configURL: URL
  private let debounceInterval: TimeInterval
  private let changeHandler: @Sendable () -> Void
  private let queue = DispatchQueue(label: "com.defi.config-watcher", qos: .utility)
  private var directorySource: DispatchSourceFileSystemObject?
  private var fileSource: DispatchSourceFileSystemObject?
  private var reloadGeneration: UInt64 = 0

  package init(
    configURL: URL,
    debounceInterval: TimeInterval = 0.2,
    changeHandler: @escaping @Sendable () -> Void
  ) {
    self.configURL = configURL
    self.debounceInterval = debounceInterval
    self.changeHandler = changeHandler
  }

  package func start() throws {
    try queue.sync {
      guard directorySource == nil else { return }
      let directoryURL = configURL.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: directoryURL,
        withIntermediateDirectories: true
      )
      let descriptor = open(directoryURL.path, O_EVTONLY)
      guard descriptor >= 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor,
        eventMask: [.write, .rename, .delete],
        queue: queue
      )
      source.setEventHandler { [weak self] in
        self?.scheduleReload()
      }
      // Re-read once observation is installed: a save can happen between loading
      // the configuration and the kernel registering this source.
      source.setRegistrationHandler { [weak self] in
        self?.scheduleReload()
      }
      source.setCancelHandler {
        close(descriptor)
      }
      directorySource = source
      source.resume()
      replaceFileSource()
    }
  }

  package func stop() {
    queue.sync {
      reloadGeneration &+= 1
      fileSource?.cancel()
      fileSource = nil
      directorySource?.cancel()
      directorySource = nil
    }
  }

  private func scheduleReload() {
    guard directorySource != nil else { return }
    reloadGeneration &+= 1
    let generation = reloadGeneration
    queue.asyncAfter(deadline: .now() + debounceInterval) { [weak self] in
      guard let self, generation == self.reloadGeneration else { return }
      self.replaceFileSource()
      self.changeHandler()
    }
  }

  private func replaceFileSource() {
    fileSource?.cancel()
    fileSource = nil
    let descriptor = open(configURL.path, O_EVTONLY)
    guard descriptor >= 0 else { return }
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: descriptor,
      eventMask: [.write, .rename, .delete],
      queue: queue
    )
    source.setEventHandler { [weak self] in
      self?.scheduleReload()
    }
    source.setCancelHandler {
      close(descriptor)
    }
    fileSource = source
    source.resume()
  }
}
