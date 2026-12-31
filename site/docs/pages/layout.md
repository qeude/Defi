---
title: Layout
description: Column widths, gaps, centering, and different values for each display.
---
<!-- search: half screen, all windows half, open at half, default width, windows too wide -->

Two settings cover most needs: **Column width** in Settings › Columns, where 50% is half the screen, and the gaps in Settings › Spacing & Displays. In the [config file](/docs/config-file/#write-your-own-config):

```toml
[layout]
default_column_width = 0.5
gaps = 12
```

## Column widths and gaps

<!-- search: space between windows, spacing, margin -->

<!-- CONFIGURATION.md#layout -->

## Per-display layout

<!-- CONFIGURATION.md#per-display-layout -->

## Focused column centering

<!-- search: center window, center a window, center column -->

By default, the strip scrolls just enough to show the column you go to. Set `center_focused_column` to center it instead.

<!-- CONFIGURATION.md#focused-column-centering -->
