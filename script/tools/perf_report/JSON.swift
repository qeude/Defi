import Foundation

// An ordered JSON value, so results.json keeps meta.json's key order and Python's json.dumps layout,
// which JSONSerialization would sort and reformat.
indirect enum JSON {
  case null, bool(Bool), int(Int), double(Double), string(String), array([JSON]), object([(String, JSON)])

  /// json.dumps(value, indent=2) with its default ensure_ascii.
  func dump(_ indent: String = "") -> String {
    let inner = indent + "  "
    switch self {
    case .null: return "null"
    case .bool(let value): return value ? "true" : "false"
    case .int(let value): return String(value)
    case .double(let value): return value.description  // shortest round-trip repr, like Python's float repr
    case .string(let value): return JSON.quote(value)
    case .array(let items):
      if items.isEmpty { return "[]" }
      return "[\n" + items.map { inner + $0.dump(inner) }.joined(separator: ",\n") + "\n\(indent)]"
    case .object(let fields):
      if fields.isEmpty { return "{}" }
      return "{\n" + fields.map { inner + JSON.quote($0.0) + ": " + $0.1.dump(inner) }.joined(separator: ",\n") + "\n\(indent)}"
    }
  }

  /// str(value) as a Python f-string shows it.
  var text: String {
    switch self {
    case .string(let value): return value
    case .null: return "None"
    case .bool(let value): return value ? "True" : "False"
    default: return dump()
    }
  }

  static func quote(_ string: String) -> String {
    var out = "\""
    for unit in string.utf16 {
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
    return out + "\""
  }

  static func parse(_ text: String) throws -> JSON {
    var parser = Parser(bytes: Array(text.utf8))
    let value = try parser.value()
    parser.skipSpace()
    guard parser.index == parser.bytes.count else { throw parser.error("trailing data") }
    return value
  }

  private struct Parser {
    let bytes: [UInt8]
    var index = 0

    func error(_ message: String) -> ReportError { ReportError(description: "meta.json: \(message) at byte \(index)") }

    mutating func skipSpace() {
      while index < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 }
    }

    mutating func expect(_ literal: String) throws {
      let expected = Array(literal.utf8)
      guard bytes[index...].starts(with: expected) else { throw error("expected \(literal)") }
      index += expected.count
    }

    mutating func value() throws -> JSON {
      skipSpace()
      guard index < bytes.count else { throw error("unexpected end") }
      switch bytes[index] {
      case UInt8(ascii: "{"):
        index += 1
        var fields: [(String, JSON)] = []
        skipSpace()
        if bytes.indices.contains(index), bytes[index] == UInt8(ascii: "}") { index += 1; return .object(fields) }
        while true {
          skipSpace()
          guard case .string(let key) = try value() else { throw error("expected a key") }
          skipSpace()
          try expect(":")
          let item = try value()
          // json.loads keeps the last value of a repeated key, at the key's first position.
          if let existing = fields.firstIndex(where: { $0.0 == key }) { fields[existing].1 = item } else { fields.append((key, item)) }
          skipSpace()
          if bytes.indices.contains(index), bytes[index] == UInt8(ascii: ",") { index += 1; continue }
          try expect("}")
          return .object(fields)
        }
      case UInt8(ascii: "["):
        index += 1
        var items: [JSON] = []
        skipSpace()
        if bytes.indices.contains(index), bytes[index] == UInt8(ascii: "]") { index += 1; return .array(items) }
        while true {
          items.append(try value())
          skipSpace()
          if bytes.indices.contains(index), bytes[index] == UInt8(ascii: ",") { index += 1; continue }
          try expect("]")
          return .array(items)
        }
      case UInt8(ascii: "\""): return .string(try string())
      case UInt8(ascii: "t"): try expect("true"); return .bool(true)
      case UInt8(ascii: "f"): try expect("false"); return .bool(false)
      case UInt8(ascii: "n"): try expect("null"); return .null
      default:
        let start = index
        while index < bytes.count, "+-0123456789.eE".utf8.contains(bytes[index]) { index += 1 }
        let literal = String(decoding: bytes[start..<index], as: UTF8.self)
        if !literal.contains(where: { ".eE".contains($0) }), let int = Int(literal) { return .int(int) }
        guard let double = Double(literal) else { throw error("bad number \(literal)") }
        return .double(double)
      }
    }

    mutating func string() throws -> String {
      index += 1
      var units: [UInt16] = []
      while true {
        guard index < bytes.count else { throw error("unterminated string") }
        let byte = bytes[index]
        index += 1
        if byte == UInt8(ascii: "\"") { break }
        if byte != UInt8(ascii: "\\") {
          // Copy the raw UTF-8 run up to the next quote or escape as UTF-16.
          var end = index
          while end < bytes.count, bytes[end] != UInt8(ascii: "\""), bytes[end] != UInt8(ascii: "\\") { end += 1 }
          units += String(decoding: bytes[(index - 1)..<end], as: UTF8.self).utf16
          index = end
          continue
        }
        guard index < bytes.count else { throw error("unterminated escape") }
        let escape = bytes[index]
        index += 1
        switch escape {
        case UInt8(ascii: "n"): units.append(0x0A)
        case UInt8(ascii: "t"): units.append(0x09)
        case UInt8(ascii: "r"): units.append(0x0D)
        case UInt8(ascii: "b"): units.append(0x08)
        case UInt8(ascii: "f"): units.append(0x0C)
        case UInt8(ascii: "u"):
          guard index + 4 <= bytes.count, let unit = UInt16(String(decoding: bytes[index..<index + 4], as: UTF8.self), radix: 16)
          else { throw error("bad \\u escape") }
          units.append(unit)
          index += 4
        default: units.append(UInt16(escape))
        }
      }
      return String(decoding: units, as: UTF16.self)
    }
  }
}
