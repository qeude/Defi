import Foundation

// The bench's loosely shaped JSON lines. Objects keep their key order, numbers whether they were
// integers, and the encoder writes json.dumps's layout, so summaries compare with older runs'.
enum JSON: Hashable, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByStringLiteral,
  ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral, ExpressibleByNilLiteral
{
  case null
  case bool(Bool)
  case number(Double, isInt: Bool)
  case string(String)
  case array([JSON])
  case object(JSONObject)

  init(integerLiteral value: Int) { self = .number(Double(value), isInt: true) }
  init(floatLiteral value: Double) { self = .number(value, isInt: false) }
  init(stringLiteral value: String) { self = .string(value) }
  init(booleanLiteral value: Bool) { self = .bool(value) }
  init(arrayLiteral elements: JSON...) { self = .array(elements) }
  init(nilLiteral: ()) { self = .null }
  init(_ value: Int) { self = .number(Double(value), isInt: true) }
  init(_ value: Double) { self = .number(value, isInt: false) }
  init(_ value: String) { self = .string(value) }
  init(_ value: Bool) { self = .bool(value) }
  init(_ value: Int?) { self = value.map { JSON($0) } ?? .null }
  init(_ value: String?) { self = value.map { JSON($0) } ?? .null }
  init(_ values: [Int]) { self = .array(values.map { JSON($0) }) }
  init(_ values: [String]) { self = .array(values.map { JSON($0) }) }
  init(_ pairs: KeyValuePairs<String, JSON>) {
    var object = JSONObject()
    for (key, value) in pairs { object[key] = value }
    self = .object(object)
  }

  // 1 == 1.0: camera and fixture numbers mix both.
  static func == (a: JSON, b: JSON) -> Bool {
    switch (a, b) {
    case (.null, .null): return true
    case let (.bool(x), .bool(y)): return x == y
    case let (.number(x, _), .number(y, _)): return x == y
    case let (.string(x), .string(y)): return x == y
    case let (.array(x), .array(y)): return x == y
    case let (.object(x), .object(y)): return x == y
    default: return false
    }
  }

  func hash(into hasher: inout Hasher) {
    switch self {
    case .null: hasher.combine(0)
    case .bool(let value): hasher.combine(value)
    case .number(let value, _): hasher.combine(value)
    case .string(let value): hasher.combine(value)
    case .array(let value): hasher.combine(value)
    case .object(let value): hasher.combine(value)
    }
  }

  subscript(key: String) -> JSON {
    get { if case .object(let object) = self { return object[key] ?? .null } else { return .null } }
    set {
      guard case .object(var object) = self else { return }
      object[key] = newValue
      self = .object(object)
    }
  }

  subscript(index: Int) -> JSON {
    guard case .array(let array) = self, !array.isEmpty else { return .null }
    let position = index < 0 ? array.count + index : index
    return array.indices.contains(position) ? array[position] : .null
  }

  func has(_ key: String) -> Bool {
    if case .object(let object) = self { return object[key] != nil }
    return false
  }

  var isNull: Bool { self == .null }
  var double: Double { if case .number(let value, _) = self { return value } else { return 0 } }
  var int: Int? { if case .number(let value, _) = self { return Int(exactly: value) } else { return nil } }
  var string: String? { if case .string(let value) = self { return value } else { return nil } }
  var array: [JSON] { if case .array(let value) = self { return value } else { return [] } }
  var object: JSONObject? { if case .object(let value) = self { return value } else { return nil } }
  var truthy: Bool {
    switch self {
    case .null: return false
    case .bool(let value): return value
    case .number(let value, _): return value != 0
    case .string(let value): return !value.isEmpty
    case .array(let value): return !value.isEmpty
    case .object(let value): return !value.keys.isEmpty
    }
  }

  static func - (a: JSON, b: JSON) -> JSON {
    .number(a.double - b.double, isInt: a.isInteger && b.isInteger)
  }

  var isInteger: Bool { if case .number(_, let isInt) = self { return isInt } else { return false } }

  // MARK: Encoding, as json.dumps(value) or json.dumps(value, indent=N)

  func encoded(indent: Int? = nil) -> String {
    var out = ""
    write(to: &out, indent: indent, level: 0)
    return out
  }

  private func write(to out: inout String, indent: Int?, level: Int) {
    switch self {
    case .null: out += "null"
    case .bool(let value): out += value ? "true" : "false"
    case .number(let value, let isInt): out += isInt ? String(Int(value)) : pythonRepr(value)
    case .string(let value): JSON.writeString(value, to: &out)
    case .array(let values):
      guard !values.isEmpty else { out += "[]"; return }
      out += "["
      for (index, value) in values.enumerated() {
        out += JSON.separator(index == 0, indent: indent, level: level + 1)
        value.write(to: &out, indent: indent, level: level + 1)
      }
      out += JSON.closing(indent: indent, level: level) + "]"
    case .object(let object):
      guard !object.keys.isEmpty else { out += "{}"; return }
      out += "{"
      for (index, key) in object.keys.enumerated() {
        out += JSON.separator(index == 0, indent: indent, level: level + 1)
        JSON.writeString(key, to: &out)
        out += ": "
        object[key]!.write(to: &out, indent: indent, level: level + 1)
      }
      out += JSON.closing(indent: indent, level: level) + "}"
    }
  }

  private static func separator(_ first: Bool, indent: Int?, level: Int) -> String {
    guard let indent else { return first ? "" : ", " }
    return (first ? "" : ",") + "\n" + String(repeating: " ", count: indent * level)
  }

  private static func closing(indent: Int?, level: Int) -> String {
    guard let indent else { return "" }
    return "\n" + String(repeating: " ", count: indent * level)
  }

  // ensure_ascii, as json.dumps does by default.
  private static func writeString(_ value: String, to out: inout String) {
    out += "\""
    for unit in value.utf16 {
      switch unit {
      case 0x22: out += "\\\""
      case 0x5C: out += "\\\\"
      case 0x0A: out += "\\n"
      case 0x0D: out += "\\r"
      case 0x09: out += "\\t"
      case 0x08: out += "\\b"
      case 0x0C: out += "\\f"
      case 0x20..<0x7F: out.unicodeScalars.append(Unicode.Scalar(unit)!)
      default: out += String(format: "\\u%04x", unit)
      }
    }
    out += "\""
  }

  // MARK: Parsing

  struct ParseError: Error, CustomStringConvertible {
    let offset: Int
    var description: String { "invalid JSON at byte \(offset)" }
  }

  static func parse(_ text: String) throws -> JSON {
    var parser = Parser(bytes: Array(text.utf8))
    let value = try parser.value()
    parser.skipSpace()
    guard parser.index == parser.bytes.count else { throw ParseError(offset: parser.index) }
    return value
  }

  private struct Parser {
    let bytes: [UInt8]
    var index = 0

    mutating func skipSpace() {
      while index < bytes.count, [0x20, 0x0A, 0x0D, 0x09].contains(bytes[index]) { index += 1 }
    }

    mutating func value() throws -> JSON {
      skipSpace()
      guard index < bytes.count else { throw ParseError(offset: index) }
      switch bytes[index] {
      case UInt8(ascii: "{"):
        index += 1
        var object = JSONObject()
        skipSpace()
        if peek(UInt8(ascii: "}")) { return .object(object) }
        repeat {
          skipSpace()
          guard case .string(let key) = try value() else { throw ParseError(offset: index) }
          skipSpace()
          try expect(UInt8(ascii: ":"))
          object[key] = try value()
          skipSpace()
        } while peek(UInt8(ascii: ","))
        try expect(UInt8(ascii: "}"))
        return .object(object)
      case UInt8(ascii: "["):
        index += 1
        var array: [JSON] = []
        skipSpace()
        if peek(UInt8(ascii: "]")) { return .array(array) }
        repeat {
          array.append(try value())
          skipSpace()
        } while peek(UInt8(ascii: ","))
        try expect(UInt8(ascii: "]"))
        return .array(array)
      case UInt8(ascii: "\""):
        return .string(try string())
      case UInt8(ascii: "t"): try literal("true"); return .bool(true)
      case UInt8(ascii: "f"): try literal("false"); return .bool(false)
      case UInt8(ascii: "n"): try literal("null"); return .null
      case UInt8(ascii: "N"): try literal("NaN"); return .number(.nan, isInt: false)
      case UInt8(ascii: "I"): try literal("Infinity"); return .number(.infinity, isInt: false)
      default:
        if bytes[index] == UInt8(ascii: "-"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "I") {
          index += 1
          try literal("Infinity")
          return .number(-.infinity, isInt: false)
        }
        let start = index
        var isInt = true
        while index < bytes.count, let byte = Optional(bytes[index]),
          (0x30...0x39).contains(byte) || [UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."),
                                            UInt8(ascii: "e"), UInt8(ascii: "E")].contains(byte)
        {
          if !(0x30...0x39).contains(byte) && byte != UInt8(ascii: "-") { isInt = false }
          index += 1
        }
        guard let number = Double(String(decoding: bytes[start..<index], as: UTF8.self)) else {
          throw ParseError(offset: start)
        }
        return .number(number, isInt: isInt)
      }
    }

    mutating func peek(_ byte: UInt8) -> Bool {
      guard index < bytes.count, bytes[index] == byte else { return false }
      index += 1
      return true
    }

    mutating func expect(_ byte: UInt8) throws {
      guard peek(byte) else { throw ParseError(offset: index) }
    }

    mutating func literal(_ word: String) throws {
      let expected = Array(word.utf8)
      guard index + expected.count <= bytes.count, Array(bytes[index..<index + expected.count]) == expected else {
        throw ParseError(offset: index)
      }
      index += expected.count
    }

    mutating func string() throws -> String {
      try expect(UInt8(ascii: "\""))
      var units: [UInt16] = []
      var raw: [UInt8] = []
      func flush() { units += String(decoding: raw, as: UTF8.self).utf16; raw.removeAll() }
      while index < bytes.count {
        let byte = bytes[index]
        index += 1
        if byte == UInt8(ascii: "\"") {
          flush()
          return String(decoding: units, as: UTF16.self)
        }
        guard byte == UInt8(ascii: "\\") else { raw.append(byte); continue }
        flush()
        guard index < bytes.count else { break }
        let escape = bytes[index]
        index += 1
        switch escape {
        case UInt8(ascii: "n"): units.append(0x0A)
        case UInt8(ascii: "r"): units.append(0x0D)
        case UInt8(ascii: "t"): units.append(0x09)
        case UInt8(ascii: "b"): units.append(0x08)
        case UInt8(ascii: "f"): units.append(0x0C)
        case UInt8(ascii: "u"):
          guard index + 4 <= bytes.count,
            let unit = UInt16(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
          else { throw ParseError(offset: index) }
          units.append(unit)
          index += 4
        default: units.append(UInt16(escape))
        }
      }
      throw ParseError(offset: index)
    }
  }
}

/// A JSON object that keeps insertion order; equality ignores it.
struct JSONObject: Hashable {
  private(set) var keys: [String] = []
  private var values: [String: JSON] = [:]

  subscript(key: String) -> JSON? {
    get { values[key] }
    set {
      if values[key] == nil, newValue != nil { keys.append(key) }
      if newValue == nil { keys.removeAll { $0 == key } }
      values[key] = newValue
    }
  }

  var pairs: [(String, JSON)] { keys.map { ($0, values[$0]!) } }

  static func == (a: JSONObject, b: JSONObject) -> Bool { a.values == b.values }
  func hash(into hasher: inout Hasher) { hasher.combine(values) }
}

/// repr(float): the shortest round-tripping digits, in exponent form below 1e-4 and from 1e16 on.
func pythonRepr(_ value: Double) -> String {
  if value.isNaN { return "NaN" }
  if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
  if value == 0 { return value.sign == .minus ? "-0.0" : "0.0" }
  // Swift's description has the same shortest digits; only the layout differs.
  var text = "\(abs(value))"
  var exponent = 0
  if let e = text.firstIndex(where: { $0 == "e" || $0 == "E" }) {
    exponent = Int(text[text.index(after: e)...])!
    text = String(text[..<e])
  }
  let parts = text.split(separator: ".", omittingEmptySubsequences: false)
  let whole = String(parts[0]), fraction = parts.count > 1 ? String(parts[1]) : ""
  var digits = whole + fraction
  var point = whole.count + exponent  // digits[0..<point] is the integer part
  let leading = digits.prefix { $0 == "0" }.count
  digits.removeFirst(leading)
  point -= leading
  while digits.hasSuffix("0") && digits.count > 1 { digits.removeLast() }
  let scientific = point - 1
  let sign = value < 0 ? "-" : ""
  if scientific < -4 || scientific >= 16 {
    let mantissa = digits.count > 1 ? "\(digits.first!).\(digits.dropFirst())" : digits
    return sign + mantissa + "e" + (scientific < 0 ? "-" : "+") + String(format: "%02d", abs(scientific))
  }
  if point <= 0 { return sign + "0." + String(repeating: "0", count: -point) + digits }
  if point >= digits.count { return sign + digits + String(repeating: "0", count: point - digits.count) + ".0" }
  return sign + digits.prefix(point) + "." + digits.dropFirst(point)
}

/// round(value, places): correctly rounded on the exact binary value, as Python does.
func pythonRound(_ value: Double, _ places: Int) -> Double {
  Double(String(format: "%.\(places)f", value))!
}

/// round(value): to the nearest integer, ties to even.
func pythonRound(_ value: Double) -> Int { Int(value.rounded(.toNearestOrEven)) }
