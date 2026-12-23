---
title: Floating windows
description: Some windows are better off the strip. Float them, or keep a few in a scratchpad you can call from anywhere.
---
{mod-v} lifts the window off the strip, above the columns. Move and resize it as you like. Press it again to put it back in a column.

<!-- desk: ArrowRight | KeyV KeyV Minus Minus Minus -->

Dialogs, sheets and fixed-size windows float on their own.

{mod-shift-v} goes to the floating windows, and {mod-shift-comma} and {mod-shift-period} from one to the next. {mod-left}, {mod-right}, {mod-up} or {mod-down} goes to the nearest one on that side.

Hold {cmd} as well to move the window a little, and press {mod-c} to center it. Press {mod-shift-v} again to go back to the column you left.

<!-- search: always float, float a window by default, float calculator -->

To make an app always float, add a [rule](/docs/app-rules/) in Settings › App Rules, or in the config file:

```toml
[[rules]]
app_id = "com.apple.calculator"
window = "force-floating"
```

## Scratchpad

<!-- desk: ArrowRight Shift+KeyS | KeyS KeyS -->

<!-- CONFIGURATION.md#scratchpad -->
