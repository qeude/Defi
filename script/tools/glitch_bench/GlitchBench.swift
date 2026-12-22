// Glitch bench: counts visible glitches, focus errors and incoherent states per scenario.
// script/glitch.sh starts it under the desktop reservation, with the build under test as the only daemon.
// Usage: glitch_bench APP OUT --config FILE [--scenarios a,b] [--rounds N] [--seed S] [--instant] [--tools DIR]
// APP is a Defi.app whose bundle identifier holds Accessibility and Screen Recording grants; OUT gets
// events.jsonl, camera.jsonl, checks.jsonl and summary.json. Analysis needs only those files:
// glitch_bench --analyze OUT re-scores a finished run.
// Build: script/dev.sh --build
import Foundation

/// Python's random.Random(seed): MT19937 seeded with init_by_array, and the same draws for
/// choice, uniform and randrange, so a given --seed replays the directions and pauses of older runs.
struct SeededRandom {
  private var state = [UInt32](repeating: 0, count: 624)
  private var index = 624

  init(seed: Int) {
    var key: [UInt32] = []
    var value = seed.magnitude
    repeat { key.append(UInt32(truncatingIfNeeded: value)); value >>= 32 } while value > 0
    state[0] = 19_650_218
    for i in 1..<624 { state[i] = 1_812_433_253 &* (state[i - 1] ^ (state[i - 1] >> 30)) &+ UInt32(i) }
    var i = 1, j = 0
    for _ in 0..<max(624, key.count) {
      state[i] = (state[i] ^ ((state[i - 1] ^ (state[i - 1] >> 30)) &* 1_664_525)) &+ key[j] &+ UInt32(j)
      i += 1; j += 1
      if i >= 624 { state[0] = state[623]; i = 1 }
      if j >= key.count { j = 0 }
    }
    for _ in 0..<623 {
      state[i] = (state[i] ^ ((state[i - 1] ^ (state[i - 1] >> 30)) &* 1_566_083_941)) &- UInt32(i)
      i += 1
      if i >= 624 { state[0] = state[623]; i = 1 }
    }
    state[0] = 0x8000_0000
  }

  private mutating func next32() -> UInt32 {
    if index >= 624 {
      for k in 0..<624 {
        let y = (state[k] & 0x8000_0000) | (state[(k + 1) % 624] & 0x7fff_ffff)
        state[k] = state[(k + 397) % 624] ^ (y >> 1) ^ (y & 1 == 0 ? 0 : 0x9908_b0df)
      }
      index = 0
    }
    var y = state[index]
    index += 1
    y ^= y >> 11
    y ^= (y << 7) & 0x9d2c_5680
    y ^= (y << 15) & 0xefc6_0000
    return y ^ (y >> 18)
  }

  mutating func random() -> Double {
    let a = Double(next32() >> 5), b = Double(next32() >> 6)
    return (a * 67_108_864 + b) / 9_007_199_254_740_992
  }

  mutating func randrange(_ count: Int) -> Int {
    let bits = Int.bitWidth - count.leadingZeroBitCount  // _randbelow; counts here stay under 2^32
    var r: Int
    repeat { r = Int(next32() >> UInt32(32 - bits)) } while r >= count
    return r
  }

  mutating func choice(_ values: [String]) -> String { values[randrange(values.count)] }
  mutating func uniform(_ low: Double, _ high: Double) -> Double { low + (high - low) * random() }
}

struct Options {
  var app: String?
  var out: String?
  var tools = home.appendingPathComponent("defi-glitch/tools").path
  var scenarios = scenarioNames.joined(separator: ",")
  var rounds = 1
  var seed = 1
  var analyze = false
  // Without Screen Recording the overlay is off and windows move at once: no motion to judge.
  var instant = false
  var config = ""

  init(_ arguments: [String]) throws {
    var rest = arguments[...]
    func value(_ flag: String, _ inline: String?) throws -> String {
      if let inline { return inline }
      guard let next = rest.popFirst() else { throw BenchError("argument \(flag): expected one argument") }
      return next
    }
    var positional: [String] = []
    while let argument = rest.popFirst() {
      let parts = argument.split(separator: "=", maxSplits: 1).map(String.init)
      let flag = parts[0], inline = parts.count > 1 ? parts[1] : nil
      switch flag {
      case "--tools": tools = try value(flag, inline)
      case "--config": config = try value(flag, inline)
      case "--scenarios": scenarios = try value(flag, inline)
      case "--rounds": rounds = try Int(value(flag, inline)) ?? { throw BenchError("argument --rounds: invalid int value") }()
      case "--seed": seed = try Int(value(flag, inline)) ?? { throw BenchError("argument --seed: invalid int value") }()
      case "--analyze": analyze = true
      case "--instant": instant = true
      case "-h", "--help":
        print("usage: glitch_bench [--config CONFIG] [--tools TOOLS] [--scenarios SCENARIOS] [--rounds ROUNDS] [--seed SEED] [--analyze] [--instant] [app] [out]")
        exit(0)
      default:
        guard !argument.hasPrefix("--") else { throw BenchError("unrecognized arguments: \(argument)") }
        positional.append(argument)
      }
    }
    guard positional.count <= 2 else { throw BenchError("unrecognized arguments: \(positional.dropFirst(2).joined(separator: " "))") }
    app = positional.first
    out = positional.count > 1 ? positional[1] : nil
  }
}

let scenarioNames = scenarios.map(\.0)

func runBench(_ options: Options) throws {
  guard let app = options.app, let outPath = options.out else { throw BenchError("APP and OUT are required") }
  try refuseAlerts()  // before the setup holds the desktop for nothing
  let out = URL(fileURLWithPath: outPath).standardizedFileURL
  try FileManager.default.createDirectory(at: out.appendingPathComponent("fixtures"), withIntermediateDirectories: true)
  let tools = URL(fileURLWithPath: options.tools).standardizedFileURL
  let camera = process([tools.appendingPathComponent("GlitchCamera").path, out.appendingPathComponent("camera.jsonl").path,
                        hues.map(pythonRepr).joined(separator: ",")])
  let cameraInput = Pipe(), cameraOutput = Pipe()
  let cameraErr = out.appendingPathComponent("camera.err")
  FileManager.default.createFile(atPath: cameraErr.path, contents: nil)
  camera.standardInput = cameraInput
  camera.standardOutput = cameraOutput
  camera.standardError = try FileHandle(forWritingTo: cameraErr)
  try camera.run()
  if LineReader(cameraOutput.fileHandleForReading).readLine()?.trimmingCharacters(in: .whitespaces) != "ready" {
    throw Abort("camera failed: " + ((try? String(contentsOf: cameraErr, encoding: .utf8)) ?? ""))
  }
  let bench = try Bench(app: app, out: out, tools: tools, config: options.config)
  bench.instant = options.instant
  bench.logEvent("mode", ["instant": JSON(options.instant)])
  var rng = SeededRandom(seed: options.seed)
  do {
    defer {
      try? cameraInput.fileHandleForWriting.close()
      if !wait(camera, timeout: 10) { print("camera did not stop within 10 s") }
      for fixture in bench.fixtures { fixture.quit() }
    }
    bench.scenario = "setup"
    try setup(bench)
    bench.lastCounters = counters(try bench.status())
    for name in options.scenarios.split(separator: ",", omittingEmptySubsequences: false).map(String.init) {
      bench.scenario = name
      print("scenario", name)
      try refuseAlerts()
      do {
        guard let scenario = scenarios.first(where: { $0.0 == name })?.1 else { throw BenchError("KeyError('\(name)')") }
        try scenario(bench, &rng, options.rounds)
      } catch let error as Abort {
        throw error
      } catch {  // a broken scenario is a defect, not the end of the run
        bench.check("scenario_error", false, ["error": JSON(String(describing: error))])
        try bench.command("workspace", bench.homeWorkspace)
      }
    }
  }
  let summary = try analyze(out)
  print(summary["scenarios"].encoded(indent: 1))
  print("blind actions", summary["blind_actions"].encoded(), "start fraction", summary["start_fraction"].encoded(),
        "camera errors", summary["camera_errors"].encoded())
}

public enum GlitchBench {
  public static func main(_ arguments: [String]) {
    setvbuf(stdout, nil, _IOLBF, 0)
    signal(SIGPIPE, SIG_IGN)  // a fixture that died must fail its scenario, not the bench
    do {
      let options = try Options(arguments)
      if options.analyze {
        guard let path = options.out ?? options.app else { throw BenchError("--analyze needs OUT") }
        print(try analyze(URL(fileURLWithPath: path))["scenarios"].encoded(indent: 1))
      } else {
        try runBench(options)
      }
    } catch {
      FileHandle.standardError.write(Data("glitch_bench: \(error)\n".utf8))
      exit(1)
    }
  }
}
