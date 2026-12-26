import AppKit
import DefiMacOS

/// The type-to-filter query, or a hint that typing filters while it is empty. Implements
/// `NSTextInputClient` so macOS input methods can compose, convert, and commit text directly.
@MainActor
final class OverviewFilterField: NSView {
  static let height: CGFloat = 36
  private static let textFont = NSFont.systemFont(ofSize: 15, weight: .medium)
  private let icon = NSImageView()
  private let label = NSTextField(labelWithString: String(localized: "Type to filter"))
  private let count = NSTextField(labelWithString: "")
  private let content = NSView()
  private var glass: NSView?
  private var shown = true
  private var committedQuery = ""
  private var matchCount = 0
  private var markedText = NSAttributedString()
  private var markedSelectedRange = NSRange(location: 0, length: 0)
  private var suppressCommandForCurrentKeyEvent = false
  private var currentKeyEventHasDisallowedModifiers = false
  /// Sized to the query rather than the band.
  var compact = false
  var onAction: ((OverviewKeyAction) -> Void)?
  var onMarkedTextChanged: ((Bool) -> Void)?
  var isComposing: Bool { markedText.length > 0 }
  var displayedText: String { committedQuery + markedText.string }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    // Above the Overview's canvas and band, which the view adds as sibling sublayers.
    layer?.zPosition = 1_000
    if #available(macOS 26, *) {
      let glass = NSGlassEffectView()
      glass.cornerRadius = Self.height / 2
      glass.contentView = content
      addSubview(glass)
      self.glass = glass
    } else {
      layer?.borderColor = NSColor(white: 1, alpha: 0.14).cgColor
      layer?.borderWidth = 0.5
      layer?.cornerRadius = Self.height / 2
      layer?.cornerCurve = .continuous
      addSubview(content)
    }
    appearance = NSAppearance(named: .darkAqua)
    icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
    label.font = Self.textFont
    label.lineBreakMode = .byTruncatingHead
    count.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    count.textColor = .tertiaryLabelColor
    for view in [icon, label, count] { content.addSubview(view) }
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(String(localized: "Filter"))
    setAccessibilityHelp(String(localized: "Type to filter windows"))
    update(query: "", matchCount: 0)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  // A click on the field must not reach the card or desktop beneath it.
  override func mouseDown(with event: NSEvent) {
    if let window, window.canBecomeKey {
      window.makeKey()
      window.makeFirstResponder(self)
    }
  }
  override func mouseUp(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}

  override func keyDown(with event: NSEvent) {
    suppressCommandForCurrentKeyEvent = hasMarkedText()
    currentKeyEventHasDisallowedModifiers = !event.modifierFlags.intersection([.command, .control]).isEmpty
    defer {
      suppressCommandForCurrentKeyEvent = false
      currentKeyEventHasDisallowedModifiers = false
    }
    interpretKeyEvents([event])
  }

  override func doCommand(by selector: Selector) {
    if suppressCommandForCurrentKeyEvent || hasMarkedText() {
      // Dead keys (e.g. `^` + Escape) may dispatch cancelOperation: without unmarking first.
      if selector == #selector(NSResponder.cancelOperation(_:)), hasMarkedText() {
        discardMarkedText()
      }
      return
    }
    if currentKeyEventHasDisallowedModifiers { return }
    let action: OverviewKeyAction? = switch selector {
    case #selector(NSResponder.deleteBackward(_:)): .filter(.deleteBackward)
    case #selector(NSResponder.deleteWordBackward(_:)): .filter(.deleteWord)
    case #selector(NSResponder.insertTab(_:)): .filter(.next)
    case #selector(NSResponder.insertBacktab(_:)): .filter(.previous)
    case #selector(NSResponder.insertNewline(_:)),
      #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
      .select
    case #selector(NSResponder.cancelOperation(_:)): .escape
    case #selector(NSResponder.moveLeft(_:)): .left
    case #selector(NSResponder.moveRight(_:)): .right
    case #selector(NSResponder.moveUp(_:)): .up
    case #selector(NSResponder.moveDown(_:)): .down
    default: nil
    }
    if let action { onAction?(action) }
  }

  func discardMarkedText() {
    inputContext?.discardMarkedText()
    clearMarkedText()
  }

  private func clearMarkedText() {
    guard markedText.length > 0 else { return }
    markedText = NSAttributedString()
    markedSelectedRange = NSRange(location: 0, length: 0)
    refreshDisplay()
    onMarkedTextChanged?(false)
  }

  override var fittingSize: NSSize {
    let text = min(ceil(label.cell?.cellSize.width ?? 0), 280)
    return NSSize(width: max(34 + text + countWidth + 12, compact ? 120 : 360), height: Self.height)
  }

  private var countWidth: CGFloat {
    count.stringValue.isEmpty ? 0 : 10 + countSize.width
  }

  // The cell's size, not the intrinsic one, which is a point short and truncates the text.
  private var countSize: NSSize {
    let size = count.cell?.cellSize ?? .zero
    return NSSize(width: ceil(size.width), height: ceil(size.height))
  }

  override func layout() {
    super.layout()
    glass?.frame = bounds
    if glass == nil {
      let alpha = AccessibilityDisplayOptions.shared.reduceTransparency ? 1 : 0.6
      layer?.backgroundColor = NSColor(white: 0.08, alpha: alpha).cgColor
    }
    content.frame = bounds
    icon.frame = NSRect(x: 12, y: (bounds.height - 16) / 2, width: 16, height: 16)
    count.frame = NSRect(x: bounds.width - 12 - countSize.width, y: (bounds.height - countSize.height) / 2,
      width: countSize.width, height: countSize.height)
    let labelHeight = label.intrinsicContentSize.height
    label.frame = NSRect(x: 34, y: (bounds.height - labelHeight) / 2,
      width: max(bounds.width - 12 - countWidth - 34, 0), height: labelHeight)
  }

  func update(query: String, matchCount: Int) {
    committedQuery = query
    self.matchCount = matchCount
    refreshDisplay()
  }

  private func refreshDisplay() {
    if committedQuery.isEmpty && markedText.length == 0 {
      label.stringValue = String(localized: "Type to filter")
      label.textColor = .secondaryLabelColor
      icon.contentTintColor = .tertiaryLabelColor
      count.stringValue = ""
      setAccessibilityValue("")
    } else {
      let base: [NSAttributedString.Key: Any] = [
        .font: Self.textFont,
        .foregroundColor: NSColor.labelColor,
      ]
      let rendered = NSMutableAttributedString(string: committedQuery, attributes: base)
      if markedText.length > 0 {
        let marked = NSMutableAttributedString(attributedString: markedText)
        let full = NSRange(location: 0, length: marked.length)
        marked.addAttributes(base, range: full)
        marked.enumerateAttribute(.underlineStyle, in: full) { value, range, _ in
          if value == nil {
            marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
          }
        }
        rendered.append(marked)
      }
      label.attributedStringValue = rendered
      icon.contentTintColor = .secondaryLabelColor
      count.stringValue = committedQuery.isEmpty ? "" : matchCount == 0 ? String(localized: "No matches") : "\(matchCount)"
      setAccessibilityValue(displayedText)
    }
    needsLayout = true
  }

  // MARK: NSTextInputClient

  func setShown(_ show: Bool, animated: Bool) {
    guard show != shown else { return }
    shown = show
    guard animated else {
      alphaValue = show ? 1 : 0
      setHidden(!show)
      return
    }
    isHidden = false
    guard let layer else { alphaValue = show ? 1 : 0; setHidden(!show); return }
    // A Core Animation fade, so it runs at the Overview's rate rather than AppKit's default.
    let duration = show ? overviewTransitionDuration : overviewSelectionFadeDuration
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = (layer.presentation() ?? layer).opacity
    fade.duration = duration
    fade.timingFunction = overviewEaseOut
    fade.preferredFrameRateRange = overviewAnimationFrameRate
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    CATransaction.setCompletionBlock { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.shown else { return }
        self.setHidden(true)
      }
    }
    alphaValue = show ? 1 : 0
    layer.add(fade, forKey: "shown")
    CATransaction.commit()
    MotionSignpost.span("overview-filter", duration)
  }

  // AppKit resigns a first responder it hides; the hidden field still takes the keys.
  private func setHidden(_ hidden: Bool) {
    let wasFirstResponder = window?.firstResponder === self
    isHidden = hidden
    if wasFirstResponder, window?.firstResponder !== self { window?.makeFirstResponder(self) }
  }
}

extension OverviewFilterField: @MainActor NSTextInputClient {
  private var committedUTF16Length: Int { (committedQuery as NSString).length }

  func insertText(_ string: Any, replacementRange: NSRange) {
    let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    clearMarkedText()
    let printable = text.unicodeScalars.allSatisfy {
      $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value)
    }
    guard printable else { return }
    if replacementRange.location != NSNotFound {
      let current = committedQuery as NSString
      // NSIntersectionRange turns an empty range at the end into one at the start.
      let location = min(replacementRange.location, current.length)
      let clamped = NSRange(location: location, length: min(replacementRange.length, current.length - location))
      let updated = current.replacingCharacters(in: clamped, with: text)
      onAction?(.filter(.set(updated)))
    } else if !text.isEmpty {
      onAction?(.filter(.text(text)))
    }
  }

  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    if let attributed = string as? NSAttributedString {
      markedText = attributed
    } else if let plain = string as? String {
      markedText = NSAttributedString(string: plain)
    } else {
      markedText = NSAttributedString()
    }
    markedSelectedRange = selectedRange
    refreshDisplay()
    onMarkedTextChanged?(hasMarkedText())
  }

  func unmarkText() {
    guard markedText.length > 0 else { return }
    let text = markedText.string
    clearMarkedText()
    let printable = text.unicodeScalars.allSatisfy {
      $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value)
    }
    if !text.isEmpty && printable {
      onAction?(.filter(.text(text)))
    }
  }

  func selectedRange() -> NSRange {
    let base = committedUTF16Length
    guard markedText.length > 0 else { return NSRange(location: base, length: 0) }
    let location = min(max(markedSelectedRange.location, 0), markedText.length)
    let length = min(max(markedSelectedRange.length, 0), markedText.length - location)
    return NSRange(location: base + location, length: length)
  }

  func markedRange() -> NSRange {
    guard markedText.length > 0 else { return NSRange(location: NSNotFound, length: 0) }
    return NSRange(location: committedUTF16Length, length: markedText.length)
  }

  func hasMarkedText() -> Bool { markedText.length > 0 }

  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
    guard range.location != NSNotFound else { return nil }
    let full = displayedText as NSString
    let intersection = NSIntersectionRange(range, NSRange(location: 0, length: full.length))
    guard intersection.length > 0 else { return nil }
    actualRange?.pointee = intersection
    return NSAttributedString(string: full.substring(with: intersection))
  }

  func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    [.underlineStyle, .underlineColor, .backgroundColor, .markedClauseSegment]
  }

  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let window else { return .zero }
    let full = displayedText as NSString
    let clampedLocation = range.location == NSNotFound ? full.length : min(max(range.location, 0), full.length)
    let clampedLength = min(max(range.length, 0), full.length - clampedLocation)
    actualRange?.pointee = NSRange(location: clampedLocation, length: clampedLength)
    let prefix = full.substring(to: clampedLocation)
    let prefixWidth = (prefix as NSString).size(withAttributes: [.font: Self.textFont]).width
    let x = min(prefixWidth, max(label.bounds.width - 1, 0))
    let localRect = NSRect(x: x, y: 0, width: 1, height: label.bounds.height)
    let windowRect = label.convert(localRect, to: nil)
    return window.convertToScreen(windowRect)
  }

  func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}
