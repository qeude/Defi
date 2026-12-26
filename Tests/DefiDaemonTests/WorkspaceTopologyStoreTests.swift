import Darwin
import DefiConfig
import DefiModel
import DefiRuntime
import Foundation
import Testing

@testable import DefiDaemon
@testable import DefiUI

struct WorkspaceTopologyStoreTests {
  @Test
  func `Store restores only the current login session`() throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkspaceTopologyStore(url: directory.appending(path: "topology.json"))
    var state = RuntimeState(
      config: Config(workspaces: WorkspacesConfig(names: ["dev"]))
    )
    state.attachMonitor(MonitorID(rawValue: 1))

    try store.save(state.topology, sessionID: "session-a")

    #expect(try store.load(sessionID: "session-a") == state.topology)
    #expect(try store.load(sessionID: "session-b") == nil)

    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as? [String: Any])
    #expect(json["version"] as? Int == 1)
    json["version"] = 2
    try JSONSerialization.data(withJSONObject: json).write(to: store.url)
    #expect(try store.load(sessionID: "session-a") == nil, "another version's file is not read")
  }
}
