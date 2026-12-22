# SketchyBar integration

[SketchyBar](https://github.com/FelixKratz/SketchyBar) shows one item per workspace
and display. Click an item to go to its workspace.

## Install

You need `jq` (`brew install jq`). Download the scripts into SketchyBar's folder:

```sh
mkdir -p ~/.config/sketchybar/plugins && cd ~/.config/sketchybar
from=https://raw.githubusercontent.com/qeude/Defi/main/contrib/sketchybar
curl -fsSL $from/defi.sh -o defi.sh
for name in common workspace workspace_click workspace_reconcile; do
  curl -fsSL $from/plugins/defi_$name.sh -o plugins/defi_$name.sh
done
chmod +x defi.sh plugins/defi_workspace*.sh
```

Then add this line near the end of `~/.config/sketchybar/sketchybarrc`:

```sh sketchybarrc
source "$CONFIG_DIR/defi.sh"
```

Reload SketchyBar, and your workspaces appear in the bar:

```sh
sketchybar --reload
```

If Defi is not in an Applications folder or on your `PATH`, set `DEFI_BIN` in
SketchyBar's service environment.

To hide Defi's own menu bar item, add this to your Defi config:

```toml
[menu_bar]
enabled = false
```

## Keep windows clear of the bar

Defi already avoids the macOS menu bar and the Dock. If your bar reaches below
the menu bar, reserve only the part that sticks out:

```toml
[layout]
reserved_top = 8
reserved_bottom = 0
```

To find the right value, try it live. These commands accept 0 to 512 points and
apply to every display unless you pass `--monitor`:

```sh
defi set-reserved-area top 8
defi --monitor 2 set-reserved-area top 12
defi clear-reserved-area          # back to the configured values
```

A bar that fits inside the menu bar needs no room of its own.

## Read the state from your own scripts

Read the current state at any time. Every field is listed under
[Workspace fields](../../CONFIGURATION.md#cli-commands).

```sh
defi list-workspaces --json
```

On every change, SketchyBar receives a `defi_workspace_change` event with the same
JSON in `$INFO`. It comes from the distributed notification
`com.qeude.defi.workspaceChanged`.

Tools that keep a connection open can use `defi subscribe --json` instead. See
[Event stream](../../CONFIGURATION.md#event-stream).
