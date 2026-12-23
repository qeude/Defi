// A small Defi on a Mac 900 points tall and at least 1440 wide, drawn in HTML at real size and scaled to fit.
// Geometry, widths, border and motion follow Defi's built-in defaults (CONFIGURATION.md).

const MIN_W = 1440;
let W = MIN_W; // Widens with the frame, so a short window still gets the desk edge to edge, like a wider display.
const H = 900;
const MENU = 24;
const DOCK = 76;
const GAP = 8; // [layout] gaps
const BORDER = 4; // [decorations.borders] width, placement = "outside"
const PRESETS = [0.33, 0.5, 0.66, 0.8]; // [layout] preset_column_widths
const OVERVIEW_ZOOM = 0.5; // [overview] zoom
// Overview rows as DefiCore lays them out: 28 pt apart, each the screen scaled to (H − 2 × 28) × zoom.
const OVERVIEW_GAP = 28;
const OVERVIEW_SCALE = ((H - 2 * OVERVIEW_GAP) * OVERVIEW_ZOOM) / H;
const OVERVIEW_ROW = H + OVERVIEW_GAP / OVERVIEW_SCALE;
// The panel's left edge in track points, where the "← N" pill sits 12 pt in.
const overviewEdge = () => (W * (1 - OVERVIEW_SCALE)) / 2 / OVERVIEW_SCALE;

// Defi animates with a critically damped spring (mass 1, stiffness 800); sample it for CSS.
const OMEGA = Math.sqrt(800);
const SPRING_S = 9.9 / OMEGA;
const SPRING = `linear(${Array.from({ length: 31 }, (_, i) => {
  const t = (i / 30) * SPRING_S;
  return (1 - (1 + OMEGA * t) * Math.exp(-OMEGA * t)).toFixed(4);
}).join(',')})`;

const APPS = {
  finder: { name: 'Finder', menus: ['File', 'Edit', 'View', 'Go', 'Window', 'Help'] },
  safari: { name: 'Safari', menus: ['File', 'Edit', 'View', 'History', 'Bookmarks', 'Window', 'Help'] },
  ghostty: { name: 'Ghostty', menus: ['File', 'Edit', 'View', 'Window', 'Help'] },
  xcode: { name: 'Xcode', menus: ['File', 'Edit', 'View', 'Find', 'Navigate', 'Editor', 'Product', 'Debug', 'Window', 'Help'] },
  messages: { name: 'Messages', menus: ['File', 'Edit', 'View', 'Conversation', 'Window', 'Help'] },
  notes: { name: 'Notes', menus: ['File', 'Edit', 'Format', 'View', 'Window', 'Help'] },
  music: { name: 'Music', menus: ['File', 'Edit', 'Song', 'View', 'Controls', 'Account', 'Window', 'Help'] },
  mail: { name: 'Mail', menus: ['File', 'Edit', 'View', 'Mailbox', 'Message', 'Format', 'Window', 'Help'] },
};
const DOCK_APPS = ['finder', 'safari', 'ghostty', 'xcode', 'messages', 'notes', 'mail', 'music'];

const GLYPHS = {
  finder: '<svg viewBox="0 0 48 48"><path d="M24 0v48" stroke="#0b3b8c" stroke-width="2"/><circle cx="15" cy="19" r="2.4" fill="#0b2a5c"/><circle cx="33" cy="19" r="2.4" fill="#0b2a5c"/><path d="M14 31q10 7 20 0" fill="none" stroke="#0b2a5c" stroke-width="2.4" stroke-linecap="round"/></svg>',
  safari: '<svg viewBox="0 0 48 48"><circle cx="24" cy="24" r="17" fill="#fff"/><path d="M24 24l9-9-5 13z" fill="#ff3b30"/><path d="M24 24l-9 9 5-13z" fill="#8e8e93"/></svg>',
  ghostty: '<svg viewBox="0 0 48 48"><path d="M14 38V20a10 10 0 0 1 20 0v18l-4-3-3 3-3-3-3 3-3-3z" fill="#fff"/><circle cx="20" cy="21" r="2" fill="#111"/><circle cx="28" cy="21" r="2" fill="#111"/></svg>',
  xcode: '<svg viewBox="0 0 48 48"><path d="M14 33l20-20M17 12l6 6M30 30l5 5" stroke="#fff" stroke-width="4" stroke-linecap="round"/></svg>',
  messages: '<svg viewBox="0 0 48 48"><path d="M24 11c-9 0-15 5.6-15 12.4 0 3.9 2 7.3 5.2 9.6L13 38l6-3c1.5.4 3.2.6 5 .6 9 0 15-5.6 15-12.3S33 11 24 11z" fill="#fff"/></svg>',
  notes: '<svg viewBox="0 0 48 48"><rect x="0" y="0" width="48" height="13" fill="#f7c948"/><path d="M10 22h28M10 29h28M10 36h20" stroke="#c9c4b5" stroke-width="2"/></svg>',
  mail: '<svg viewBox="0 0 48 48"><rect x="9" y="14" width="30" height="21" rx="3" fill="#fff"/><path d="M10 16l14 10 14-10" fill="none" stroke="#1e6ff2" stroke-width="2"/></svg>',
  music: '<svg viewBox="0 0 48 48"><path d="M20 32V15l14-3v17" fill="none" stroke="#fff" stroke-width="3"/><circle cx="17" cy="32" r="4" fill="#fff"/><circle cx="31" cy="29" r="4" fill="#fff"/></svg>',
};
export const appIcon = app => `<i class="app-icon" data-app="${app}">${GLYPHS[app]}</i>`;

const icon = document.querySelector('link[rel=icon]').href; // the documentation shows the desk from nested pages
const lights = '<span class="lights"><i></i><i></i><i></i></span>';
const sym = p => `<svg class="sym" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round">${p}</svg>`;
const SYM = {
  tray: sym('<path d="M2 9h3.5l1 2h3l1-2H14M3.5 3h9L14 9v4H2V9z"/>'), sent: sym('<path d="M14 2 2 7l5 2 2 5z"/>'), doc: sym('<path d="M4 2h5l3 3v9H4zM9 2v3h3"/>'),
  archive: sym('<path d="M2 3h12v3H2zM3 6v7h10V6M6.5 9h3"/>'), folder: sym('<path d="M2 4h4l1.5 1.5H14V13H2z"/>'), house: sym('<path d="M2 7.5 8 3l6 4.5V13H2z"/>'),
  radio: sym('<circle cx="8" cy="8" r="1.5"/><path d="M5 5a4 4 0 0 0 0 6M11 5a4 4 0 0 1 0 6"/>'), albums: sym('<rect x="2" y="4" width="10" height="10" rx="1.5"/><path d="M5 2h9v9"/>'),
  note: sym('<path d="M6 12V3l7-1.5v9"/><circle cx="4.5" cy="12" r="1.5"/><circle cx="11.5" cy="10.5" r="1.5"/>'), sidebar: sym('<rect x="1.5" y="2.5" width="13" height="11" rx="2.5"/><path d="M6 2.5v11"/>'),
  back: sym('<path d="M10 3 5 8l5 5"/>'), fwd: sym('<path d="m6 3 5 5-5 5"/>'), share: sym('<path d="M8 10V2M5 4.5 8 1.5l3 3M4 7H3v7h10V7h-1"/>'), plus: sym('<path d="M8 3v10M3 8h10"/>'), tabs: sym('<rect x="2" y="4" width="9" height="9" rx="2"/><path d="M5 2h7a2 2 0 0 1 2 2v7"/>'),
};
const row = (icon, label, cls = '', extra = '') => `<p class="${cls}">${SYM[icon]}<span>${label}</span>${extra}</p>`;
const swift = [
  '<k>public func</k> <f>focusedColumnLeftScrollOffset</f>(',
  '  workspace: <t>Workspace</t>,',
  '  viewport: <t>Rect</t> = <t>Rect</t>(x: <n>0</n>, y: <n>0</n>, width: <n>1_000</n>, height: <n>1</n>),',
  '  windows: [<t>Window</t>] = [],',
  '  settings: <t>LayoutSettings</t> = <t>LayoutSettings</t>()',
  ') -> <t>Double</t> {',
  '  <k>let</k> windowsByID = <t>Dictionary</t>(uniqueKeysWithValues: windows.<f>map</f> { ($0.id, $0) })',
  '  <k>let</k> widths = <f>columnWidthsInViewports</f>(',
  '    workspace.columns, viewport: viewport, windowsByID: windowsByID, settings: settings',
  '  )',
  '  <k>let</k> focusedLeft = widths.<f>prefix</f>(workspace.focusedColumn).<f>reduce</f>(<n>0</n>, +)',
  '  <k>let</k> totalWidth = widths.<f>reduce</f>(<n>0</n>, +)',
  '  <k>return</k> <f>min</f>(<f>max</f>(focusedLeft, <n>0</n>), <f>max</f>(totalWidth - <n>1</n>, <n>0</n>))',
  '}',
];
const repoFiles = [
  ['dir', '.github', 'feat(site): refresh landing page presentation', '8 days ago'], ['dir', 'Sources', 'fix(overview): show the captured wallpaper on every opening', '10 hours ago'],
  ['dir', 'Support', 'chore: prepare the next release', '8 days ago'], ['dir', 'Tests', 'fix(overview): show the captured wallpaper on every opening', '10 hours ago'],
  ['dir', 'docs', 'fix(macos): keep the ribbon reactive to window lifecycle', '14 hours ago'], ['dir', 'script', 'fix(macos): keep the ribbon reactive to window lifecycle', '14 hours ago'],
  ['dir', 'site', 'feat(permissions): request Screen Recording after Accessibility', '15 hours ago'], ['file', 'AGENTS.md', 'feat(permissions): request Screen Recording after Accessibility', '15 hours ago'],
  ['file', 'CONFIGURATION.md', 'fix(layout): keep configured gaps at every screen edge', '15 hours ago'], ['file', 'LICENSE', 'chore: prepare repository for public release', '3 months ago'],
  ['file', 'Package.swift', 'refactor(runtime): isolate navigation from the main actor', '5 weeks ago'], ['file', 'README.md', 'feat(permissions): request Screen Recording after Accessibility', '15 hours ago'],
];
const topics = ['macos', 'window-manager', 'niri', 'scrolling', 'tiling', 'swift'];

const CONTENT = {
  safari: title => `<div class="tb">${lights}<span class="tb-btns">${SYM.sidebar}</span><span class="tb-btns">${SYM.back}${SYM.fwd}</span><span class="url">${title === 'docs' ? 'developer.apple.com' : 'github.com'}</span><span class="tb-btns">${SYM.share}${SYM.plus}${SYM.tabs}</span></div>
    ${title === 'docs' ? `<div class="docs"><aside><p class="h">Application Services</p><p>AXUIElement</p><p class="on">AXUIElementSetAttributeValue</p><p>AXObserver</p><p>kAXPositionAttribute</p><p>kAXSizeAttribute</p><p>kAXFocusedWindowAttribute</p></aside><article><p class="eyebrow">Function</p><h4>AXUIElementSetAttributeValue</h4><p>Sets the accessibility object’s attribute to the specified value.</p><pre>func AXUIElementSetAttributeValue(\n  _ element: AXUIElement,\n  _ attribute: CFString,\n  _ value: CFTypeRef\n) -> AXError</pre><p class="h2">Discussion</p><p>You can send this message to any object that has an attribute that is settable.</p></article></div>`
    : `<div class="gh"><div class="gh-head"><img src="${icon}" alt=""><b>qeude / <strong>Defi</strong></b><span class="pub">Public</span><span class="gh-act">◉ Watch <i>1</i></span><span class="gh-act">⑂ Fork <i>2</i></span><button type="button" tabindex="-1" class="gh-act gh-star" title="You know you want to">☆ <span>Star</span> <i>37</i></button><a tabindex="-1" class="gh-real" href="https://github.com/qeude/Defi" target="_blank" rel="noopener">Thanks! Now star it for real ↗</a></div>
      <div class="gh-tabs"><span class="on">‹› Code</span><span>⊙ Issues <i>2</i></span><span>⇅ Pull requests <i>1</i></span><span>▷ Actions</span><span>▦ Projects</span><span>⛉ Security</span><span>⌁ Insights</span></div>
      <div class="gh-body"><div class="gh-main"><div class="gh-bar"><span class="gh-btn">⑂ main ▾</span><span class="gh-muted">6 Branches · 12 Tags</span><span class="gh-btn gh-goto">Go to file</span><span class="gh-btn gh-code">‹› Code ▾</span></div>
      <div class="gh-files"><p class="gh-commit"><i></i><b>qeude</b> fix(overview): show the captured wallpaper on every opening (<u>#170</u>) <span>c12e82c · 10 hours ago · <b>160 Commits</b></span></p>${repoFiles.map(([kind, name, message, when]) => `<p><i class="${kind}"></i><span>${name}</span><em>${message}</em><small>${when}</small></p>`).join('')}</div>
      <div class="gh-readme"><p class="gh-readme-tab"><b>README</b><span>MIT license</span></p><img src="${icon}" alt=""><h4>Defi</h4><p>A fast, native scrollable-tiling window manager for macOS, inspired by Niri.</p><code>brew install --cask qeude/tap/defi</code><p class="gh-egg">Psst: you are looking at it. Press <kbd>⌃⌥</kbd> <kbd>→</kbd>.</p></div></div>
      <aside class="gh-about"><h5>About</h5><p>A fast, native scrollable-tiling window manager for macOS, inspired by Niri.</p><p class="gh-link">⚲ getdefi.app</p><p class="gh-topics">${topics.map(t => `<span>${t}</span>`).join('')}</p><p class="gh-muted">▤ Readme<br>⚖ MIT license<br>☆ <b class="gh-stars">37</b> stars<br>◉ 1 watching<br>⑂ 2 forks</p><h5>Releases <i>12</i></h5><p><span class="gh-latest">Latest</span> Defi ${document.querySelector('.w-brand small')?.textContent ?? ''}</p></aside></div></div>`}`,
  ghostty: title => `<div class="tb tb-term">${lights}<span class="tb-title">${title === 'tests' ? 'swift test' : '~'}</span></div><pre class="term">${title === 'tests'
    ? `<g>~/Developer/Defi</g> <p>❯</p> swift test --filter DefiCoreTests
Building for debugging...
[412/412] Linking DefiPackageTests
Test Suite 'DefiCoreTests' started
<d>✔ focusedColumnScrollTarget() passed (0.002 seconds)</d>
<d>✔ cycleWidthWrapsAtBothEnds() passed (0.001 seconds)</d>
<d>✔ parkingStaysOnItsOwnDisplay() passed (0.004 seconds)</d>
<d>✔ overviewKeepsRibbonOrder() passed (0.003 seconds)</d>
<d>✔ trailingWorkspaceStaysEmpty() passed (0.001 seconds)</d>
<g>✔ Test run passed with 0 failures</g>
<g>~/Developer/Defi</g> <p>❯</p> <u> </u>`
    : `<g>~</g> <p>❯</p> brew install --cask qeude/tap/defi
<b>==></b> Tapping qeude/tap
<b>==></b> Downloading Defi
######################################## 100.0%
<b>==></b> Installing Cask <g>defi</g>
<b>==></b> Moving App 'Defi.app' to '/Applications/Defi.app'
🍺  defi was successfully installed!
<g>~</g> <p>❯</p> open -a Defi
<g>~</g> <p>❯</p> <u> </u>`}</pre>`,
  xcode: () => `<div class="tb tb-xcode">${lights}<span class="run">▶</span><span class="scheme">Defi › My Mac</span><span class="status">Build Succeeded | Today at 9:41</span></div><div class="xc"><aside><p>▾ Defi</p><p class="i1">▾ Sources</p><p class="i2">▾ DefiCore</p><p class="i3">Animation.swift</p><p class="i3">ContinuousStrip.swift</p><p class="i3">Layout.swift</p><p class="i3">Overview.swift</p><p class="i3">Parking.swift</p><p class="i3 on">WorkspaceScrolling.swift</p><p class="i2">▸ DefiMacOS</p><p class="i2">▸ DefiRuntime</p><p class="i1">▸ Tests</p></aside><div class="code"><p class="crumb">DefiCore › WorkspaceScrolling.swift › focusedColumnLeftScrollOffset</p>${swift.map((line, i) => `<p><span class="no">${i + 3}</span>${line}</p>`).join('')}</div></div>`,
  messages: () => `<div class="msg"><aside>${lights}<p class="search">Search</p>${[['Hermance', 'Ship it.', true], ['Doudi', 'You still owe me a croissant 🥐'], ['Tom', 'Tests pass on both monitors'], ['Design', 'New hero is live'], ['Mom', 'Call me tonight?']].map(([who, what, on]) => `<div class="conv${on ? ' on' : ''}"><i>${who[0]}</i><p><b>${who}</b>${what}</p></div>`).join('')}</aside><div class="thread"><p class="to">To: <b>Hermance</b></p><p class="in">Is the review ready?</p><p class="out">Pushed. Control-Option → takes you to the terminal.</p><p class="in">Tests pass on both monitors 🎉</p><p class="out">Ship it.</p><p class="compose">iMessage</p></div></div>`,
  notes: () => `<div class="notes"><aside>${lights}<p class="h">iCloud</p>${row('folder', 'All iCloud', '', '<small>24</small>')}${row('folder', 'Notes', '', '<small>18</small>')}${row('folder', 'Defi', 'on', '<small>6</small>')}</aside><div class="nlist"><p class="mh"><b>Defi</b><span>6 notes</span></p><p class="on"><b>Launch list</b><span><i>9:41</i> Record the new hero</span></p><p><b>Shortcuts to learn</b><span><i>Yesterday</i> ⌃⌥ O for the Overview</span></p><p><b>Ideas</b><span><i>Monday</i> A workspace per project</span></p></div><article><p class="date">27 October 2026 at 9:41</p><h4>Launch list</h4><p>☑ Record the new hero</p><p>☑ Columns, not tiles</p><p>☐ Try two monitors</p><p>☐ Name the dev workspace</p><p>☐ Send Doudi the link (promised)</p><h5>Shortcuts</h5><p>⌃⌥ ← → move between columns</p><p>⌃⌥ U I switch workspace</p><p>⌃⌥ O Overview</p><p>⌃⌥ − = column width</p></article></div>`,
  mail: () => `<div class="mail"><aside>${lights}<p class="h">Favorites</p>${row('tray', 'Inbox', 'on', '<small>3</small>')}${row('sent', 'Sent')}${row('doc', 'Drafts')}${row('archive', 'Archive')}</aside><div class="list"><p class="mh"><b>Inbox</b><span>3 unread</span></p>${[['GitHub', '[qeude/Defi] New release', 'Defi tidies your desktop into scrolling columns…', true], ['Homebrew', 'qeude/tap updated', 'A new defi cask is available'], ['Hermance', 'Landing page', 'The interactive hero is great, can we…'], ['Apple Developer', 'macOS 26.1 is available', 'Download the release notes…']].map(([from, subject, preview, on]) => `<div class="row${on ? ' on' : ''}"><b>${from}</b><p>${subject}</p><em>${preview}</em></div>`).join('')}</div><article><h4>[qeude/Defi] New release</h4><p class="from">GitHub · 9:12</p><p>Defi tidies your desktop into scrolling columns. Workspace switches now slide on the overlay, and your layout survives a restart.</p></article></div>`,
  music: () => `<div class="music"><aside>${lights}<p class="h">Apple Music</p>${row('house', 'Home')}${row('radio', 'Radio')}<p class="h">Library</p>${row('albums', 'Albums', 'on')}${row('note', 'Songs')}</aside><div class="albums">${['#fa2d55,#ffb86b', '#7a5cff,#2b6df2', '#0acf83,#1abcfe', '#ffcf7a,#ff7262', '#c099ff,#5b3cc4', '#1b1b1d,#5a5d6a'].map((c, i) => `<figure><i style="background:linear-gradient(135deg,${c})"></i><figcaption>${['Night Drive', 'Columns', 'Horizon', 'Late Light', 'Without the Edges', 'Doudi’s Mix'][i]}</figcaption></figure>`).join('')}</div><div class="player"><i></i><p><b>Night Drive</b>Defi Ensemble</p><span>⏮ ⏸ ⏭</span></div></div>`,
};

// A column is a stack of windows (DefiCore's Column); floating windows sit above, at their own frame.
const DEFAULT_WIDTH = 0.8; // [layout] default_column_width
// shortcut: Defi refuses a join when the stack would not fit the windows' minimum heights; three windows stand in for that limit.
const MAX_STACK = 3;
const col = (app, title, w, mess) => ({ w, wins: [{ app, title, mess }], focus: 0, tabbed: false });
const workspace = cols => ({ focus: 0, scroll: 0, cols, floats: [], floatFocus: 0, layer: 'tiled' });
const initialSpaces = () => [
  workspace([col('safari', 'GitHub — qeude/Defi', 0.66, [150, 64, 900, 600, 9]), col('ghostty', '~', 0.33, [700, 330, 560, 400, 6]), col('notes', 'Launch list', 0.5, [300, 230, 520, 480, 3]), col('mail', 'Inbox', 0.5, [830, 96, 560, 500, 4])]),
  workspace([col('xcode', 'WorkspaceScrolling.swift', 0.66, [60, 150, 980, 620, 2]), col('ghostty', 'tests', 0.33, [990, 380, 420, 360, 7]), col('messages', 'Hermance', 0.5, [440, 52, 600, 440, 5]), col('safari', 'docs', 0.5, [720, 250, 660, 500, 1])]),
  workspace([col('music', 'Music', 0.66, [24, 40, 520, 400, 0])]),
];

// Defi's built-in layers: Control-Option focuses, adding Command moves.
const KEYS = {
  ArrowLeft: 'focus-column left', ArrowRight: 'focus-column right', ArrowUp: 'focus-window up', ArrowDown: 'focus-window down',
  KeyH: 'focus-column left', KeyL: 'focus-column right', KeyK: 'focus-window up', KeyJ: 'focus-window down',
  Home: 'focus-column first', End: 'focus-column last', KeyO: 'toggle-overview',
  KeyU: 'focus-workspace down', KeyI: 'focus-workspace up', PageDown: 'focus-workspace down', PageUp: 'focus-workspace up',
  Minus: 'cycle-width previous', Equal: 'cycle-width next', KeyR: 'cycle-width next', KeyF: 'maximize-column',
  Semicolon: 'join-window left', Quote: 'join-window right', Period: 'unjoin-windows', KeyV: 'toggle-floating',
  KeyW: 'toggle-column-tabbed-display', KeyP: 'pin-column left', KeyS: 'toggle-scratchpad',
  KeyC: 'center-column', BracketLeft: 'consume-or-expel-window left', BracketRight: 'consume-or-expel-window right',
  Tab: 'recent-windows next', Enter: 'activate-window',
};
const COMMAND_KEYS = {
  ArrowLeft: 'move-column left', ArrowRight: 'move-column right', ArrowUp: 'move-window up', ArrowDown: 'move-window down',
  KeyH: 'move-column left', KeyL: 'move-column right', KeyK: 'move-window up', KeyJ: 'move-window down',
  Home: 'move-column first', End: 'move-column last',
  KeyU: 'move-column-to-workspace down', KeyI: 'move-column-to-workspace up', PageDown: 'move-column-to-workspace down', PageUp: 'move-column-to-workspace up',
};
// The preview has one display, so the display shortcuts change nothing, as in Defi.
const SHIFT_KEYS = {
  KeyV: 'activate-floating', Comma: 'focus-floating previous', Period: 'focus-floating next',
  KeyP: 'pin-column right', KeyS: 'toggle-scratchpad-window',
  KeyI: 'reorder-workspace up', KeyU: 'reorder-workspace down', PageUp: 'reorder-workspace up', PageDown: 'reorder-workspace down',
  Tab: 'recent-windows previous', Slash: 'toggle-cheatsheet',
};
// The stack steps (join, move along it, unjoin, then narrow back to 0.33) leave the first workspace as it was.
export const DEMO = ['ArrowRight', 'Semicolon', 'KeyK', 'KeyJ', 'Period', 'Minus', 'Minus', 'Minus', 'ArrowRight', 'Equal', 'ArrowLeft', 'KeyU', 'ArrowRight', 'ArrowRight', 'KeyO', 'KeyU', 'KeyO', 'KeyI', 'KeyI', 'Home'];

// Defi's cheatsheet for the built-in keys, as CheatsheetView lays it out: two balanced
// columns of sections; each row is a chord, its action, then its companion chord and action.
const cheatsheet = [
  [
    ['Columns', [['⌃⌥', '←', 'Column left', '⌃⌥⌘', 'Move column left'], ['⌃⌥', '→', 'Column right', '⌃⌥⌘', 'Move column right'], ['⌃⌥', '↖', 'First column', '⌃⌥⌘', 'Move column to first'], ['⌃⌥', '↘', 'Last column', '⌃⌥⌘', 'Move column to last'], ['⌃⌥', 'C', 'Center column'], ['⌃⌥', 'W', 'Tabs or stack'], ['⌃⌥', 'P', 'Pin column left', '⌃⌥⇧', 'Pin column right']]],
    ['Windows in a column', [['⌃⌥', '↑', 'Window up', '⌃⌥⌘', 'Move window up'], ['⌃⌥', '↓', 'Window down', '⌃⌥⌘', 'Move window down'], ['⌃⌥', '[', 'Join or leave stack left'], ['⌃⌥', ']', 'Join or leave stack right'], ['⌃⌥', '.', 'Unjoin'], ['⌃⌥', ';', 'Join left column'], ['⌃⌥', "'", 'Join right column']]],
  ],
  [
    ['Workspaces', [['⌃⌥', 'I', 'Workspace up', '⌃⌥⌘', 'Move column to workspace up'], ['⌃⌥', 'U', 'Workspace down', '⌃⌥⌘', 'Move column to workspace down'], ['⌃⌥', '⇥', 'Recent windows', '⌃⌥⇧', 'Recent windows, backward'], ['⌃⌥', '`', 'Recent windows of this app', '⌃⌥⇧', 'Recent windows of this app, backward'], ['⌃⌥', '1–9', 'Workspace 1–9', '⌃⌥⌘', 'Move column to workspace 1–9'], ['⌃⌥', 'O', 'Overview'], ['⌃⌥⇧', 'I', 'Reorder workspace up'], ['⌃⌥⇧', 'U', 'Reorder workspace down'], ['⌃⌥', '↩', 'Activate window']]],
    ['Displays', [['⌃⌥⇧', '←↑↓→', 'Focus display', '⌃⌥⇧⌘', 'Move column to display']]],
    ['Size', [['⌃⌥', '−', 'Narrower'], ['⌃⌥', '=', 'Wider'], ['⌃⌥', 'F', 'Maximize column']]],
    ['Floating', [['⌃⌥', 'V', 'Float or tile window', '⌃⌥⇧', 'Floating windows or columns'], ['⌃⌥⇧', ',', 'Previous floating'], ['⌃⌥⇧', '.', 'Next floating'], ['⌃⌥', 'S', 'Show or hide scratchpad', '⌃⌥⇧', 'Add to or take out of scratchpad']]],
    ['Other', [['⌃⌥⇧', '/', 'Shortcuts'], ['⌃⌥', 'Drag', 'Move window']]],
  ],
];
const chord = (mods, key) => `<span class="chord"><kbd>${mods}</kbd><kbd>${key}</kbd></span>`;
export const cheatsheetMarkup = () => cheatsheet.map(groups => `<div class="cs-col">${groups.map(([title, rows]) => `<h5>${title}</h5>${rows.map(([mods, key, action, shiftMods, shiftAction]) => `${chord(mods, key)}<span>${action}</span>${shiftMods ? `${chord(shiftMods, key)}<span>${shiftAction}</span>` : '<i></i><i></i>'}`).join('')}`).join('')}</div>`).join('');

const shownTitle = title => (title === 'docs' ? 'Developer Documentation' : title === 'tests' ? 'swift test' : title);

export function windowMarkup({ app, title }) {
  return `<div class="ov-title" aria-hidden="true">${appIcon(app)}<span>${shownTitle(title)}</span></div><div class="app app-${app}" aria-hidden="true">${CONTENT[app](title)}</div>`;
}

export function mountDesk(root, { reducedMotion, onCommand: report = () => {}, size }) {
  // Any other command ends a swipe and its landing, so no row keeps a stale shift.
  function onCommand(code, command) {
    if (code !== 'Swipe') stopSwipe();
    report(code, command);
  }
  root.innerHTML = `<div class="screen">
    <div class="wallpaper"></div><div class="ov-backdrop"></div>
    <div class="track"></div>
    <div class="fixed"></div>
    <div class="menubar"><span class="mb-apple"><svg viewBox="0 0 14 17"><path fill="currentColor" d="M11.6 9c0-2 1.7-3 1.8-3.1-1-1.4-2.5-1.6-3-1.6-1.3-.1-2.5.8-3.1.8-.7 0-1.6-.7-2.7-.7C3.2 4.4 1.9 5.3 1.2 6.6c-1.5 2.6-.4 6.4 1 8.5.7 1 1.5 2.2 2.6 2.1 1-.1 1.4-.7 2.7-.7 1.2 0 1.6.7 2.7.6 1.1 0 1.8-1 2.5-2 .8-1.2 1.1-2.3 1.1-2.4 0 0-2.2-.8-2.2-3.7ZM9.5 2.9c.6-.7 1-1.7.9-2.7-.9 0-1.9.6-2.5 1.3-.6.6-1 1.6-.9 2.6 1 .1 1.9-.5 2.5-1.2Z"/></svg></span><b class="mb-app"></b><span class="mb-menus"></span>
      <span class="mb-right"><button type="button" class="mb-defi" aria-haspopup="menu" aria-label="Defi menu"><svg viewBox="0 0 18 14"><rect x="1" y="1" width="4" height="12" rx="1.2"/><rect x="7" y="1" width="4" height="12" rx="1.2"/><rect x="13" y="1" width="4" height="12" rx="1.2"/></svg><span class="mb-label"></span></button>
      <svg class="mb-ico" viewBox="0 0 20 14"><path d="M10 13l2.2-2.6a3 3 0 0 0-4.4 0zM4.5 7.3l1.6 1.8a5.5 5.5 0 0 1 7.8 0l1.6-1.8a8 8 0 0 0-11 0zM1 3.6l1.6 1.8a10.5 10.5 0 0 1 14.8 0L19 3.6a13 13 0 0 0-18 0z" fill="currentColor"/></svg>
      <svg class="mb-ico battery" viewBox="0 0 28 13"><rect x=".5" y=".5" width="24" height="12" rx="3.5" fill="none" stroke="currentColor" opacity=".5"/><rect x="2.5" y="2.5" width="17" height="8" rx="2" fill="currentColor"/><path d="M26 4.5v4a2 2 0 0 0 0-4z" fill="currentColor" opacity=".5"/></svg>
      <svg class="mb-ico" viewBox="0 0 16 14"><rect x="1" y="1" width="6" height="5" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.4"/><rect x="1" y="8" width="6" height="5" rx="2.5" fill="currentColor"/><rect x="9" y="1" width="6" height="5" rx="2.5" fill="currentColor"/><rect x="9" y="8" width="6" height="5" rx="2.5" fill="none" stroke="currentColor" stroke-width="1.4"/></svg>
      <span class="mb-clock"></span></span></div>
    <div class="defi-menu" role="menu" hidden></div>
    <div class="spotlight" aria-hidden="true"><div class="sp-bar"><svg viewBox="0 0 20 20"><circle cx="8.5" cy="8.5" r="6" fill="none" stroke="currentColor" stroke-width="2"/><path d="M13 13l5 5" stroke="currentColor" stroke-width="2" stroke-linecap="round"/></svg><span class="sp-text"></span></div><div class="sp-result"><img src="${icon}" alt=""><b>Defi</b><span>Application</span></div></div>
    <div class="dock">${DOCK_APPS.map(app => `<button type="button" class="dock-item" data-app="${app}" aria-label="${APPS[app].name}">${appIcon(app)}<span class="dot"></span><span class="tip">${APPS[app].name}</span></button>`).join('')}</div>
    <div class="cheatsheet" aria-hidden="true"></div>
    <div class="switcher" aria-hidden="true"></div>
  </div>`;
  root.style.setProperty('--spring', SPRING);
  root.style.setProperty('--spring-s', `${SPRING_S.toFixed(3)}s`);
  const screen = root.querySelector('.screen');
  const track = root.querySelector('.track');
  const fixed = root.querySelector('.fixed');
  const menuApp = root.querySelector('.mb-app');
  const menus = root.querySelector('.mb-menus');
  const label = root.querySelector('.mb-label');
  const defiButton = root.querySelector('.mb-defi');
  const defiMenu = root.querySelector('.defi-menu');
  const sheet = root.querySelector('.cheatsheet');
  const switcherPanel = root.querySelector('.switcher');
  const spaces = initialSpaces();
  let active = 0;
  let overview = false;
  let recent = [];
  let switcher = null; // { list, index } while the modifiers stay down
  let zoomTimer;
  let messy = !reducedMotion.matches; // Before Defi starts, the windows overlap as on any Mac.
  const els = new Map();
  const rows = new Map();
  const rails = new Map();
  const TAB_RESERVE = 24; // 20 pt rail + 4 pt gap, matching DefiCore's tabIndicatorReserve
  // The screen's pinned column and the scratchpad live outside every workspace; `outside` says when one holds the focus.
  let pin = null; // { column, side }
  const scratch = { wins: [], focus: 0, shown: false }; // wins: [{ win, frame }]
  let outside = null; // 'pin' | 'scratch'
  const pinWidth = () => Math.min(pin.column.w, 0.5) * (W - GAP) - GAP;
  const pinRoom = () => (pin ? pinWidth() + GAP : 0);
  const stripX = () => (pin?.side === 'left' ? pinRoom() : 0);
  const room = () => W - pinRoom();
  const isEmpty = space => !space.cols.length && !space.floats.length;
  function focusedWin(space) {
    if (outside === 'pin') return pin.column.wins[pin.column.focus];
    if (outside === 'scratch') return scratch.wins[scratch.focus].win;
    if (space.layer === 'floating' && space.floats.length) return space.floats[space.floatFocus].win;
    return space.cols[space.focus]?.wins[space.cols[space.focus].focus];
  }
  const allWins = space => [...space.cols.flatMap(c => c.wins), ...space.floats.map(f => f.win)];
  const outsideWins = () => [...(pin ? pin.column.wins : []), ...scratch.wins.map(s => s.win)];

  const rowFor = space => {
    if (!rows.has(space)) {
      const row = document.createElement('div');
      row.className = 'ws';
      row.innerHTML = '<button type="button" class="ov-more left" tabindex="-1" aria-label="Previous columns"></button><button type="button" class="ov-more right" tabindex="-1" aria-label="Next columns"></button>';
      // A pill pages the row by one column, like Defi's.
      row.querySelectorAll('.ov-more').forEach((pill, i) => pill.addEventListener('click', event => {
        event.stopPropagation();
        hideSheet(true);
        const from = space.ovOffset ?? firstVisible(space);
        space.ovOffset = Math.min(Math.max(from + (i ? 1 : -1), 0), space.cols.length - 1);
        render();
      }));
      track.append(row);
      rows.set(space, row);
    }
    return rows.get(space);
  };

  let dragged = false;
  function windowElement(win) {
    if (els.has(win)) return els.get(win);
    const el = document.createElement('div');
    el.className = 'win';
    el.innerHTML = windowMarkup(win);
    el.addEventListener('click', event => {
      event.stopPropagation();
      if (dragged) return void (dragged = false);
      const star = event.target.closest('.gh-star');
      if (star) {
        // Easter egg: the Star button works (locally), and the About count follows.
        const on = star.classList.toggle('on');
        star.querySelector('span').textContent = on ? 'Starred' : 'Star';
        el.querySelectorAll('.gh-star i, .gh-stars').forEach(count => { count.textContent = on ? 38 : 37; });
      }
      closeMenu();
      hideSheet(true);
      if (messy) launch({ quick: true });
      focusWin(win);
      overview = false;
      onCommand(null, 'click');
      render();
    });
    el.addEventListener('pointerdown', event => startDrag(event, win, el));
    els.set(win, el);
    return el;
  }

  function focusWin(win) {
    outside = null;
    if (pin?.column.wins.includes(win)) {
      outside = 'pin';
      pin.column.focus = pin.column.wins.indexOf(win);
      return;
    }
    const held = scratch.wins.findIndex(s => s.win === win);
    if (held >= 0) {
      // Focusing a parked scratchpad window shows the scratchpad.
      Object.assign(scratch, { focus: held, shown: true });
      outside = 'scratch';
      return;
    }
    spaces.forEach((space, index) => {
      const float = space.floats.findIndex(f => f.win === win);
      const column = space.cols.findIndex(c => c.wins.includes(win));
      if (float >= 0) Object.assign(space, { floatFocus: float, layer: 'floating' });
      else if (column >= 0) {
        Object.assign(space, { focus: column, layer: 'tiled' });
        space.cols[column].focus = space.cols[column].wins.indexOf(win);
      } else return;
      active = index;
    });
  }

  // One empty trailing workspace; other empty workspaces go away once inactive.
  function normalize() {
    const current = spaces[active];
    for (let i = spaces.length - 2; i >= 0; i--) {
      if (isEmpty(spaces[i]) && spaces[i] !== current) spaces.splice(i, 1);
    }
    if (!isEmpty(spaces.at(-1))) spaces.push(workspace([]));
    active = spaces.indexOf(current);
    for (const [space, row] of rows) {
      if (spaces.includes(space)) continue;
      row.remove();
      rows.delete(space);
    }
  }

  // center_focused_column = "never": scroll from `scroll` only as far as needed to reveal `frame`.
  function reveal(frame, scroll) {
    if (frame.w > room() - 2 * GAP || frame.x - GAP < scroll) return frame.x - GAP;
    if (frame.x + frame.w + GAP > scroll + room()) return frame.x + frame.w + GAP - room();
    return scroll;
  }
  function layout(space) {
    let x = GAP;
    return space.cols.map(column => {
      // Beside a pinned column a column keeps its width, up to the room left.
      const w = Math.min(column.w * (W - GAP) - GAP, room() - 2 * GAP);
      const frame = { x, w };
      x += w + GAP;
      return frame;
    });
  }
  // A stack divides the usable height evenly, after gaps (CONFIGURATION.md, stacks).
  const USABLE = H - MENU - DOCK - 2 * GAP;
  const stackFrame = (x, w, k, n) => {
    const h = (USABLE - GAP * (n - 1)) / n;
    return { x: x + BORDER, y: MENU + GAP + k * (h + GAP) + BORDER, w: w - 2 * BORDER, h: h - 2 * BORDER };
  };
  // In the Overview a row scrolls by columns: its offset puts that column at the left edge.
  const besidePin = space => {
    const shown = layout(space).flatMap((f, i) => (f.x + f.w > space.scroll && f.x < space.scroll + room() ? [i] : []));
    return (pin.side === 'left' ? shown[0] : shown.at(-1)) ?? space.focus;
  };
  const firstVisible = space => Math.max(0, layout(space).findIndex(f => f.x + f.w > space.scroll));
  const shownScroll = (space, frames) => (overview && space.ovOffset != null && frames[space.ovOffset] ? frames[space.ovOffset].x - GAP : space.scroll);

  function place(win, frame, space, { z = '', delay = '', focused = false, floating = false, hidden = false, parent = rows.get(space) }) {
    const el = windowElement(win);
    if (el.parentElement !== parent) parent.append(el);
    win.frame = frame;
    el.style.transform = `translate3d(${frame.x}px,${frame.y}px,0)`;
    el.style.width = `${frame.w}px`;
    el.style.height = `${frame.h}px`;
    el.style.zIndex = z;
    el.style.transitionDelay = delay;
    el.classList.toggle('is-focused', focused);
    el.classList.toggle('is-floating', floating);
    el.classList.toggle('is-tab-hidden', hidden);
  }

  // Defi's vertical tab rail left of a tabbed column: capsule with app icons, sliding disc, hover title, click to switch.
  function placeRail(column, x, { focused, parent }) {
    let rail = rails.get(column);
    if (!rail) {
      rail = document.createElement('div');
      rail.className = 'tab-rail';
      rail.addEventListener('click', event => {
        const btn = event.target.closest('.tab-btn');
        if (!btn) return;
        event.stopPropagation();
        const win = column.wins[Number(btn.dataset.i)];
        if (!win) return;
        closeMenu();
        hideSheet(true);
        focusWin(win);
        onCommand(null, 'click');
        render();
      });
      rails.set(column, rail);
    }
    if (rail.parentElement !== parent) parent.append(rail);
    const sig = column.wins.map(w => `${w.app}:${w.title}`).join('|');
    if (rail.dataset.sig !== sig) {
      rail.dataset.sig = sig;
      rail.innerHTML = `<i class="tab-disc" aria-hidden="true"></i>${column.wins.map((w, i) => `<button type="button" class="tab-btn" data-i="${i}" tabindex="-1" aria-label="${shownTitle(w.title)}">${appIcon(w.app)}<span class="tab-tip">${shownTitle(w.title)}</span></button>`).join('')}`;
    }
    const count = column.wins.length;
    const h = 6 + count * 14 + Math.max(0, count - 1) * 4;
    const y = Math.round(MENU + GAP + (USABLE - h) / 2);
    rail.style.transform = `translate3d(${x}px,${y}px,0)`;
    rail.style.height = `${h}px`;
    rail.classList.toggle('is-focused', focused);
    rail.querySelector('.tab-disc').style.transform = `translateY(${column.focus * 18}px)`;
    rail.querySelectorAll('.tab-btn').forEach((b, i) => b.classList.toggle('on', i === column.focus));
  }

  function render() {
    normalize();
    const tidying = root.classList.contains('is-tidying');
    const activeRails = new Set();
    spaces.forEach((space, index) => {
      const row = rowFor(space);
      row.style.transform = `translate3d(0,${index * (overview ? OVERVIEW_ROW : H)}px,0)`;
      const frames = layout(space);
      const focused = frames[space.focus];
      if (focused) space.scroll = reveal(focused, space.scroll);
      const scroll = shownScroll(space, frames);
      const selected = !messy && index === active ? focusedWin(space) : null;
      space.cols.forEach((column, i) => {
        const colX = frames[i].x - scroll + stripX();
        const tabbed = column.tabbed && !messy;
        const reserve = tabbed && !overview ? TAB_RESERVE : 0;
        const winX = colX + reserve;
        const winW = reserve ? Math.max(120, frames[i].w - reserve) : frames[i].w;
        column.wins.forEach((win, k) => place(win,
          messy ? { x: win.mess[0] + (W - MIN_W) / 2, y: win.mess[1] - index * H, w: win.mess[2], h: win.mess[3] }
            : stackFrame(winX, winW, tabbed ? 0 : k, tabbed ? 1 : column.wins.length),
          space,
          { z: messy ? win.mess[4] : '', delay: tidying ? `${(index * 4 + i) * 45}ms` : '', focused: win === selected, hidden: tabbed && k !== column.focus },
        ));
        if (tabbed && !overview) {
          activeRails.add(column);
          placeRail(column, colX, { focused: index === active && !outside && space.layer === 'tiled' && i === space.focus, parent: row });
        }
      });
      // Floating windows keep their own frame above the columns.
      space.floats.forEach(({ win, frame }) => place(win, frame, space, { z: 20, focused: win === selected, floating: true }));
      // Columns wholly past the panel's edges, counted on the row's pills.
      const [left, right] = row.querySelectorAll('.ov-more');
      const beyondLeft = frames.filter(f => f.x + f.w - scroll + stripX() < -overviewEdge()).length;
      const beyondRight = frames.filter(f => f.x - scroll + stripX() > W + overviewEdge()).length;
      left.textContent = beyondLeft ? `← ${beyondLeft}` : '';
      right.textContent = beyondRight ? `${beyondRight} →` : '';
    });
    const s = OVERVIEW_SCALE;
    // Opening and closing zoom over 0.22 s; moves inside the Overview take 0.16 s.
    if (overview !== root.classList.contains('is-overview')) {
      root.classList.add('ov-zoom');
      clearTimeout(zoomTimer);
      zoomTimer = setTimeout(() => {
        root.classList.remove('ov-zoom');
        if (!overview) render();
      }, 240);
    }
    // The pinned column and a shown scratchpad stay still on the screen as workspaces change;
    // the Overview, and its closing zoom, carries them in the active row.
    const lift = overview || root.classList.contains('ov-zoom') ? rows.get(spaces[active]) : fixed;
    const current = messy ? null : focusedWin(spaces[active]);
    if (pin) {
      const w = pinWidth();
      const x = pin.side === 'left' ? GAP : W - GAP - w;
      const tabbed = pin.column.tabbed && !messy;
      const reserve = tabbed && !overview ? TAB_RESERVE : 0;
      const winX = x + reserve;
      const winW = reserve ? Math.max(120, w - reserve) : w;
      pin.column.wins.forEach((win, k) => place(win, stackFrame(winX, winW, tabbed ? 0 : k, tabbed ? 1 : pin.column.wins.length), null,
        { z: 15, focused: win === current, hidden: tabbed && k !== pin.column.focus, parent: lift }));
      if (tabbed && !overview) {
        activeRails.add(pin.column);
        placeRail(pin.column, x, { focused: outside === 'pin', parent: lift });
      }
    }
    for (const [column, rail] of rails) {
      if (activeRails.has(column)) continue;
      rail.remove();
      rails.delete(column);
    }
    // A parked scratchpad window waits above the screen, to drop in from the top.
    scratch.wins.forEach(({ win, frame }, i) => place(win, scratch.shown ? frame : { ...frame, y: -frame.h - 80 }, null,
      { z: 30 + i, focused: win === current, floating: true, parent: scratch.shown ? lift : fixed }));
    track.style.transform = overview
      ? `translate3d(${(W * (1 - s)) / 2}px,${H / 2 - (active * OVERVIEW_ROW + H / 2) * s}px,0) scale(${s})`
      : `translate3d(0,${-active * H}px,0)`;
    root.classList.toggle('is-overview', overview);
    const shown = messy ? spaces[0].cols[0].wins[0] : focusedWin(spaces[active]);
    const app = APPS[shown ? shown.app : 'finder'];
    menuApp.textContent = app.name;
    menus.innerHTML = app.menus.map(menu => `<span>${menu}</span>`).join('');
    label.textContent = String(active + 1);
    defiButton.setAttribute('aria-label', `Defi menu, workspace ${active + 1}`);
    root.querySelectorAll('.dock-item').forEach(item => item.classList.toggle('running', [...spaces.flatMap(allWins), ...outsideWins()].some(win => win.app === item.dataset.app)));
    if (!defiMenu.hidden) fillMenu();
    // Defi's focus history, most recent first, behind the recent windows switcher.
    if (shown && !messy && !switcher) recent = [shown, ...recent.filter(win => win !== shown)];
  }

  // Takes a window out of its column or the floating layer, as DefiCore's removeWindow does.
  function detach(space, win) {
    const float = space.floats.findIndex(f => f.win === win);
    if (float >= 0) {
      win.lastFloat = { ...space.floats[float].frame };
      space.floats.splice(float, 1);
      space.floatFocus = Math.max(0, Math.min(space.floatFocus, space.floats.length - 1));
      if (!space.floats.length) space.layer = 'tiled';
      return;
    }
    const index = space.cols.findIndex(c => c.wins.includes(win));
    const column = space.cols[index];
    column.wins.splice(column.wins.indexOf(win), 1);
    if (column.wins.length) column.focus = Math.min(column.focus, column.wins.length - 1);
    else {
      space.cols.splice(index, 1);
      space.focus = Math.max(0, Math.min(space.focus, space.cols.length - 1));
    }
  }
  // A window leaving the strip centers on the screen, or returns to its last floating frame.
  function toggleFloatingFrame(win) {
    const viewport = { x: 0, y: MENU, width: W, height: H - MENU - DOCK };
    const fit = frame => {
      const w = Math.min(frame.w, viewport.width), h = Math.min(frame.h, viewport.height);
      return {
        x: Math.min(Math.max(frame.x, viewport.x), viewport.x + viewport.width - w),
        y: Math.min(Math.max(frame.y, viewport.y), viewport.y + viewport.height - h),
        w, h,
      };
    };
    const last = win.lastFloat;
    if (last
      && last.x + last.w / 2 >= viewport.x && last.x + last.w / 2 < viewport.x + viewport.width
      && last.y + last.h / 2 >= viewport.y && last.y + last.h / 2 < viewport.y + viewport.height) {
      return fit(last);
    }
    const frame = win.frame;
    const w = Math.min(frame.w, viewport.width), h = Math.min(frame.h, viewport.height);
    return { x: viewport.x + (viewport.width - w) / 2, y: viewport.y + (viewport.height - h) / 2, w, h };
  }
  // A new column goes right after the focused one, at the default width.
  function insertColumn(space, win, w = DEFAULT_WIDTH) {
    const index = space.cols.length ? Math.min(space.focus + 1, space.cols.length) : 0;
    space.cols.splice(index, 0, { w, wins: [win], focus: 0, tabbed: false });
    Object.assign(space, { focus: index, layer: 'tiled' });
  }

  // Focus, move and center act on the focused floating window, as DefiRuntime's applyToFloatingWindow does.
  function actOnFloating(space, command) {
    const held = outside === 'scratch' ? scratch.wins[scratch.focus] : !outside && space.layer === 'floating' ? space.floats[space.floatFocus] : null;
    const [verb, side] = command.split(' ');
    if (!held || !/^(focus-column|focus-window|move-column|move-window|center-column)$/.test(verb)) return false;
    const { frame } = held, step = /left|up|first/.test(side) ? -1 : 1, [at, size] = verb.endsWith('window') ? ['y', 'h'] : ['x', 'w'];
    if (verb === 'center-column') Object.assign(frame, { x: (W - frame.w) / 2, y: MENU + (H - MENU - DOCK - frame.h) / 2 });
    else if (verb.startsWith('move')) {
      if (/first|last/.test(side)) return true;
      const keep = Math.min(75, frame[size] / 4);
      const [low, high] = at === 'x' ? [keep - frame.w, W - keep] : [MENU, H - DOCK - Math.max(32, keep)];
      frame[at] = Math.min(high, Math.max(low, frame[at] + 50 * step));
    } else {
      const outermost = /first|last/.test(side), center = f => f.frame[at] + f.frame[size] / 2;
      const distance = f => (outermost ? -step * f.frame[at] : step * (center(f) - center(held)));
      const age = f => (recent.includes(f.win) ? recent.indexOf(f.win) : recent.length);
      const [next] = [...space.floats, ...(scratch.shown ? scratch.wins : [])]
        .filter(f => outermost || distance(f) > 0).sort((a, b) => distance(a) - distance(b) || age(a) - age(b));
      const kept = scratch.wins.indexOf(next);
      if (kept >= 0) { outside = 'scratch'; scratch.focus = kept; }
      else if (next) { outside = null; Object.assign(space, { floatFocus: space.floats.indexOf(next), layer: 'floating' }); }
    }
    return true;
  }
  function act(command) {
    const space = spaces[active];
    const last = space.cols.length - 1;
    const onPin = outside === 'pin';
    const column = onPin ? pin.column : space.cols[space.focus];
    const tiled = () => { space.layer = 'tiled'; };
    // The pinned column cannot move, join, float or be maximized; a scratchpad window cannot change workspace.
    if (onPin && /^(move-column|join-window|consume-or-expel|unjoin|toggle-floating|maximize|center-column|toggle-scratchpad-window)/.test(command)) return render();
    if (actOnFloating(space, command)) return render();
    if (outside === 'scratch' && command.startsWith('move-')) return render();
    if (onPin && space.floats.length && /^(activate-floating|focus-floating)/.test(command)) { outside = null; tiled(); }
    // From the scratchpad, as from any floating window, activate-floating goes back to the columns.
    if (outside === 'scratch' && command === 'activate-floating') {
      if (space.cols.length) { outside = null; tiled(); }
      return render();
    }
    // Any other command on the strip takes the focus back from the scratchpad.
    if (outside === 'scratch' && !/^(focus-workspace|reorder-workspace|toggle-scratchpad|toggle-overview)/.test(command)) outside = null;
    const moveTo = to => {
      if (!column || to < 0 || to > last || to === space.focus) return;
      space.cols.splice(space.focus, 1);
      space.cols.splice(to, 0, column);
      space.focus = to;
    };
    const moveColumnTo = target => {
      if (!column || target < 0 || target >= spaces.length || target === active) return;
      space.cols.splice(space.focus, 1);
      space.focus = Math.max(0, Math.min(space.focus, space.cols.length - 1));
      const into = spaces[target];
      into.cols.splice(into.cols.length ? into.focus + 1 : 0, 0, column);
      Object.assign(into, { focus: into.cols.indexOf(column), layer: 'tiled' });
      active = target;
    };
    const join = step => {
      const into = space.cols[space.focus + step];
      if (!column || !into || (!into.tabbed && into.wins.length >= MAX_STACK)) return;
      const win = column.wins[column.focus];
      detach(space, win);
      into.wins.push(win);
      into.focus = into.wins.length - 1;
      space.focus = space.cols.indexOf(into);
    };
    const position = command.match(/^(focus-workspace|move-column-to-workspace)-position (\d)$/);
    if (position) {
      const target = Math.min(spaces.length - 1, Number(position[2]) - 1);
      if (position[1] === 'focus-workspace') active = target;
      else moveColumnTo(target);
      return render();
    }
    switch (command) {
      case 'focus-column left':
      case 'focus-column right': {
        const side = command.endsWith('left') ? 'left' : 'right';
        if (onPin) {
          // Leaving the pinned column lands on the column showing beside it.
          if (pin.side !== side) { outside = null; tiled(); space.focus = besidePin(space); }
          break;
        }
        tiled();
        if (pin?.side === side && (side === 'left' ? space.focus <= 0 : space.focus >= last)) { outside = 'pin'; break; }
        space.focus = Math.min(Math.max(0, last), Math.max(0, space.focus + (side === 'left' ? -1 : 1)));
        break;
      }
      case 'focus-column first': outside = null; tiled(); space.focus = 0; break;
      case 'focus-column last': outside = null; tiled(); space.focus = Math.max(0, last); break;
      case 'pin-column left':
      case 'pin-column right': {
        const side = command.endsWith('left') ? 'left' : 'right';
        if (onPin && pin.side === side) {
          // Unpinned, the column returns to this workspace's strip on its side.
          const at = side === 'left' ? 0 : space.cols.length;
          space.cols.splice(at, 0, pin.column);
          Object.assign(space, { focus: at, layer: 'tiled' });
          pin = null;
          outside = null;
        } else if (onPin) pin.side = side;
        else if (column && space.layer !== 'floating') {
          // Pinning another column returns the pinned one to the place it leaves.
          space.cols.splice(space.focus, 1, ...(pin ? [pin.column] : []));
          space.focus = Math.max(0, Math.min(space.focus, space.cols.length - 1));
          pin = { column, side };
          outside = 'pin';
        }
        break;
      }
      case 'toggle-scratchpad':
        if (overview || !scratch.wins.length) break;
        scratch.shown = !(scratch.shown && outside === 'scratch');
        outside = scratch.shown ? 'scratch' : null;
        break;
      case 'toggle-scratchpad-window': {
        if (overview) break;
        if (outside === 'scratch') {
          // Taken out, the window stays where it is as an ordinary floating window.
          const [held] = scratch.wins.splice(scratch.focus, 1);
          space.floats.push(held);
          Object.assign(space, { floatFocus: space.floats.length - 1, layer: 'floating' });
          scratch.focus = Math.max(0, scratch.wins.length - 1);
          if (!scratch.wins.length) scratch.shown = false;
          outside = null;
          break;
        }
        const win = focusedWin(space);
        if (!win) break;
        // A tiled window floats first, centered at 60% of the screen, each later one a little offset.
        const n = scratch.wins.length;
        const frame = space.layer === 'floating' && space.floats.length
          ? space.floats[space.floatFocus].frame
          : { x: W * 0.2 + n * 28, y: H * 0.2 + n * 28, w: W * 0.6, h: H * 0.6 };
        detach(space, win);
        scratch.wins.push({ win, frame });
        scratch.focus = n;
        if (scratch.shown) outside = 'scratch';
        break;
      }
      case 'toggle-column-tabbed-display':
        if (column && (onPin || space.layer !== 'floating')) column.tabbed = !column.tabbed;
        break;
      case 'focus-window up': if (column) { tiled(); column.focus = Math.max(0, column.focus - 1); } break;
      case 'focus-window down': if (column) { tiled(); column.focus = Math.min(column.wins.length - 1, column.focus + 1); } break;
      case 'move-window up':
      case 'move-window down': {
        if (!column) break;
        tiled();
        const to = Math.min(Math.max(column.focus + (command.endsWith('up') ? -1 : 1), 0), column.wins.length - 1);
        column.wins.splice(to, 0, ...column.wins.splice(column.focus, 1));
        column.focus = to;
        break;
      }
      case 'consume-or-expel-window left':
      case 'consume-or-expel-window right': {
        if (!column) break;
        tiled();
        const left = command.endsWith('left');
        if (column.wins.length < 2) { join(left ? -1 : 1); break; }
        const win = column.wins[column.focus];
        detach(space, win);
        const at = space.cols.indexOf(column) + (left ? 0 : 1);
        space.cols.splice(at, 0, { w: DEFAULT_WIDTH, wins: [win], focus: 0, tabbed: false });
        space.focus = at;
        break;
      }
      case 'center-column': {
        if (space.layer === 'floating') break;
        const frame = layout(space)[space.focus];
        if (frame) space.scroll = frame.x + frame.w / 2 - room() / 2;
        break;
      }
      case 'reorder-workspace up':
      case 'reorder-workspace down': {
        // The empty trailing workspace stays last.
        const to = active + (command.endsWith('up') ? -1 : 1);
        if (isEmpty(space) || to < 0 || to > spaces.length - 2) break;
        [spaces[active], spaces[to]] = [spaces[to], spaces[active]];
        active = to;
        break;
      }
      case 'activate-window': overview = false; break;
      case 'join-window left': tiled(); join(-1); break;
      case 'join-window right': tiled(); join(1); break;
      case 'unjoin-windows': {
        if (!column || column.wins.length < 2) break;
        const win = column.wins[column.focus];
        detach(space, win);
        insertColumn(space, win);
        break;
      }
      case 'toggle-floating': {
        const win = focusedWin(space);
        if (!win) break;
        const floating = space.layer === 'floating' && space.floats.length;
        detach(space, win);
        if (floating) insertColumn(space, win);
        else {
          space.floats.push({ win, frame: toggleFloatingFrame(win) });
          Object.assign(space, { floatFocus: space.floats.length - 1, layer: 'floating' });
        }
        break;
      }
      case 'activate-floating':
        if (space.layer === 'floating' && space.cols.length) tiled();
        else if (space.floats.length) space.layer = 'floating';
        break;
      case 'focus-floating previous':
      case 'focus-floating next': {
        const n = space.floats.length;
        if (!n) break;
        space.floatFocus = space.layer !== 'floating' ? space.floatFocus : (space.floatFocus + (command.endsWith('next') ? 1 : -1) + n) % n;
        space.layer = 'floating';
        break;
      }
      case 'focus-workspace up': active = Math.max(0, active - 1); break;
      case 'focus-workspace down': active = Math.min(spaces.length - 1, active + 1); break;
      case 'toggle-overview':
        overview = !overview;
        // Each opening starts from the rows' real scroll.
        if (overview) spaces.forEach(s => { delete s.ovOffset; });
        break;
      case 'move-column left': moveTo(space.focus - 1); break;
      case 'move-column right': moveTo(space.focus + 1); break;
      case 'move-column first': moveTo(0); break;
      case 'move-column last': moveTo(last); break;
      case 'cycle-width next':
      case 'cycle-width previous': {
        if (!column) break;
        const step = command.endsWith('next') ? 1 : -1;
        const current = PRESETS.findIndex(p => Math.abs(p - column.w) < 0.01);
        column.w = current < 0 ? PRESETS[step > 0 ? 0 : PRESETS.length - 1] : PRESETS[(current + step + PRESETS.length) % PRESETS.length];
        break;
      }
      case 'maximize-column':
        if (!column) break;
        if (column.w === 1) column.w = column.restore ?? DEFAULT_WIDTH;
        else [column.restore, column.w] = [column.w, 1];
        break;
      case 'move-column-to-workspace up': moveColumnTo(active - 1); break;
      case 'move-column-to-workspace down': moveColumnTo(active + 1); break;
    }
    render();
  }

  function press(code, shift = false, command = false) {
    if (drag) return false; // a card in hand keeps the layout still until it drops
    if (code === 'Escape' && (switcher || pinned)) {
      closeSwitcher();
      hideSheet(true);
      return true;
    }
    const digit = code.match(/^Digit([1-9])$/);
    const action = digit ? `${command ? 'move-column-to-workspace' : 'focus-workspace'}-position ${digit[1]}` : (shift ? SHIFT_KEYS : command ? COMMAND_KEYS : KEYS)[code];
    if (!action || (digit && shift)) return false;
    if (action === 'toggle-cheatsheet') {
      const open = pinned;
      hideSheet(true);
      if (!open) showSheet(true);
      onCommand(code, action);
      return true;
    }
    hideSheet(true);
    closeMenu();
    if (messy) launch({ quick: true });
    // Defi refuses the switcher while the Overview is open.
    if (action.startsWith('recent-windows')) { if (!overview) stepSwitcher(action.endsWith('next') ? 1 : -1); }
    else {
      closeSwitcher();
      act(action);
    }
    onCommand(code, action);
    return true;
  }

  // The recent windows switcher, like Command-Tab for windows: each press selects the next window,
  // letting go of the modifiers focuses it, Escape cancels.
  function stepSwitcher(step) {
    if (!switcher) {
      // By latest focus, then the others in workspace and column order, as recentWindowCandidates lists them.
      const all = [...spaces.flatMap(allWins), ...outsideWins()];
      const list = [...recent.filter(win => all.includes(win)), ...all.filter(win => !recent.includes(win))];
      if (list.length < 2) return;
      switcher = { list, index: 0 };
    }
    const n = switcher.list.length;
    switcher.index = (switcher.index + step + n) % n;
    switcherPanel.innerHTML = switcher.list.map((win, i) => `<div class="rw${i === switcher.index ? ' on' : ''}"><div class="rw-shot"><div class="rw-win">${windowMarkup(win)}</div>${appIcon(win.app)}</div><span>${shownTitle(win.title)}</span></div>`).join('');
    switcherPanel.classList.add('on');
    const card = switcherPanel.children[switcher.index];
    if (card) switcherPanel.scrollLeft = card.offsetLeft - (switcherPanel.clientWidth - card.offsetWidth) / 2;
  }
  function closeSwitcher() {
    switcher = null;
    switcherPanel.classList.remove('on');
  }
  // A click takes over from the switcher, so letting go of the keys afterwards changes nothing.
  root.addEventListener('pointerdown', closeSwitcher, true);
  function release() {
    if (!switcher) return;
    const win = switcher.list[switcher.index];
    closeSwitcher();
    focusWin(win);
    overview = false;
    onCommand(null, 'recent-windows');
    render();
  }

  // In the Overview, plain arrows move the selection; Return and Escape close it.
  // Moving the selection puts its column at the row's left edge, as Defi's Overview does.
  function pressInOverview(code) {
    if (drag) return false;
    if (code === 'Escape' && pinned) {
      hideSheet(true);
      return true;
    }
    if (!overview) return false;
    if (code === 'Enter' || code === 'Escape') {
      hideSheet(true);
      overview = false;
      render();
      onCommand(null, 'toggle-overview');
      return true;
    }
    const command = { ArrowLeft: 'focus-column left', ArrowRight: 'focus-column right', ArrowUp: 'focus-workspace up', ArrowDown: 'focus-workspace down' }[code];
    if (!command) return false;
    hideSheet(true);
    act(command);
    if (command.startsWith('focus-column')) {
      spaces[active].ovOffset = spaces[active].focus;
      render();
    }
    onCommand(null, command);
    return true;
  }

  // Dragging a card in the Overview, as OverviewView does: past 5 pt it follows the pointer; the
  // edges of a card make a new column beside it, its central half joins its stack, and the gap
  // above, between or below the rows makes a new workspace there.
  let drag = null;
  const indicator = document.createElement('i');
  indicator.className = 'ov-drop';
  function trackPoint(event) {
    const box = root.getBoundingClientRect();
    const px = ((event.clientX - box.left) / box.width) * W;
    const py = ((event.clientY - box.top) / box.height) * H;
    const s = OVERVIEW_SCALE;
    const ty = H / 2 - (active * OVERVIEW_ROW + H / 2) * s;
    return { x: (px - (W * (1 - s)) / 2) / s, y: (py - ty) / s };
  }
  function dropTarget(point) {
    // A row shows its wallpaper from under the menu bar to the Dock; the gaps lie between.
    const row = Math.floor((point.y - MENU) / OVERVIEW_ROW);
    if (row < 0 || row >= spaces.length || point.y - MENU - row * OVERVIEW_ROW > H - MENU - DOCK) return { insert: Math.min(Math.max(row + 1, 0), spaces.length) };
    const index = row;
    const space = spaces[index];
    const frames = layout(space);
    const x = point.x + shownScroll(space, frames) - stripX();
    const y = point.y - index * OVERVIEW_ROW;
    const i = frames.findIndex(f => x >= f.x && x <= f.x + f.w);
    if (i < 0) return { space, at: x < (frames[0]?.x ?? 0) ? 0 : space.cols.length, frames };
    const rel = (x - frames[i].x) / frames[i].w;
    if (rel < 0.25) return { space, at: i, frames };
    if (rel > 0.75) return { space, at: i + 1, frames };
    const stack = space.cols[i];
    const slot = stack.tabbed ? stack.wins.length : stack.wins.filter(win => win.frame && win.frame.y + win.frame.h / 2 < y).length;
    return { space, column: stack, slot, frames, i };
  }
  function showIndicator(target) {
    if (target.insert !== undefined) {
      // Niri's insertion hint: a band across three quarters of the strip, centered in the gap.
      const below = spaces[target.insert];
      const gap = OVERVIEW_ROW - (H - MENU - DOCK);
      const row = rows.get(below ?? spaces.at(-1));
      if (indicator.parentElement !== row) row.append(indicator);
      indicator.style.cssText = `left:${W / 8}px;top:${(below ? MENU - gap : H - DOCK) + gap * 0.1}px;width:${W * 0.75}px;height:${gap * 0.8}px`;
      indicator.className = 'ov-drop workspace';
      return;
    }
    const row = rows.get(target.space);
    const scroll = shownScroll(target.space, target.frames) - stripX();
    if (indicator.parentElement !== row) row.append(indicator);
    if (target.column) {
      const f = target.frames[target.i];
      const wins = target.column.wins;
      const shown = target.column.tabbed ? wins[target.column.focus] : null;
      const y = shown ? shown.frame.y + shown.frame.h + GAP / 2 + BORDER : target.slot < wins.length ? wins[target.slot].frame.y - GAP / 2 - BORDER : wins.at(-1).frame.y + wins.at(-1).frame.h + GAP / 2 + BORDER;
      indicator.style.cssText = `left:${f.x - scroll}px;top:${y - 4}px;width:${f.w}px;height:9px`;
      indicator.className = 'ov-drop stack';
    } else {
      const f = target.frames[target.at];
      const prev = target.frames[target.at - 1];
      const x = f ? f.x - GAP / 2 : prev ? prev.x + prev.w + GAP / 2 : GAP;
      indicator.style.cssText = `left:${x - scroll - 21}px;top:${MENU + GAP}px;width:43px;height:${USABLE}px`;
      indicator.className = 'ov-drop column';
    }
  }
  function startDrag(event, win, el) {
    if (!overview || event.button !== 0 || outsideWins().includes(win) || spaces.some(space => space.floats.some(f => f.win === win))) return;
    drag = { win, el, start: trackPoint(event), moving: false };
    el.setPointerCapture(event.pointerId);
  }
  root.addEventListener('pointermove', event => {
    if (!drag) return;
    const point = trackPoint(event);
    const dx = point.x - drag.start.x;
    const dy = point.y - drag.start.y;
    if (!drag.moving && Math.hypot(dx, dy) * OVERVIEW_SCALE < 5) return;
    drag.moving = true;
    drag.el.classList.add('is-dragging');
    drag.el.style.translate = `${dx}px ${dy}px`;
    drag.target = dropTarget(point);
    showIndicator(drag.target);
  });
  const endDrag = event => {
    if (!drag) return;
    const { win, el, moving, target, start } = drag;
    drag = null;
    indicator.remove();
    el.classList.remove('is-dragging');
    if (!moving) return;
    dragged = true;
    const point = trackPoint(event);
    const source = spaces.find(space => space.cols.some(c => c.wins.includes(win)));
    const from = space => space.cols.find(c => c.wins.includes(win));
    const alone = from(source).wins.length === 1;
    // Dropping a lone window beside its own column, or onto itself, changes nothing.
    // So does moving the only window of a workspace into a gap beside it.
    // Below the last row, the empty trailing workspace takes the window.
    if (target.insert === spaces.length) Object.assign(target, { insert: undefined, space: spaces.at(-1), at: 0 });
    const inserting = target.insert !== undefined;
    const noop = inserting ? alone && source.cols.length === 1 && !source.floats.length && [spaces.indexOf(source), spaces.indexOf(source) + 1].includes(target.insert)
      : target.column ? target.column === from(source) && alone : alone && [target.space.cols[target.at - 1], target.space.cols[target.at]].includes(from(source));
    // Start the move from where the card was let go, in the row it lands in.
    const rowShift = (spaces.indexOf(source) - (noop ? spaces.indexOf(source) : inserting ? target.insert : spaces.indexOf(target.space))) * OVERVIEW_ROW;
    if (inserting && !noop) {
      // The new row opens where the drop was; render moves the rows under it down at once.
      const space = workspace([]);
      spaces.splice(target.insert, 0, space);
      rowFor(space).style.transform = `translate3d(0,${target.insert * OVERVIEW_ROW}px,0)`;
      Object.assign(target, { space, at: 0 });
    }
    el.style.transition = 'none';
    el.style.translate = '';
    el.style.transform = `translate3d(${win.frame.x + point.x - start.x}px,${win.frame.y + point.y - start.y + rowShift}px,0)`;
    if (!noop) rows.get(target.space).append(el);
    void el.offsetWidth;
    el.style.transition = '';
    if (!noop) {
      const width = alone ? from(source).w : DEFAULT_WIDTH;
      const before = target.column ? null : target.space.cols[target.at];
      if (target.column) {
        // Reordering inside its own stack: the slot was counted with the window still in it.
        const own = target.column.wins.indexOf(win);
        const slot = own >= 0 && own < target.slot ? target.slot - 1 : target.slot;
        detach(source, win);
        target.column.wins.splice(Math.min(slot, target.column.wins.length), 0, win);
      } else {
        detach(source, win);
        const at = before ? target.space.cols.indexOf(before) : target.space.cols.length;
        target.space.cols.splice(at, 0, { w: width, wins: [win], focus: 0, tabbed: false });
      }
      focusWin(win);
      onCommand(null, 'drop');
    }
    render();
  };
  root.addEventListener('pointerup', endDrag);
  root.addEventListener('pointercancel', endDrag);

  // Defi's menu-bar item.
  function fillMenu() {
    defiMenu.innerHTML = `<p class="mh">Workspaces</p>${spaces.map((space, i) => `<button type="button" role="menuitemradio" aria-checked="${i === active}" data-ws="${i}"><span class="check">${i === active ? '✓' : ''}</span>${i + 1}</button>`).join('')}<hr><button type="button" role="menuitem"><span class="check"></span>Settings…<kbd>⌘,</kbd></button><hr><button type="button" role="menuitem"><span class="check"></span>Quit Defi<kbd>⌘Q</kbd></button>`;
  }
  function closeMenu() {
    hideSheet(true);
    defiMenu.hidden = true;
    defiButton.classList.remove('open');
  }
  defiButton.addEventListener('click', event => {
    event.stopPropagation();
    if (!defiMenu.hidden) return closeMenu();
    hideSheet(true);
    fillMenu();
    defiMenu.hidden = false;
    defiButton.classList.add('open');
  });
  defiMenu.addEventListener('click', event => {
    event.stopPropagation();
    const item = event.target.closest('button');
    if (!item) return;
    if (item.dataset.ws) {
      if (messy) launch({ quick: true });
      active = Number(item.dataset.ws);
      overview = false;
      onCommand(null, `workspace ${active + 1}`);
      render();
    }
    closeMenu();
  });

  // The Dock activates the app's window: Defi follows it to its workspace and scrolls it into view.
  root.querySelectorAll('.dock-item').forEach(item => item.addEventListener('click', event => {
    event.stopPropagation();
    closeMenu();
    const app = item.dataset.app;
    const win = [...allWins(spaces[active]), ...outsideWins()].find(w => w.app === app) ?? spaces.flatMap(allWins).find(w => w.app === app);
    item.classList.remove('bounce');
    void item.offsetWidth;
    item.classList.add('bounce');
    if (!win) return;
    if (messy) launch({ quick: true });
    focusWin(win);
    overview = false;
    onCommand(null, `activate ${APPS[app].name}`);
    render();
  }));

  screen.addEventListener('click', () => {
    closeMenu();
    hideSheet(true);
    if (!overview) return;
    overview = false;
    render();
  });

  // Holding Control-Option alone for 600 ms shows the shortcuts, like Defi's cheatsheet.
  // Its toggle shortcut pins it open until the next command or Escape.
  let sheetTimer;
  let pinned = false;
  function hideSheet(force = false) {
    clearTimeout(sheetTimer);
    if (pinned && force !== true) return;
    pinned = false;
    sheet.classList.remove('on');
  }
  function showSheet(pin = false) {
    sheet.innerHTML ||= cheatsheetMarkup(); // Drawn on first use: most visitors never hold the keys.
    sheet.classList.add('on');
    pinned = pin;
  }
  function holdModifier() {
    clearTimeout(sheetTimer);
    sheetTimer = setTimeout(() => { if (!switcher && !pinned) showSheet(); }, 600);
  }

  // Opening Defi from Spotlight: the windows leave the pile for their columns and workspaces.
  let launching = false;
  const spotlight = root.querySelector('.spotlight');
  const typed = root.querySelector('.sp-text');
  function launch({ quick = false, done = () => {} } = {}) {
    if (!messy) return done();
    const tidy = animate => {
      if (!messy) return;
      spotlight.classList.remove('on');
      root.classList.add('defi-running');
      root.classList.toggle('is-tidying', animate);
      messy = false;
      render();
      setTimeout(() => {
        root.classList.remove('is-tidying');
        render();
        done();
      }, animate ? 1300 : 0);
    };
    if (quick) return tidy(false);
    if (launching) return;
    launching = true;
    spotlight.classList.add('on');
    [...'Defi'].forEach((letter, i) => setTimeout(() => { typed.textContent = 'Defi'.slice(0, i + 1); }, 260 + i * 110));
    setTimeout(() => tidy(true), 1250);
  }
  if (!messy) root.classList.add('defi-running');

  const clock = root.querySelector('.mb-clock');
  const tick = () => {
    const now = new Date();
    clock.textContent = `${now.toLocaleDateString('en-US', { weekday: 'short' })} ${now.getDate()} ${now.toLocaleDateString('en-US', { month: 'short' })}  ${now.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' })}`;
  };
  tick();
  const clockTimer = setInterval(() => (root.isConnected ? tick() : clearInterval(clockTimer)), 15000);

  // Trackpad swipes as Defi takes them with scroll_gestures on and the default mod: a swipe that
  // starts with ⌃⌥ held. Its first 16 points pick the axis. Sideways the strip follows the fingers,
  // with a rubber band past its ends; on release the column whose resting place lies nearest the
  // projected stop takes focus, the next one at most. Vertically the workspaces follow, one at most.
  // While the fingers move, one layer slides on the `translate` property, which no transition
  // watches, once per frame; on release Defi's spring carries the fingers' speed into the landing.
  // Browsers report no finger lift: the strip follows every event one to one, momentum included,
  // as a native scroll does, and hands over to the spring once the motion has died down or stops.
  let pan = null;
  let glide = null;
  let panTimer = 0;
  let panFrame = 0;
  const PROJECTION = -1 / (1000 * Math.log(0.997)); // seconds of release speed a flick carries, as Niri
  const rubberBand = (value, low, high, dimension) => {
    const resist = over => (1 - 1 / ((over * 0.55) / dimension + 1)) * dimension;
    return value < low ? low - resist(low - value) : value > high ? high + resist(value - high) : value;
  };
  // Each column's resting scroll, as key presses stepping to it from the view before the swipe.
  function columnRests(space, rest) {
    const frames = layout(space);
    if (!frames.length) return [{ column: space.focus, scroll: rest }]; // the empty workspace only rubber-bands
    const rests = [{ column: space.focus, scroll: reveal(frames[space.focus], rest) }];
    for (const step of [-1, 1]) {
      let scroll = step < 0 ? rest : rests[0].scroll;
      for (let i = space.focus + step; frames[i]; i += step) rests.push({ column: i, scroll: (scroll = reveal(frames[i], scroll)) });
    }
    return rests.sort((a, b) => a.column - b.column);
  }
  // How far the shown strip (x) or workspace stack (y) sits past its laid-out place, in desk points.
  const shift = (axis, value) => {
    if (axis === 'x') rowFor(spaces[active]).style.translate = value ? `${-value}px 0` : '';
    else track.style.translate = value ? `0 ${-value}px` : '';
  };
  // Changes the layout under a shifted layer without visible motion: no transition sees it.
  function commit(change, axis, value) {
    root.classList.add('is-panning');
    change();
    render();
    shift(axis, value);
    void root.offsetWidth;
    root.classList.remove('is-panning');
  }
  const panShift = () => (pan.axis === 'x'
    ? rubberBand(pan.rest + pan.travel, pan.low, pan.high, W) - pan.rest
    : rubberBand(pan.travel, pan.low, pan.high, H));
  function stopSwipe() {
    if (glide) cancelAnimationFrame(glide.frame);
    cancelAnimationFrame(panFrame);
    clearTimeout(panTimer);
    glide = pan = null;
    panFrame = 0;
    track.style.translate = '';
    rows.forEach(row => { row.style.translate = ''; });
  }
  function drawPan() {
    panFrame = 0;
    if (pan && !pan.lifted) shift(pan.axis, panShift());
  }
  // Defi's critically damped spring, started at the fingers' speed: x(t) = (x0 + (v0 + ωx0)t)e^(−ωt).
  function startGlide(axis, from, velocity) {
    if (reducedMotion.matches || Math.abs(from) < 0.5) return shift(axis, 0);
    const begin = performance.now() - 8; // the hand-over lands mid-frame
    const step = now => {
      const t = Math.max(0, now - begin) / 1000;
      const value = (from + (velocity + OMEGA * from) * t) * Math.exp(-OMEGA * t);
      if (t > SPRING_S) { glide = null; return shift(axis, 0); }
      glide.value = value;
      shift(axis, value);
      glide.frame = requestAnimationFrame(step);
    };
    glide = { axis, value: from, frame: requestAnimationFrame(step) };
  }
  // Travel per second over the events between `from` and `to` ms before the latest one.
  function speedOver(from, to) {
    const end = pan.history.at(-1).t;
    const span = pan.history.filter(h => h.t <= end - from && h.t >= end - to);
    const dt = span.length > 1 ? span.at(-1).t - span[0].t : 0;
    return dt > 0 ? ((span.at(-1).travel - span[0].travel) / dt) * 1000 : 0;
  }
  const panVelocity = () => {
    const inBounds = pan.axis === 'x' ? pan.rest + pan.travel >= pan.low && pan.rest + pan.travel <= pan.high : pan.travel >= pan.low && pan.travel <= pan.high;
    return inBounds ? Math.max(-10000, Math.min(10000, speedOver(0, 50))) : 0;
  };
  // Where a release now would land: the column (x) or workspace step (y).
  function landing(velocity) {
    const shown = panShift();
    const projected = pan.travel + velocity * PROJECTION;
    if (pan.axis === 'y') {
      const step = Math.max(-1, Math.min(1, Math.round(projected / H)));
      const moved = Math.max(0, Math.min(spaces.length - 1, active + step)) - active;
      return { moved, shown };
    }
    const current = pan.rest + shown;
    const target = pan.rest + projected;
    const forward = target >= current;
    const ends = pan.rests.map(r => r.scroll).sort((a, b) => a - b);
    const limit = forward ? ends.find(e => e > current + 1e-6) ?? ends.at(-1) : ends.findLast(e => e < current - 1e-6) ?? ends[0];
    const stop = forward ? Math.min(target, limit) : Math.max(target, limit);
    const distance = r => Math.abs(r.scroll - stop);
    const nearest = Math.min(...pan.rests.map(distance));
    const tied = pan.rests.filter(r => distance(r) - nearest < 1e-6);
    const towards = Math.abs(stop - current) > 1e-6 ? forward : current >= pan.rest;
    const chosen = tied.find(r => r.column === spaces[active].focus) ?? (towards ? tied.at(-1) : tied[0]);
    return { chosen, shown };
  }
  function liftPan(stopped = false) {
    clearTimeout(panTimer);
    cancelAnimationFrame(panFrame);
    panFrame = 0;
    const velocity = stopped ? 0 : panVelocity();
    const land = landing(velocity);
    const space = spaces[active];
    pan.lifted = true;
    pan.tail = pan.history.slice(-3).map(e => e.raw);
    if (pan.axis === 'x') {
      const { chosen, shown } = land;
      const current = pan.rest + shown;
      commit(() => { outside = null; Object.assign(space, { layer: 'tiled', focus: chosen.column, scroll: chosen.scroll }); }, 'x', current - chosen.scroll);
      startGlide('x', current - chosen.scroll, velocity);
      onCommand('Swipe', `focus-column ${chosen.column + 1}`);
    } else {
      const { moved, shown } = land;
      if (moved) commit(() => act(moved > 0 ? 'focus-workspace down' : 'focus-workspace up'), 'y', shown - moved * H);
      startGlide('y', shown - moved * H, velocity);
      onCommand('Swipe', moved ? `workspace ${active + 1}` : 'swipe');
    }
    panTimer = setTimeout(() => { pan = null; }, 150);
  }
  function beginPan(axis) {
    pan.axis = axis;
    if (axis === 'x') {
      pan.rests = columnRests(spaces[active], pan.rest);
      const ends = pan.rests.map(r => r.scroll);
      [pan.low, pan.high] = [Math.min(...ends), Math.max(...ends)];
    } else {
      [pan.low, pan.high] = [Math.max(-H, -active * H), Math.min(H, (spaces.length - 1 - active) * H)];
    }
  }
  root.addEventListener('wheel', event => {
    const raw = Math.hypot(event.deltaX, event.deltaY) * (event.deltaMode ? 16 : 1);
    if (pan?.lifted) {
      // The swipe's momentum dies away unseen; it only ever slows. A step well above the last few, or
      // steps that hold their pace, are the fingers moving on, and take the strip from where it is shown.
      event.preventDefault();
      clearTimeout(panTimer);
      const speedingUp = raw > 3 && raw > Math.max(...pan.tail) * 1.5;
      pan.tail = pan.tail.slice(-2).concat(raw);
      const holding = raw > 2 && pan.tail.length === 3 && pan.tail.every((r, i) => !i || r >= pan.tail[i - 1] * 0.98);
      if (!(speedingUp || holding) || !(event.ctrlKey && event.altKey)) return void (panTimer = setTimeout(() => { pan = null; }, 150));
      pan = null;
    }
    if (!pan) {
      if (!(event.ctrlKey && event.altKey) || overview || drag) return;
      if (messy) launch({ quick: true });
      hideSheet();
      closeMenu();
      pan = { rest: spaces[active].scroll, x: 0, y: 0, axis: null, travel: 0, history: [], lifted: false };
      // Caught mid-landing, the swipe goes on from where the strip is shown.
      if (glide) {
        cancelAnimationFrame(glide.frame);
        pan[glide.axis] = pan.travel = glide.value;
        beginPan(glide.axis);
        glide = null;
      }
      onCommand('Swipe', null);
    }
    event.preventDefault();
    clearTimeout(panTimer);
    const k = (H / root.getBoundingClientRect().height) * (event.deltaMode ? 16 : 1);
    pan.x += event.deltaX * k;
    pan.y += event.deltaY * k;
    if (!pan.axis) {
      if (Math.hypot(pan.x, pan.y) < 16) return void (panTimer = setTimeout(() => { pan = null; onCommand('Swipe', 'cancel'); }, 150));
      beginPan(Math.abs(pan.x) >= Math.abs(pan.y) ? 'x' : 'y');
    }
    pan.travel = pan[pan.axis];
    pan.history.push({ t: event.timeStamp, travel: pan.travel, raw });
    panFrame ||= requestAnimationFrame(drawPan);
    // Lands when the events stop, or once the motion has slowed to a crawl (momentum's long tail).
    const recent = pan.history.filter(e => e.t > event.timeStamp - 80);
    const crawling = event.timeStamp - pan.history[0].t > 200 && recent.reduce((sum, e) => sum + e.raw, 0) < 8;
    // Momentum picks up at the lift speed and fades by steady steps, about a quarter every 40 ms;
    // fingers that brake hard and drive on do not. From there Defi's spring takes over at that speed.
    const v = [0, 40, 80, 120].map(from => Math.abs(speedOver(from, from + 40)));
    const ratios = v.slice(0, 3).map((speed, i) => speed / v[i + 1]);
    const slowing = event.timeStamp - pan.history[0].t > 160 && v[3] > 300 && ratios.every(r => r > 0.6 && r < 0.88)
      && Math.max(...ratios) - Math.min(...ratios) < 0.12;
    if (crawling || slowing) liftPan();
    else panTimer = setTimeout(() => liftPan(true), 100); // fingers at rest: no speed to carry
  }, { passive: false });

  const fit = (width, height) => {
    W = Math.max(MIN_W, (H * width) / height);
    root.style.setProperty('--scale', height / H);
    root.style.setProperty('--screen-w', `${W}px`);
    root.style.setProperty('--ov-edge', `${overviewEdge()}px`);
  };
  fit(size.width, size.height);
  render();
  new ResizeObserver(([entry]) => {
    fit(entry.contentRect.width, entry.contentRect.height);
    render();
  }).observe(root);
  const syncMotion = () => root.classList.toggle('no-anim', reducedMotion.matches);
  reducedMotion.addEventListener('change', syncMotion);
  syncMotion();
  // A phone's Dock is too small to tap; the keypad under the desk does its work.
  root.querySelector('.dock').inert = matchMedia('(hover:none) and (max-width:600px)').matches;
  return { press, pressInOverview, holdModifier, hideSheet, release, cancelSwitcher: closeSwitcher, launch,
    state: () => { const space = spaces[active], floating = space.layer === 'floating' && space.floats.length > 0, column = outside === 'pin' ? pin.column : floating ? null : space.cols[space.focus], shape = c => [c.w, c.focus, c.tabbed, c.wins.map(w => w.title)]; return { overview, all: JSON.stringify([active, overview, spaces.map(s => [s.focus, s.layer, s.floatFocus, s.scroll, s.cols.map(shape), s.floats.map(f => f.frame)]), pin && [pin.side, shape(pin.column)], scratch, outside]), pinned: !!pin, shown: scratch.shown, floating, tabbed: !!column?.tabbed, stacked: column?.wins.length > 1, width: column?.w }; } };
}
