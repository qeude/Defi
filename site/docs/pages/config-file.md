---
title: Config file and Settings
description: Defi works without a config file. Change what you want in the Settings window or in a small text file; both apply at once.
---
## The Settings window

Right-click Defi in the menu bar and choose **Settings…**, or run `defi open-settings`. It covers every option, so you may never need the file. It writes your changes to that same file.

## Write your own config

The file is `~/.config/defi/config.toml`. The Finder hides that folder, so let Terminal create the file and open it in your text editor:

```sh
mkdir -p ~/.config/defi && touch ~/.config/defi/config.toml
open -t ~/.config/defi/config.toml
```

Put in it only what you want to change:

```toml
[layout]
gaps = 12                          # space between windows

[decorations.borders]
width = 3
color = "#FFFFFFFF"                # white; the first FF means solid

[keys]
"mod-t" = "spawn-sh open -a Notes" # ⌃⌥T opens Notes
```

Save, and Defi applies it. The [settings Defi's developer uses](https://github.com/qeude/Defi/blob/main/config.example.toml) are a good place to borrow from.

You can also set a value from the terminal, which refuses one that is not valid:

```sh
/Applications/Defi.app/Contents/MacOS/defi config set layout.gaps 12
```

## Where Defi reads it

<!-- search: config location, config file location, config path, where is the config, reset, reset config, reload, reload config, default settings -->

<!-- CONFIGURATION.md#config-file -->

## Not supported yet

<!-- CONFIGURATION.md#unsupported-configuration -->
