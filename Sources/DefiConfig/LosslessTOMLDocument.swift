import Foundation
import TOMLDecoder

package struct LosslessTOMLDocument {
  private var lines: [String]
  private let newline: String
  private var hasFinalNewline: Bool

  package init(_ source: String) {
    newline = source.contains("\r\n") ? "\r\n" : "\n"
    hasFinalNewline = source.hasSuffix("\n")
    // A mixed file splits at every newline and is written back with one style.
    let normalized = newline == "\r\n"
      ? source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
      : source
    lines = normalized.components(separatedBy: newline)
    if hasFinalNewline { lines.removeLast() }
    if lines == [""] { lines.removeAll() }
  }

  package mutating func set(table: String, key: String, value: String?, occurrence: Int = 0) {
    var (start, end) = range(of: table, occurrence: occurrence)
    if start == nil {
      guard table != "rules" else { return }
      if !table.isEmpty {
        guard value != nil else { return }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
          lines.removeLast()
        }
        if !lines.isEmpty { lines.append("") }
        lines.append("[\(table)]")
        start = lines.count - 1
        end = lines.count
      } else {
        start = 0
        end =
          lines.firstIndex(where: isTableHeader).map(leadingCommentStart(before:))
          ?? lines.endIndex
      }
    }
    guard let start else { return }
    let sectionStart = table.isEmpty ? 0 : start + 1
    let sectionEnd = end ?? lines.endIndex
    if let index = assignmentIndex(for: key, in: sectionStart..<sectionEnd) {
      guard let equals = firstEquals(in: lines[index]) else { return }
      let (valueEnd, comments) = assignmentEnd(after: index, equals: equals)
      if let value {
        lines[index] = replacingValue(in: lines[index], with: value)
        if valueEnd > index + 1 {
          lines.removeSubrange((index + 1)..<valueEnd)
        }
        let continuationComments = comments.filter { $0.line > index }.map { $0.text }
        if !continuationComments.isEmpty {
          lines.insert(contentsOf: continuationComments, at: index + 1)
        }
      } else {
        lines.removeSubrange(index..<valueEnd)
        if !comments.isEmpty {
          lines.insert(contentsOf: comments.map { $0.text }, at: index)
        }
      }
      return
    }
    guard let value else { return }
    let insertion = "\(Self.quotedKey(key)) = \(value)"
    // Keep the blank lines that separate this table from the next one after the new key.
    var insertionIndex = sectionEnd
    while insertionIndex > sectionStart,
      lines[insertionIndex - 1].trimmingCharacters(in: .whitespaces).isEmpty
    {
      insertionIndex -= 1
    }
    lines.insert(insertion, at: insertionIndex)
  }

  /// Writes TOML values as the inline table `key`, or into `[table.key]` when the file has one.
  package mutating func setMap(table: String, key: String, values: [String: String]) {
    let nested = "\(table).\(key)"
    guard let start = range(of: nested).0 else {
      let entries = values.sorted { $0.key < $1.key }.map { "\(tomlString($0.key)) = \($0.value)" }
      return set(table: table, key: key, value: entries.isEmpty ? nil : "{ \(entries.joined(separator: ", ")) }")
    }
    guard !values.isEmpty else { return removeTable(nested) }
    var index = start + 1
    while index < lines.endIndex, !isTableHeader(lines[index]) {
      guard let name = assignmentKey(in: lines[index]), let equals = firstEquals(in: lines[index]) else {
        index += 1
        continue
      }
      if values[name] == nil {
        set(table: nested, key: name, value: nil)
      } else {
        index = assignmentEnd(after: index, equals: equals).0
      }
    }
    for (name, written) in values.sorted(by: { $0.key < $1.key }) where value(table: nested, key: name) != written {
      set(table: nested, key: name, value: written)
    }
  }

  /// The value's source text as the file spells it, without a trailing comment.
  package func value(table: String, key: String, occurrence: Int = 0) -> String? {
    let (start, end) = range(of: table, occurrence: occurrence)
    let sectionStart: Int
    if table.isEmpty {
      sectionStart = 0
    } else if let start {
      sectionStart = start + 1
    } else {
      return nil
    }
    let sectionEnd = table.isEmpty
      ? lines.firstIndex(where: isTableHeader) ?? lines.endIndex : end ?? lines.endIndex
    guard let index = assignmentIndex(for: key, in: sectionStart..<sectionEnd),
      let equals = firstEquals(in: lines[index])
    else { return nil }
    func uncommented(_ line: String) -> String {
      commentStart(in: line).map { String(line[..<$0]) } ?? line
    }
    let valueEnd = assignmentEnd(after: index, equals: equals).0
    let first = String(lines[index][lines[index].index(after: equals)...])
    let opening = first.trimmingCharacters(in: .whitespaces)
    // A `#` inside a multiline string is text; `commentStart` reads one line at a time.
    let multilineString = opening.hasPrefix("'''") || opening.hasPrefix(#"""""#)
    let text = ([first] + lines[(index + 1)..<valueEnd]).map { multilineString ? $0 : uncommented($0) }
      .joined(separator: "\n")
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Whether the file sets the key in any TOML form. `value` and `set` only see it under its own `[table]` header.
  package func defines(table: String, key: String) -> Bool {
    guard var parent = try? TOMLTable(source: render()) else { return false }
    for name in table.isEmpty ? [] : dottedKey(table) {
      guard let next = try? parent.table(forKey: name) else { return false }
      parent = next
    }
    return parent.contains(key: key)
  }

  package mutating func appendArrayTable(_ table: String, values: [(String, String)]) {
    guard !table.isEmpty else { return }
    while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
      lines.removeLast()
    }
    if !lines.isEmpty { lines.append("") }
    lines.append("[[\(table)]]")
    lines.append(contentsOf: values.map { "\(Self.quotedKey($0.0)) = \($0.1)" })
    hasFinalNewline = true
  }

  /// Renames a key in place, keeping its value, comments, and quoting style.
  package mutating func renameKey(table: String, from old: String, to new: String) {
    let (start, end) = range(of: table)
    guard let start else { return }
    let sectionStart = table.isEmpty ? 0 : start + 1
    guard let index = assignmentIndex(for: old, in: sectionStart..<(end ?? lines.endIndex)),
      let equals = firstEquals(in: lines[index])
    else { return }
    let line = lines[index]
    let written = line[..<equals]
    let indent = written.prefix { $0 == " " || $0 == "\t" }
    let spacing = String(written.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
    let quoted = written.trimmingCharacters(in: .whitespaces).hasPrefix("\"")
    let key = quoted
      ? "\"\(new.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
      : Self.quotedKey(new)
    lines[index] = indent + key + spacing + line[equals...]
  }

  /// Removes a standard table with its header and the comments right above it.
  package mutating func removeTable(_ table: String) {
    guard !table.isEmpty else { return }
    let (start, end) = range(of: table)
    guard let start else { return }
    lines.removeSubrange(leadingCommentStart(before: start)..<(end ?? lines.endIndex))
  }

  package func arrayTableCount(_ table: String) -> Int { ranges(of: table).count }

  package mutating func removeArrayTable(_ table: String, occurrence: Int) {
    let sections = ranges(of: table)
    guard sections.indices.contains(occurrence) else { return }
    lines.removeSubrange(sections[occurrence])
  }

  package mutating func moveArrayTable(_ table: String, from source: Int, to destination: Int) {
    let sections = ranges(of: table)
    guard sections.indices.contains(source), sections.indices.contains(destination),
      source != destination
    else { return }
    let chunks = sections.map { Array(lines[$0]) }
    var reordered = chunks
    let moved = reordered.remove(at: source)
    reordered.insert(moved, at: destination)
    for index in sections.indices.reversed() {
      lines.replaceSubrange(sections[index], with: reordered[index])
    }
  }


  package func render() -> String {
    lines.joined(separator: newline) + (hasFinalNewline ? newline : "")
  }

  private func range(of table: String, occurrence: Int = 0) -> (Int?, Int?) {
    guard !table.isEmpty else {
      return (
        0,
        lines.firstIndex(where: isTableHeader).map(leadingCommentStart(before:)) ?? lines.endIndex
      )
    }
    let matches = lines.indices.filter { index in
      guard let header = tableHeader(in: lines[index]) else { return false }
      return header.name == canonicalName(table) && header.isArray == (table == "rules")
    }
    guard matches.indices.contains(occurrence) else { return (nil, nil) }
    let header = matches[occurrence]
    let end =
      lines[(header + 1)...].firstIndex(where: isTableHeader)
      .map(leadingCommentStart(before:)) ?? lines.endIndex
    return (header, end)
  }

  private func ranges(of table: String) -> [Range<Int>] {
    let starts = lines.indices.filter { index in
      guard let header = tableHeader(in: lines[index]) else { return false }
      return header.name == canonicalName(table) && header.isArray
    }
    return starts.enumerated().map { offset, start in
      let nextHeader = lines[(start + 1)...].firstIndex(where: isTableHeader)
      let nextArray = starts.dropFirst(offset + 1).first(where: {
        $0 < (nextHeader ?? lines.endIndex)
      })
      let end = (nextArray ?? nextHeader).map(leadingCommentStart(before:)) ?? lines.endIndex
      return leadingCommentStart(before: start)..<end
    }
  }

  private func isTableHeader(_ line: String) -> Bool {
    tableHeader(in: line) != nil
  }

  private func tableHeader(in line: String) -> (name: String, isArray: Bool)? {
    let uncommented = commentStart(in: line).map { line[..<$0] } ?? line[...]
    let value = uncommented.trimmingCharacters(in: .whitespaces)
    guard value.hasPrefix("["), value.hasSuffix("]") else { return nil }
    let isArray = value.hasPrefix("[[") && value.hasSuffix("]]") && value.count > 4
    guard isArray || !value.hasPrefix("[[") else { return nil }
    let rawName = String(value.dropFirst(isArray ? 2 : 1).dropLast(isArray ? 2 : 1))
    return (canonicalName(rawName), isArray)
  }

  private func canonicalName(_ table: String) -> String {
    dottedKey(table).map(Self.quotedKey).joined(separator: ".")
  }

  /// Splits a TOML dotted key into its unquoted parts, so `a."b"` and `a . 'b'` both name `a.b`.
  private func dottedKey(_ raw: String) -> [String] {
    var parts: [String] = []
    var part = ""
    var quote: Character?
    var escaped = false
    for character in raw {
      if let open = quote {
        if escaped {
          part.append(character)
          escaped = false
        } else if open == "\"", character == "\\" {
          escaped = true
        } else if character == open {
          quote = nil
        } else {
          part.append(character)
        }
      } else if character == "\"" || character == "'" {
        quote = character
      } else if character == "." {
        parts.append(part)
        part = ""
      } else if !character.isWhitespace {
        part.append(character)
      }
    }
    return parts + [part]
  }

  private func assignmentKey(in line: String) -> String? {
    guard let equals = firstEquals(in: line) else { return nil }
    let key = line[..<equals].trimmingCharacters(in: .whitespaces)
    guard !key.isEmpty else { return nil }
    if key.first == "\"", key.last == "\"", key.count >= 2 {
      return String(key.dropFirst().dropLast())
        .replacingOccurrences(of: "\\\"", with: "\"")
        .replacingOccurrences(of: "\\\\", with: "\\")
    }
    if key.first == "'", key.last == "'", key.count >= 2 {
      return String(key.dropFirst().dropLast())
    }
    return key
  }

  private func assignmentIndex(for key: String, in range: Range<Int>) -> Int? {
    var index = range.lowerBound
    while index < range.upperBound {
      if assignmentKey(in: lines[index]) == key { return index }
      if let equals = firstEquals(in: lines[index]) {
        index = min(assignmentEnd(after: index, equals: equals).0, range.upperBound)
      } else {
        index += 1
      }
    }
    return nil
  }

  private func leadingCommentStart(before header: Int) -> Int {
    var commentEnd = header
    while commentEnd > 0,
      lines[commentEnd - 1].trimmingCharacters(in: .whitespaces).isEmpty
    {
      commentEnd -= 1
    }
    var start = commentEnd
    while start > 0,
      lines[start - 1].trimmingCharacters(in: .whitespaces).hasPrefix("#")
    {
      start -= 1
    }
    return start < commentEnd ? start : header
  }

  private func assignmentEnd(after startLine: Int, equals: String.Index) -> (
    Int, [(line: Int, text: String)]
  ) {
    var squareDepth = 0
    var curlyDepth = 0
    var quote: Character?
    var multilineQuote = false
    var escaped = false
    var comments: [(line: Int, text: String)] = []

    for lineIndex in startLine..<lines.endIndex {
      let line = lines[lineIndex]
      escaped = false
      var index = lineIndex == startLine ? line.index(after: equals) : line.startIndex
      while index < line.endIndex {
        let remainder = line[index...]
        let character = line[index]
        if let currentQuote = quote {
          let delimiter = String(repeating: currentQuote, count: 3)
          // Of a longer run of quotes, only the last three close the string.
          if multilineQuote, !escaped, remainder.hasPrefix(delimiter),
            !remainder.dropFirst().hasPrefix(delimiter)
          {
            index = line.index(index, offsetBy: 3)
            quote = nil
            multilineQuote = false
            escaped = false
            continue
          }
          if escaped {
            escaped = false
          } else if currentQuote == "\"", character == "\\" {
            escaped = true
          } else if !multilineQuote, character == currentQuote {
            quote = nil
            escaped = false
          }
          index = line.index(after: index)
          continue
        }

        if character == "#" {
          comments.append((line: lineIndex, text: trailingComment(in: line)))
          break
        }
        if character == "\"" || character == "'" {
          let delimiter = String(repeating: character, count: 3)
          multilineQuote = remainder.hasPrefix(delimiter)
          quote = character
          index = line.index(index, offsetBy: multilineQuote ? 3 : 1)
          continue
        }
        switch character {
        case "[": squareDepth += 1
        case "]": squareDepth = max(0, squareDepth - 1)
        case "{": curlyDepth += 1
        case "}": curlyDepth = max(0, curlyDepth - 1)
        default: break
        }
        index = line.index(after: index)
      }
      if squareDepth == 0, curlyDepth == 0, quote == nil { return (lineIndex + 1, comments) }
    }
    return (lines.endIndex, comments)
  }

  private func firstEquals(in line: String) -> String.Index? {
    var quote: Character?
    var escaped = false
    for index in line.indices {
      let character = line[index]
      if escaped {
        escaped = false
      } else if character == "\\", quote == "\"" {
        escaped = true
      } else if let currentQuote = quote, character == currentQuote {
        quote = nil
      } else if quote == nil, character == "\"" || character == "'" {
        quote = character
      } else if character == "=", quote == nil {
        return index
      } else if character == "#", quote == nil {
        return nil
      }
    }
    return nil
  }

  private func replacingValue(in line: String, with value: String) -> String {
    guard let equals = firstEquals(in: line) else { return line }
    let commentIndex = commentStart(in: line) ?? line.endIndex
    let beforeComment = line[..<commentIndex]
    let afterEquals = beforeComment[beforeComment.index(after: equals)...]
    let spaces = afterEquals.prefix(while: { $0 == " " || $0 == "\t" })
    let remainder = afterEquals.dropFirst(spaces.count)
    let comment = trailingComment(in: line)
    let remainderString = String(remainder)
    let trailing =
      comment.isEmpty
      ? String(remainderString.reversed().prefix(while: { $0 == " " || $0 == "\t" }).reversed())
      : ""
    return String(line[...equals]) + String(spaces) + value + trailing + comment
  }

  private func commentStart(in line: String) -> String.Index? {
    var quote: String?
    var index = line.startIndex
    while index < line.endIndex {
      let rest = line[index...]
      if let open = quote {
        if open.first == "\"", rest.first == "\\" {
          index = line.index(index, offsetBy: 2, limitedBy: line.endIndex) ?? line.endIndex
        } else if rest.hasPrefix(open), open.count == 1 || !rest.dropFirst().hasPrefix(open) {
          // A multiline string may end with quotes of its own: the last three close it.
          quote = nil
          index = line.index(index, offsetBy: open.count)
        } else {
          index = line.index(after: index)
        }
      } else if rest.first == "#" {
        return index
      } else if let open = ["\"\"\"", "'''", "\"", "'"].first(where: rest.hasPrefix) {
        quote = open
        index = line.index(index, offsetBy: open.count)
      } else {
        index = line.index(after: index)
      }
    }
    return nil
  }

  private func trailingComment(in line: String) -> String {
    guard let start = commentStart(in: line) else { return "" }
    let prefix = String(line[..<start])
    let spacing = String(prefix.reversed().prefix(while: { $0 == " " || $0 == "\t" }).reversed())
    return spacing + line[start...]
  }

  package static func quotedKey(_ key: String) -> String {
    // TOML bare keys are ASCII only.
    guard key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else {
      return
        "\"\(key.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
    }
    return key
  }
}
