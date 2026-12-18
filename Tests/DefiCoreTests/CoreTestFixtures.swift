import DefiCore
import DefiModel

func wid(_ raw: UInt64) -> WindowID { WindowID(rawValue: raw) }

let zeroGaps = LayoutSettings(
  innerHorizontalGap: 0, innerVerticalGap: 0,
  outerTopGap: 0, outerRightGap: 0, outerBottomGap: 0, outerLeftGap: 0)

func coreWindow(
  _ raw: UInt64,
  appID: String = "app",
  title: String = "",
  frame: Rect = Rect(x: 0, y: 0, width: 500, height: 500),
  intrinsicSize: Bool = false,
  minWidth: Double? = nil,
  maxWidth: Double? = nil,
  minHeight: Double? = nil,
  maxHeight: Double? = nil,
  accepted: TiledSizeAcceptance? = nil
) -> Window {
  var w = Window(
    id: wid(raw), appID: appID, title: title, frame: frame,
    intrinsicSize: intrinsicSize, minimumTiledWidth: minWidth, maximumTiledWidth: maxWidth,
    maximumTiledHeight: maxHeight, minimumTiledHeight: minHeight)
  w.tiledSizeAcceptance = accepted
  return w
}

func makeWorkspace(_ columns: [Column] = [], focused: Int = 0, scroll: Double = 0, id: String = "1") -> Workspace {
  Workspace(
    id: WorkspaceID(rawValue: id), columns: columns, focusedColumn: focused,
    scrollOffset: scroll, targetScrollOffset: scroll)
}

func fracCols(_ widths: [Double], start: UInt64 = 1) -> [Column] {
  widths.enumerated().map { Column(window: wid(start + UInt64($0.offset)), width: .fraction($0.element)) }
}

func fracCols(_ width: Double, count: Int) -> [Column] {
  (1...count).map { Column(window: wid(UInt64($0)), width: .fraction(width)) }
}
