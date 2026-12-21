---
title: Columns
description: Windows live in columns on a strip that scrolls. Resize them, stack them, turn them into tabs, or pin one to the edge.
---
A new window opens in its own column, beside the one you are on, at 80% of the screen. The other windows keep their size.

<!-- live -->

The demos on this page start with narrower columns.

<!-- desk: ArrowRight ArrowRight Cmd+ArrowLeft Cmd+ArrowRight ArrowLeft ArrowLeft -->

## Widths

<!-- search: width, resize, half screen, column width, make window bigger, make window wider, make window smaller, two windows side by side, side by side, split screen -->

{mod-r} goes to the next width, and {mod-minus} to the previous one: a third, half, two thirds, or 80% of the screen. {mod-f} makes the column full width, and back. You can also drag a window's edge.

To change these widths, or the width of new columns, see [Layout](/docs/layout/).

For an exact width, make your own shortcut. In Settings › Keyboard, click **Add Custom Shortcut** and choose `set-column-width`. Or add it to the [config file](/docs/config-file/#write-your-own-config), where `mod` means {ctrl-alt}:

```toml
[keys]
"mod-shift-f" = "set-column-width 60%"
```

## Stacks

<!-- search: unstack, split vertically, two windows in one column -->

{mod-leftbracket} stacks the window with the column on its left, and {mod-rightbracket} with the one on its right. In a stack, the same keys take the window out on that side.

<!-- desk: ArrowRight | BracketLeft ArrowUp ArrowDown Cmd+ArrowUp Cmd+ArrowDown BracketRight Minus Minus Minus -->

{mod-up} and {mod-down} go from one window to the next. Add {cmd} to reorder them.

## Tabbed columns

<!-- desk: ArrowRight Semicolon | KeyW ArrowUp ArrowDown KeyW -->

<!-- CONFIGURATION.md#tabbed-columns -->

## Pinned columns

<!-- search: pin window, pin a window, always visible, always on top, keep on screen -->

<!-- desk: KeyP KeyU KeyI KeyP -->

<!-- CONFIGURATION.md#pinned-columns -->
