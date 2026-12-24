---
title: App rules
description: Choose where an app's windows open, how wide they are, and whether they stay out of the columns.
---
<!-- search: exclude app, ignore app, slack, assign app -->

A rule says which app, and what to do with its windows. To open Slack on a workspace of its own:

1. Right-click Defi in the menu bar and choose **Settings…**, then **App Rules**.
2. Click **Add App Rule** and choose Slack.
3. Next to **Open in**, choose **New Workspace…**, name it `chat`, and save.
4. Close Slack's window and open it again. These settings only apply to new windows.

To treat Slack differently on one display, click **Add settings for a display…**. Those settings also apply to its open windows when you connect the display.

The Slack rule in the config file:

```toml
[workspaces]
names = ["chat"]

[[rules]]
app_id = "com.tinyspeck.slackmacgap"
workspace = "chat"
```

`app_id` is the app's bundle ID, the name macOS knows it by. Settings fills it in for you. To see those of your open windows, run `defi list-windows --json`.

Settings lists your rules. Here it is with seven of them:

<img class="d-shot" src="/media/app-rules.jpg" width="1264" height="972" alt="The App Rules list in Defi's Settings" loading="lazy">

## Everything a rule can do

<!-- CONFIGURATION.md#rules -->
