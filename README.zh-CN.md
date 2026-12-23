<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/defi-icon-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/defi-icon-light.png">
    <img src="docs/assets/defi-icon-light.png" width="112" alt="Defi App 图标">
  </picture>
</p>

<h1 align="center">Defi</h1>

<p align="center">macOS 滚动窗口管理器。</p>

<p align="center"><a href="README.md">English</a> · 简体中文</p>
<p align="center"><sub>社区翻译，内容以 <a href="README.md">英文版 README</a> 为准。</sub></p>

<p align="center">
  <a href="https://github.com/qeude/Defi/releases/latest"><img alt="下载最新发行版" src="docs/assets/badges/download.svg"></a>
  <img alt="macOS 15.4+ Apple 芯片" src="docs/assets/badges/macos.svg">
  <img alt="状态：beta" src="docs/assets/badges/status.svg">
  <a href="LICENSE"><img alt="MIT 许可证" src="docs/assets/badges/license.svg"></a>
</p>

<p align="center">
  <a href="https://getdefi.app/">网站</a> ·
  <a href="#开始使用">开始使用</a> ·
  <a href="CONFIGURATION.md">配置参考</a> ·
  <a href="CONTRIBUTING.md">参与贡献</a>
</p>

https://github.com/user-attachments/assets/ce335897-177a-43e8-939f-a1378979e509

Defi 将窗口排列成可以横向滚动的列。每打开一个窗口，就会新增一列，切换到屏幕外的窗口时，窗口带会自动滚动到它。点击窗口、使用程序坞或 Command-Tab 都与 macOS 原本的操作一致。

Defi 的设计受到 [Niri](https://github.com/YaLTeR/niri) 启发，专为原生 macOS 窗口打造，无需关闭系统完整性保护（SIP）。Defi 目前处于 beta 阶段，1.0 之前行为和配置可能继续调整，发行说明会列出每次配置变化。

## 功能

- **滚动列**：自动平铺、垂直堆叠、标签页列和可调宽度。
- **工作区**：每台显示器都有独立工作区，并始终保留一个空工作区；概览会显示所有工作区。断开显示器时，其工作区会移到另一台显示器，重新连接后再移回。
- **固定列和暂存区**：将一列固定在屏幕边缘，其他列照常滚动；也可以在任意工作区调出浮动窗口。
- **流畅动画**：窗口先在叠加层中平滑移动，然后在底层一次完成实际移动。
- **App 规则**：将 App 发送到指定工作区、设置为浮动窗口或指定宽度。
- **键盘、鼠标和触控板**：自定义快捷键、快捷键速查表、为额外的鼠标按键指定命令，以及可选的轻扫手势。按住快捷键修饰键，即可在窗口内任意位置拖移窗口。
- **可脚本控制**：实时 TOML 配置、CLI、[Raycast 扩展](https://www.raycast.com/qeude/defi) 和 [SketchyBar 集成](contrib/sketchybar/README.md)。

窗口边框、间距和其他选项请参阅[配置参考](CONFIGURATION.md)。

## 开始使用

```sh
brew install --cask qeude/tap/defi
open /Applications/Defi.app
```

> [!NOTE]
> Defi 使用自签名证书，未经过公证。只有在信任此来源时才应安装。Homebrew 和安装脚本会跳过隔离检查，但安装脚本会验证发行版签名。

<details>
<summary>其他安装方式</summary>

**安装脚本**

```sh
curl -fsSL https://raw.githubusercontent.com/qeude/Defi/main/script/install.sh | sh
```

**DMG**：从[最新发行版](https://github.com/qeude/Defi/releases/latest)下载，将 Defi 拖入“应用程序”文件夹。首次启动时关闭警告，在系统设置 › 隐私与安全中点击“仍要打开”并确认，后续更新不再需要这一步。

**从源代码构建**：参阅[构建和运行](CONTRIBUTING.md#build-and-run)。

</details>

### 权限

Defi 首次启动时会请求“无障碍”权限，授权后无需重启即可生效，然后请求“录屏”（系统设置中显示为“录屏与系统录音”，Defi 不会录制音频）。

<details>
<summary>在 macOS 27.3 及更高版本中授权</summary>

macOS 将“无障碍”改名为 **系统与 App 保护覆盖**，并且不再显示授权提示：

1. 打开系统设置 › 隐私与安全 › 系统与 App 保护覆盖。
2. 点击“+”，点按 **选取 App…**，选择 Defi。
3. 点击 **覆盖系统保护**。Defi 需要控制所有 App，仅选择部分 App 不够。
4. 确认每条警告并输入 Mac 密码。

</details>

| 权限 | 用途 | 缺少权限时 |
| --- | --- | --- |
| **无障碍**（macOS 27.3+ 为 **系统与 App 保护覆盖**，必需） | 切换焦点并排列窗口 | Defi 无法管理窗口 |
| **录屏**（系统设置中显示为**录屏与系统录音**） | 为窗口动画、概览和最近窗口预览提供画面 | 窗口会直接移动，概览和最近窗口卡片不显示画面 |

窗口画面只保存在 Mac 内存中，不会离开设备。若要随 macOS 启动，请在 Defi“设置” › “通用”中打开“登录时启动 Defi”。

### 更新

Defi 每天会在 GitHub 上检查一次新版本，经你同意后安装，且只接受使用同一发行证书签名的版本，并保留工作区。Defi 只会连接 GitHub，仅用于获取更新和发行说明。GitHub 会收到普通网络请求所含的信息，例如 IP 地址、语言以及 Defi 和 macOS 的版本；Defi 不会附加任何标识符或使用数据。

可以在“设置” › “通用”中关闭检查。Homebrew 用户可以继续使用 `brew upgrade --cask defi`。功能版本更新后（例如从 0.16 到 0.17），面板会显示新功能并邀请你支持 Defi，也可以在“通用”中关闭。

## 键盘快捷键

快捷键使用 <kbd>⌃</kbd><kbd>⌥</kbd>（Control + Option），保留 Option 供输入使用。按住这些键可以显示快捷键速查表。

| 操作 | 快捷键 |
| --- | --- |
| 切换列焦点 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>←</kbd> <kbd>→</kbd> 或 <kbd>H</kbd> <kbd>L</kbd> |
| 切换堆叠中的窗口 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>↑</kbd> <kbd>↓</kbd> 或 <kbd>K</kbd> <kbd>J</kbd> |
| 切换工作区 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>I</kbd> <kbd>U</kbd> 或 <kbd>1</kbd>…<kbd>9</kbd> |
| 移动列或窗口 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd> + 方向键 |
| 将列移到其他工作区 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⌘</kbd><kbd>I</kbd> <kbd>U</kbd> |
| 向左或向右并入、移出堆叠 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>[</kbd> <kbd>]</kbd> |
| 循环切换列宽 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>R</kbd>，或 <kbd>−</kbd> <kbd>=</kbd> |
| 切换全宽 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>F</kbd> |
| 打开概览 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>O</kbd> |
| 切换到其他显示器 | <kbd>⌃</kbd><kbd>⌥</kbd><kbd>⇧</kbd> + 方向键 |

Control + Option 用于切换焦点，加上 Command 会移动当前聚焦的列或窗口，加上 Shift 会切换显示器或重新排序工作区。

请参阅[全部内置快捷键](CONFIGURATION.md#built-in-defaults)。

> [!TIP]
> 如果更喜欢单键操作，可以将 Caps Lock 映射为 Hyper 键（⌃⌥⌘），再在配置文件或“设置” › “键盘” › “Mod 键”中将 [`mod`](CONFIGURATION.md#mod) 设为 `"ctrl+alt+cmd"`。Hyper 已经包含 Command，因此移动操作使用 `mod-shift`，显示器快捷键需要在 `[keys]` 中自行配置。

## 配置

Defi 无需配置文件即可运行。将覆盖项写入 `~/.config/defi/config.toml`，保存后会自动重新加载，更新不会修改此文件。请从[配置参考](CONFIGURATION.md)开始，或参考[维护者的配置](config.example.toml)。

<details>
<summary>命令行</summary>

使用 Homebrew 安装时，`defi` CLI 会加入 `PATH`：

```sh
defi status
defi focus-column right
defi workspace dev  # 需要名为 dev 的工作区
defi doctor
```

`defi help` 会列出命令和选项，`defi doctor` 会检查权限、版本和配置。

使用其他安装方式时，请运行 `/Applications/Defi.app/Contents/MacOS/defi`；源代码构建或无法写入 `/Applications` 时，请使用 `~/Applications` 下的相同路径。请参阅 [CLI 参考](CONFIGURATION.md#cli-commands)。

</details>

<details>
<summary>卸载</summary>

使用 Homebrew 时，`brew uninstall --cask --zap defi` 也会移除配置和保存的状态。其他情况可运行 App 中的 CLI：

```sh
/Applications/Defi.app/Contents/MacOS/defi uninstall --purge
```

这会移除该 App 以及 Defi 的配置、保存状态、日志、登录项和隐私权限，其他 Defi App 包会保留但不再共享这些数据。

</details>

## 故障排查

<details>
<summary>快捷键没有反应</summary>

1. 检查已安装的 Defi 是否拥有“无障碍”权限，或在 macOS 27.3+ 的 **系统与 App 保护覆盖** 中拥有完整控制权限。
2. 使用 Hyper `mod` 时，确认键盘映射发送的是相同按键。
3. 退出其他窗口管理器，排除快捷键冲突。

</details>

<details>
<summary>某个 App 无法正常平铺</summary>

某些 App 会限制窗口大小，或对无障碍支持不完整。Defi 使用自己的虚拟工作区，而不是 macOS Spaces。请[提交 issue](https://github.com/qeude/Defi/issues/new/choose)，说明 App 名称和预期行为。

</details>

<details>
<summary>拖动窗口填满屏幕后又跳回去</summary>

从 macOS 15 开始，将窗口拖到屏幕边缘或菜单栏时，macOS 会自动平铺窗口。Defi 使用相同区域：将窗口拖到侧边会滚动窗口带，拖到菜单栏会定位到列顶。松开后，macOS 先调整窗口大小，Defi 再将它移动到释放位置。请在系统设置 › 桌面与程序坞 › 窗口中关闭“拖移窗口至屏幕左或右边缘实现平铺”和“拖移窗口至菜单栏以充满屏幕”。任一选项开启时，Defi“设置” › “鼠标与触控板”会显示提醒。

</details>

<details>
<summary>没有菜单栏时如何退出 Defi</summary>

运行 `defi quit`，或在“活动监视器”中退出 `defi-daemon`。

</details>

<details>
<summary>如何报告 bug</summary>

运行 `defi triage`，或在“设置” › “通用” › “诊断”中选择“开始诊断”。它会收集机器信息，然后启动你自己的 `claude` 或 `codex`，协助调查并起草 issue，任何修复或发布操作前都会询问。也可以在菜单中选择其他 agent，或运行 `defi triage --agent <command>`。没有可用 agent 时，它会输出可粘贴到任意编码 agent 的提示。

手动报告时请附上 Defi 和 macOS 版本、受影响的 App、显示器配置以及复现步骤。`defi status` 和 `defi trace` 也有帮助，其中可能包含窗口标题、路径和工作区名称，请只分享必要且已脱敏的部分。

</details>

## 参与贡献

欢迎提交 bug 报告和范围明确的 pull request。请参阅[贡献指南](CONTRIBUTING.md)或[提交 issue](https://github.com/qeude/Defi/issues/new/choose)。

[MIT License](LICENSE)
