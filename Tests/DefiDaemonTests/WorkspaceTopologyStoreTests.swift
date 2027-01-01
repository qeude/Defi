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

  /// A build that knows only the display's pins refuses a session where `pin` holds anything else.
  @Test(arguments: [ColumnPin.left, .right, .workspaceLeft, .workspaceRight])
  func `An older build still reads a session with a workspace's pinned column`(pin: ColumnPin) throws {
    var column = Column(window: WindowID(rawValue: 1), width: .fraction(0.5))
    column.pin = pin
    let data = try JSONEncoder().encode(column)
    #expect(try JSONDecoder().decode(Column.self, from: data) == column)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["pin"] as? String == (pin.staysOnWorkspace ? nil : pin.rawValue))
  }
}
