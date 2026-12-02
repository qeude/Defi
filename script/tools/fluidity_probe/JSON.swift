// JSON that reads and writes like Python's json module: objects keep their key order, integers stay
// integers, and dumps matches json.dumps byte for byte (ensure_ascii, float repr, indent).
// fluidity_report links this file.
import Foundation

struct Object: Equatable {
  private(set) var keys: [String] = []
  private var values: [String: JSON] = [:]

  init(_ pairs: [(String, JSON)] = []) { for (key, value) in pairs { self[key] = value } }

  subscript(key: String) -> JSON? {
    get { values[key] }
    set {
      if values[key] == nil, newValue != nil { keys.append(key) }
      if newValue == nil { keys.removeAll { $0 == key } }
      values[key] = newValue
    }
  }

  var pairs: [(String, JSON)] { keys.map { ($0, values[$0]!) } }
}

enum JSON: Equatable {
  case null, bool(Bool), int(Int), double(Double), string(String), array([JSON]), object(Object)

  static func == (a: JSON, b: JSON) -> Bool {
    switch (a, b) {
    case (.null, .null): return true
    case let (.bool(x), .bool(y)): return x == y
    case let (.string(x), .string(y)): return x == y
    case let (.array(x), .array(y)): return x == y
    case let (.object(x), .object(y)): return x == y
    default:
      if let x = a.number, let y = b.number { return x == y }  // Python: 1 == 1.0
      return false
    }
  }

  var number: Double? {
    switch self {
    case let .int(v): return Double(v)
    case let .double(v): return v
    default: return nil
    }
  }
  var string: String? { if case let .string(v) = self { return v }; return nil }
  var array: [JSON]? { if case let .array(v) = self { return v }; return nil }
  var object: Object? { if case let .object(v) = self { return v }; return nil }
  subscript(key: String) -> JSON? { object?[key] }
  /// Python truthiness.
  var truthy: Bool {
    switch self {
    case .null: return false
    case let .bool(v): return v
    case let .int(v): return v != 0
    case let .double(v): return v != 0
    case let .string(v): return !v.isEmpty
    case let .array(v): return !v.isEmpty
    case let .object(v): return !v.keys.isEmpty
    }
  }

  // MARK: Writing

  /// json.dumps(value) without indent, or json.dumps(value, indent=n).
  func dumps(indent: Int? = nil) -> String {
    var out = ""
    write(to: &out, indent: indent, level: 0)
    return out
  }

  private func write(to out: inout String, indent: Int?, level: Int) {
    switch self {
    case .null: out += "null"
    case let .bool(v): out += v ? "true" : "false"
    case let .int(v): out += String(v)
    case let .double(v): out += JSON.repr(v)
    case let .string(v): JSON.quote(v, into: &out)
    case let .array(items):
      if items.isEmpty { out += "[]"; return }
      out += "["
      for (i, item) in items.enumerated() {
        if i > 0 { out += indent == nil ? ", " : "," }
        if let indent { out += "\n" + String(repeating: " ", count: indent * (level + 1)) }
        item.write(to: &out, indent: indent, level: level + 1)
      }
      if let indent { out += "\n" + String(repeating: " ", count: indent * level) }
      out += "]"
    case let .object(object):
      if object.keys.isEmpty { out += "{}"; return }
      out += "{"
      for (i, (key, value)) in object.pairs.enumerated() {
        if i > 0 { out += indent == nil ? ", " : "," }
        if let indent { out += "\n" + String(repeating: " ", count: indent * (level + 1)) }
        JSON.quote(key, into: &out)
        out += ": "
        value.write(to: &out, indent: indent, level: level + 1)
      }
      if let indent { out += "\n" + String(repeating: " ", count: indent * level) }
      out += "}"
    }
  }

  /// Python's float repr: Swift's description is the same shortest round-trip form.
  static func repr(_ v: Double) -> String {
    if v.isNaN { return "NaN" }
    if v.isInfinite { return v < 0 ? "-Infinity" : "Infinity" }
    return v.description
  }

  private static func quote(_ s: String, into out: inout String) {
    out += "\""
    for unit in s.utf16 {
      switch unit {
      case 0x22: out += "\\\""
      case 0x5C: out += "\\\\"
      case 0x0A: out += "\\n"
      case 0x0D: out += "\\r"
      case 0x09: out += "\\t"
      case 0x08: out += "\\b"
      case 0x0C: out += "\\f"
      case 0x20..<0x7F: out += String(UnicodeScalar(UInt8(unit)))
      default: out += String(format: "\\u%04x", unit)
      }
    }
    out += "\""
  }

  // MARK: Reading

  static func parse(_ data: Data) throws -> JSON {
    var parser = Parser(bytes: [UInt8](data))
    parser.skip()
    let value = try parser.value()
    parser.skip()
    guard parser.i == parser.bytes.count else { throw parser.fail("extra data") }
    return value
  }

  static func parse(_ text: String) throws -> JSON { try parse(Data(text.utf8)) }

  static func load(_ path: String) throws -> JSON {
    try parse(try Data(contentsOf: URL(fileURLWithPath: path)))
  }

  private struct Parser {
    let bytes: [UInt8]
    var i = 0

    func fail(_ message: String) -> Error {
      NSError(domain: "JSON", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(message) at byte \(i)"])
    }

    mutating func skip() {
      while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
    }

    mutating func literal(_ word: String, _ value: JSON) throws -> JSON {
      let w = Array(word.utf8)
      guard i + w.count <= bytes.count, Array(bytes[i..<i + w.count]) == w else { throw fail("bad literal") }
      i += w.count
      return value
    }

    mutating func value() throws -> JSON {
      guard i < bytes.count else { throw fail("unexpected end") }
      switch bytes[i] {
      case UInt8(ascii: "{"):
        i += 1
        var object = Object()
        skip()
        if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(object) }
        while true {
          skip()
          guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail("expected key") }
          let key = try string()
          skip()
          guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("expected :") }
          i += 1
          skip()
          object[key] = try value()
          skip()
          guard i < bytes.count else { throw fail("unexpected end") }
          if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
          if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(object) }
          throw fail("expected , or }")
        }
      case UInt8(ascii: "["):
        i += 1
        var items: [JSON] = []
        skip()
        if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
        while true {
          skip()
          items.append(try value())
          skip()
          guard i < bytes.count else { throw fail("unexpected end") }
          if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
          if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(items) }
          throw fail("expected , or ]")
        }
      case UInt8(ascii: "\""): return .string(try string())
      case UInt8(ascii: "t"): return try literal("true", .bool(true))
      case UInt8(ascii: "f"): return try literal("false", .bool(false))
      case UInt8(ascii: "n"): return try literal("null", .null)
      case UInt8(ascii: "N"): return try literal("NaN", .double(.nan))
      case UInt8(ascii: "I"): return try literal("Infinity", .double(.infinity))
      default: return try number()
      }
    }

    mutating func number() throws -> JSON {
      let start = i
      if i < bytes.count, bytes[i] == UInt8(ascii: "-") {
        i += 1
        if i < bytes.count, bytes[i] == UInt8(ascii: "I") { i += 8; return .double(-.infinity) }
      }
      var isFloat = false
      while i < bytes.count {
        let c = bytes[i]
        if c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") || c == UInt8(ascii: "-") || c == UInt8(ascii: "+") {
        } else if c == UInt8(ascii: ".") || c == UInt8(ascii: "e") || c == UInt8(ascii: "E") {
          isFloat = true
        } else { break }
        i += 1
      }
      let text = String(decoding: bytes[start..<i], as: UTF8.self)
      if !isFloat, let v = Int(text) { return .int(v) }
      guard let v = Double(text) else { throw fail("bad number") }
      return .double(v)
    }

    mutating func string() throws -> String {
      i += 1
      var units: [UInt16] = []
      var run: [UInt8] = []
      func flush() { units += String(decoding: run, as: UTF8.self).utf16; run.removeAll() }
      while i < bytes.count {
        let c = bytes[i]
        if c == UInt8(ascii: "\"") { i += 1; flush(); return String(decoding: units, as: UTF16.self) }
        if c == UInt8(ascii: "\\") {
          flush()
          guard i + 1 < bytes.count else { break }
          let e = bytes[i + 1]
          i += 2
          switch e {
          case UInt8(ascii: "n"): units.append(0x0A)
          case UInt8(ascii: "r"): units.append(0x0D)
          case UInt8(ascii: "t"): units.append(0x09)
          case UInt8(ascii: "b"): units.append(0x08)
          case UInt8(ascii: "f"): units.append(0x0C)
          case UInt8(ascii: "u"):
            guard i + 4 <= bytes.count, let v = UInt16(String(decoding: bytes[i..<i + 4], as: UTF8.self), radix: 16)
            else { throw fail("bad escape") }
            units.append(v)
            i += 4
          default: units.append(UInt16(e))
          }
          continue
        }
        run.append(c)
        i += 1
      }
      throw fail("unterminated string")
    }
  }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
  ExpressibleByArrayLiteral, ExpressibleByNilLiteral
{
  init(stringLiteral value: String) { self = .string(value) }
  init(integerLiteral value: Int) { self = .int(value) }
  init(floatLiteral value: Double) { self = .double(value) }
  init(arrayLiteral elements: JSON...) { self = .array(elements) }
  init(nilLiteral: ()) { self = .null }
}

/// Python's round(x, digits): the nearest double to x correctly rounded to that many decimals.
func pyRound(_ x: Double, _ digits: Int) -> Double {
  guard x.isFinite else { return x }
  return Double(String(format: "%.\(digits)f", x))!
}

/// Python's round(x): half to even, as an integer.
func pyRound(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }
