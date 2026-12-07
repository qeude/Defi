import './style.css';
import { mountHeroTitle } from './hero-title.js';
import { mountDesk, windowMarkup, appIcon, cheatsheetMarkup, DEMO } from './desk.js';

const app = document.querySelector('#app');
const media = filename => `${import.meta.env.BASE_URL}media/${filename}`;
const repo = 'https://github.com/qeude/Defi';
const command = 'brew install --cask qeude/tap/defi';
const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
const icon = (size = 28) => `<img class="brand-icon" src="${media('defi-icon.png')}" alt="" width="${size}" height="${size}">`;
const githubIcon = `<svg aria-hidden="true" width="16" height="16" viewBox="0 0 16 16" fill="currentColor"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82a7.65 7.65 0 0 1 4 0c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8Z"/></svg>`;
const copyIcon = `<svg aria-hidden="true" width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>`;
const arrow = '<span aria-hidden="true">→</span>';
const kbd = keys => keys.map(key => `<kbd>${key}</kbd>`).join('');

const curlCommand = 'curl -fsSL https://raw.githubusercontent.com/qeude/Defi/main/script/install.sh | sh';
const chevron = `<svg aria-hidden="true" width="12" height="12" viewBox="0 0 12 12" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="m2.5 4.5 3.5 3.5 3.5-3.5"/></svg>`;
const installMenu = `<details class="install-more"><summary aria-label="Other ways to install" title="Other ways to install">${chevron}</summary><div class="install-menu"><p><b>With curl</b></p><button type="button" class="copy-line" data-copy="${curlCommand}" title="Copy the curl command"><code>${curlCommand}</code>${copyIcon}<span class="visually-hidden" role="status"></span></button><p><b>With the DMG.</b> Download it from the <a href="${repo}/releases/latest">latest release</a> and drag Defi to Applications. macOS blocks its first launch: open Defi, close the warning, click Open Anyway in System Settings › Privacy &amp; Security, and confirm.</p><p class="note">Defi is self-signed and not notarized, so only install it if you trust this source.</p></div></details>`;
const installButton = () => `<div class="install"><button type="button" class="install-button" data-copy title="Copy the Homebrew command"><code>${command}</code>${copyIcon}<span class="visually-hidden" role="status"></span></button>${installMenu}</div>`;

function recording(clip, poster, description) {
  return `<video muted loop playsinline preload="none" data-autoplay poster="${media(poster)}" aria-label="${description}" width="1920" height="1080"><source src="${media(clip)}" type="video/mp4"></video>`;
}

const keypad = [
  ['ArrowLeft', '←', 'Left'], ['ArrowRight', '→', 'Right'], ['KeyI', 'I', 'Workspace up'], ['KeyU', 'U', 'Workspace down'],
  ['Minus', '−', 'Narrower'], ['Equal', '=', 'Wider'], ['KeyO', 'O', 'Overview'], ['KeyF', 'F', 'Maximize'],
];

const faq = [
  ['Is Defi free?', 'Yes. Defi is free and open source under the MIT license. There is no account and nothing to buy.'],
  ['How do I start?', `Run <code>${command}</code>, then open Defi from Applications. Allow Accessibility when macOS asks, then Screen Recording for window pictures and animations. Defi works with built-in defaults.`],
  ['Which Macs does Defi support?', 'Apple Silicon Macs running macOS 15.4 or newer. Defi does not support Intel Macs.'],
  ['Does it control macOS Spaces?', 'No. Defi manages its own virtual workspaces and leaves native Spaces alone. Clicks, the Dock and Command-Tab still work.'],
  ['Which permissions does it need, and why?', `<span class="perm"><b>Accessibility</b> (required). It is the public macOS interface for reading, moving, resizing and focusing other apps' windows. Defi uses it to place every window in its column, focus the one you choose and park other workspaces off screen. Defi asks on first launch and starts as soon as you allow it in System Settings › Privacy & Security.</span><span class="perm"><b>Screen Recording</b> (optional). Many apps apply a move late, so moving real windows frame by frame stutters. Defi animates pictures of your windows instead and moves each real window once underneath; Overview shows the same pictures. Without it, windows move at once and Overview shows cards without pictures.</span><span class="perm"><b>Your data.</b> The pictures stay in memory on your Mac, never on disk. Defi has no network code, no analytics and no account. <code>defi uninstall --purge</code> removes the app, its data and its permissions.</span>`],
  ['Does it support several monitors?', 'Yes. Each monitor keeps its own workspaces, active workspace and layout. Switching on one leaves the others as they are.'],
  ['Can I change the shortcuts?', `Yes. Defi's Settings window changes shortcuts, gaps, column widths and app rules. The same options live in a TOML file; see the <a href="${repo}/blob/main/CONFIGURATION.md">configuration reference</a>. The <code>defi</code> command runs the same actions from scripts, the <a href="https://www.raycast.com/qeude/defi">Raycast extension</a> searches windows, workspaces and commands, and SketchyBar can show your workspaces.`],
  ['Is it ready for everyday use?', `Defi is in beta, self-signed and not notarized. Behavior and configuration may change before 1.0, and the release notes list every configuration change. Read <a href="${repo}#get-started">Get started</a> before installing.`],
];


// The closing light: Defi's columns (equal heights, preset widths, 8 px gaps), one focused, scrolling past in a loop.
const lightColumns = [0.5, 0.33, 0.8, 0.5, 0.66, 0.33, 0.66, 0.5, 0.33, 0.66, 0.5, 0.8].map((w, i) => `<i class="${i === 2 ? 'on' : ''}" style="width:${Math.round(w * 420)}px"></i>`).join('');

// A window in the feature illustrations: title bar, app icon and, when focused, Defi's border.
const miniWin = (app, cls = '') => `<span class="mw ${cls}">${appIcon(app)}</span>`;
// The menu bar over its screen: workspace dots and the columns map (MenuBarColumns.swift), the strip below scrolling with its frame.
// Column widths in screens; the item maps one screen to 18 points. style.css keys its frames to these.
const stripColumns = [0.5, 0.33, 0.8, 0.5, 0.66, 0.33];
const menuBarBars = stripColumns.map((w, i) => `<i class="${i === 1 ? 'stack' : ''}" style="width:calc(${w * 18} * var(--u))"></i>`).join('');
const menuBarStrip = [['notes'], ['ghostty', 'safari'], ['xcode'], ['safari'], ['music'], ['mail']].map((apps, i) => `<span style="width:calc(${stripColumns[i] * 100}cqi - 8px)">${apps.map(app => miniWin(app)).join('')}</span>`).join('');
const menuBarArt = `<div class="ill-bar" aria-hidden="true"><div class="bar-strip"><span class="bar-ws"><b>dev</b><i></i><i></i><i class="empty"></i></span><span class="bar-cols"><span class="bar-bars">${menuBarBars}</span><span class="bar-focus"></span><span class="bar-frame"></span></span><span class="bar-clock">Sat&nbsp;&nbsp;9:41</span></div><div class="bar-screen"><div class="bar-track">${menuBarStrip}<i class="bar-ring"></i></div></div></div>`;
const card = (cls, illustration, title, text) => `<article class="card ${cls}"><div class="card-art">${illustration}</div><div class="card-copy"><h3>${title}</h3><p>${text}</p></div></article>`;

app.querySelector('.hero').insertAdjacentHTML('beforeend', `
    <div class="keypad" role="group" aria-label="Try Defi shortcuts">${keypad.map(([code, glyph, label]) => `<button type="button" data-code="${code}"><span class="visually-hidden">Control-Option </span>${['⌃', '⌥', glyph].map(key => `<kbd aria-hidden="true">${key}</kbd>`).join('')}<span>${label}</span></button>`).join('')}${matchMedia('(hover:none)').matches ? '' : `<span class="keypad-swipe"><span class="visually-hidden">Control-Option and a two-finger trackpad swipe sideways: scroll the strip</span>${['⌃', '⌥'].map(key => `<kbd aria-hidden="true">${key}</kbd>`).join('')}<span aria-hidden="true">+</span><kbd aria-hidden="true">trackpad ← →</kbd><span aria-hidden="true">Scroll</span></span>`}<button type="button" class="keypad-hold"><span class="visually-hidden">Control-Option </span>${['⌃', '⌥'].map(key => `<kbd aria-hidden="true">${key}</kbd>`).join('')}<span>${matchMedia('(hover:none)').matches ? 'All shortcuts' : 'Hold for all shortcuts'}</span></button></div>
    <p class="desk-caption visually-hidden" aria-live="polite"></p>`);

// Copy buttons
app.addEventListener('click', async event => {
  const button = event.target.closest('[data-copy]');
  if (!button) return;
  const status = button.querySelector('[role=status]');
  const text = button.dataset.copy || command;
  try {
    await navigator.clipboard.writeText(text);
    button.dataset.copied = '';
    status.textContent = 'Copied. Paste into Terminal.';
    setTimeout(() => delete button.dataset.copied, 1600);
  } catch {
    status.textContent = `Copy failed. The command is ${text}`;
  }
});

// The install menu closes like a menu: on a click elsewhere or Escape.
const closeInstallMenus = (except) => app.querySelectorAll('.install-more[open]').forEach(menu => { if (!menu.contains(except)) menu.open = false; });
document.addEventListener('click', event => closeInstallMenus(event.target));
document.addEventListener('keydown', event => { if (event.key === 'Escape') closeInstallMenus(); });

// Interactive desk: a short demo plays until the visitor takes over.
const desk = app.querySelector('.desk');
const caption = app.querySelector('.desk-caption');
const keypadButtons = new Map([...app.querySelectorAll('.keypad button[data-code]')].map(button => [button.dataset.code, button]));
const swipeLegend = app.querySelector('.keypad-swipe');
let demoTimer;
let demoStep = 0;
let userDriven = false;
let deskVisible = false;
let deskOnScreen = false;
let deskHovered = false;
const onCommand = (code, command) => {
  // A swipe lights its legend while the fingers move, then lets go like a key; any other command ends it.
  swipeLegend?.classList.toggle('pressed', code === 'Swipe' && command === null);
  if (code === 'Swipe' && (!command || command === 'cancel')) return;
  const button = keypadButtons.get(code);
  if (button) {
    button.classList.add('pressed');
    setTimeout(() => button.classList.remove('pressed'), 450);
  }
  if (command === 'click') return;
  // Screen readers hear the visitor's commands, not the demo's; the keypad shows the press.
  if (userDriven) caption.textContent = command;
};
// The desk opens to the full width as it reaches the top, and the light columns rise, as the page scrolls.
let closing;
let footArt;
const stage = app.querySelector('.desk-stage');
const growing = [desk, stage.querySelector('.desk-bezel')];
const opening = [stage.querySelector('.desk-bezel'), stage.querySelector('.desk-horizon')];
let scrollFrame = 0;
const clamp01 = x => Math.min(1, Math.max(0, x));
const updateScroll = () => {
  scrollFrame = 0;
  // Read all geometry before writing, so a frame never forces a second layout.
  const stageBox = stage.getBoundingClientRect();
  const rise = closing?.getBoundingClientRect();
  const rest = Math.min(1060, stageBox.width - 40) / stageBox.width;
  const eased = reducedMotion.matches ? 0 : 1 - (1 - clamp01(scrollY / Math.max(1, stageBox.top + scrollY - Math.min(innerHeight * 0.1, 90)))) ** 3;
  const grow = (rest + (1 - rest) * eased).toFixed(4);
  const open = (1 - eased).toFixed(4);
  for (const element of growing) element.style.setProperty('--grow', grow);
  for (const element of opening) element.style.setProperty('--open', open);
  // Square the corners once the desk is about 96% wide, not at the very end of the scroll.
  desk.classList.toggle('is-open', eased > 0.85);
  if (controller && eased > 0.17 && !introDone) startIntro();
  if (rise) footArt.firstElementChild.style.setProperty('--rise', reducedMotion.matches ? 1 : clamp01((innerHeight - rise.top) / rise.height).toFixed(4));
};
addEventListener('scroll', () => { scrollFrame ||= requestAnimationFrame(updateScroll); }, { passive: true });
addEventListener('resize', updateScroll);

// A visitor coming back or following a link to a section gets the whole page before load, so the browser lands in the right place.
const direct = location.hash || performance.getEntriesByType('navigation')[0]?.type !== 'navigate';
let introDone = false;
let introTimer;
let controller;
// The empty desk's box is cheap to lay out. Mounting inside the browser's layout step, sized from it, costs one full layout instead of two.
const deskBox = direct ? desk.getBoundingClientRect() : await new Promise(resolve => {
  const observer = new ResizeObserver(([entry]) => { observer.disconnect(); resolve(entry.contentRect); });
  observer.observe(desk);
  // A hidden tab has no layout step.
  setTimeout(() => { observer.disconnect(); resolve(desk.getBoundingClientRect()); }, 200);
});
updateScroll();
controller = mountDesk(desk, { reducedMotion, onCommand, size: deskBox });
new ResizeObserver(updateScroll).observe(stage);
const touchOnly = matchMedia('(hover:none)').matches;
desk.insertAdjacentHTML('beforeend', `<p class="desk-invite" aria-hidden="true">${touchOnly ? 'Go on, tap a key below' : `<span class="desk-invite-line">Go on, press <span class="desk-invite-keys">${kbd(['⌃', '⌥', '→'])}</span></span><small>Right</small>`}</p>`);
const invite = desk.querySelector('.desk-invite');
let demoPress;
let demoRelease;
// The demo plays its shortcuts on the invitation's keys: the modifiers go down and stay, then the key lands and the desk moves.
const demoKeys = new Map([...keypad.map(([code, glyph, label]) => [code, [glyph, label]]), ['Semicolon', [';', 'Join left column']], ['KeyK', ['K', 'Window up']], ['KeyJ', ['J', 'Window down']], ['Period', ['.', 'Unjoin']], ['Home', ['↖', 'First column']]]);
const playDemoKey = code => {
  const key = invite.querySelector('kbd:last-child');
  if (key) {
    [key.textContent, invite.querySelector('small').textContent] = demoKeys.get(code);
    invite.classList.add('held');
  }
  demoPress = setTimeout(() => {
    controller.press(code);
    invite.classList.add('press');
    demoRelease = setTimeout(() => invite.classList.remove('held', 'press'), 350);
  }, 450);
};
const clearDemo = () => {
  clearInterval(demoTimer);
  clearTimeout(demoPress);
  clearTimeout(demoRelease);
  invite.classList.remove('held', 'press');
};
const stopDemo = () => {
  invite.classList.add('gone');
  introDone = true;
  userDriven = true;
  clearDemo();
};
// The desk opens on an ordinary crowded desktop; Defi starts from Spotlight when the visitor scrolls or after a moment.
const startIntro = () => {
  clearTimeout(introTimer);
  controller.launch({ done: () => setTimeout(() => { introDone = true; syncDemo(); }, 600) });
};
const syncDemo = () => {
  clearDemo();
  if (deskVisible && !introDone) introTimer ||= setTimeout(startIntro, 1600);
  if (!introDone || userDriven || reducedMotion.matches || !deskVisible || document.hidden) return;
  demoTimer = setInterval(() => playDemoKey(DEMO[demoStep++ % DEMO.length]), 1500);
};
new IntersectionObserver(([entry]) => {
  deskVisible = entry.intersectionRatio >= 0.2;
  deskOnScreen = entry.isIntersecting;
  syncDemo();
}, { threshold: [0, 0.2] }).observe(desk);
document.addEventListener('visibilitychange', syncDemo);
reducedMotion.addEventListener('change', syncDemo);

desk.addEventListener('pointerenter', () => { deskHovered = true; });
desk.addEventListener('pointerleave', () => { deskHovered = false; });
desk.addEventListener('pointerdown', stopDemo);
desk.addEventListener('wheel', event => { if (event.ctrlKey && event.altKey) stopDemo(); }, { passive: true });
// Capture: Dock and menu handlers stop propagation, and keyboard activation sends no pointerdown.
desk.addEventListener('click', () => {
  stopDemo();
  // Tidied on click, not pointerdown, so a click on a window in the pile still lands on it.
  controller.launch({ quick: true });
}, true);
keypadButtons.forEach((button, code) => button.addEventListener('click', () => {
  stopDemo();
  controller.press(code);
}));
const showSheet = () => {
  stopDemo();
  controller.launch({ quick: true });
  controller.holdModifier();
};
const holdButton = app.querySelector('.keypad-hold');
if (!touchOnly) {
  holdButton.addEventListener('pointerdown', showSheet);
  ['pointerup', 'pointerleave'].forEach(type => holdButton.addEventListener(type, controller.hideSheet));
}
holdButton.addEventListener('blur', controller.hideSheet);
// Touch and keyboard cannot hold a button, so for them it opens and closes.
holdButton.addEventListener('click', event => {
  if (!touchOnly && event.detail) return;
  if (desk.querySelector('.cheatsheet').classList.contains('on')) controller.hideSheet(true);
  else showSheet();
});
// Every shortcut works while the preview is on screen, no click needed; plain keys only act inside the Overview.
const modifierKeys = ['Control', 'Alt'];
document.addEventListener('keydown', event => {
  // Command only counts on top of Control-Option, Defi's move layer; alone it stays the browser's.
  if ((event.metaKey && !(event.ctrlKey && event.altKey)) || event.target.closest('input, textarea, select')) return;
  // Any sliver of the desk counts: the invitation at its top shows long before a fifth of it does.
  const engaged = deskOnScreen || document.activeElement === desk || deskHovered;
  const mod = event.ctrlKey && event.altKey;
  if (modifierKeys.includes(event.key)) {
    if (mod && engaged && !event.repeat) {
      showSheet();
    }
    return;
  }
  // The hold entry's own Return and Space toggle the sheet in its click handler.
  if (!(event.target.closest('.keypad-hold') && ['Enter', ' '].includes(event.key))) controller.hideSheet();
  if (event.ctrlKey !== event.altKey) return;
  if (!engaged) return;
  // Before the visitor takes over, plain keys still scroll; Return still activates a focused link or button.
  if (!mod && (!userDriven || (['Enter', ' '].includes(event.key) && event.target.closest('a, button, summary')))) return;
  const handled = mod ? controller.press(event.code, event.shiftKey, event.metaKey) : controller.pressInOverview(event.code);
  if (handled) {
    event.preventDefault();
    stopDemo();
  } else if (!mod && event.key === 'Escape') desk.blur();
});
document.addEventListener('keyup', event => {
  if (!modifierKeys.includes(event.key)) return;
  controller.hideSheet();
  controller.release();
});
addEventListener('blur', () => {
  controller.hideSheet();
  controller.cancelSwitcher();
});

// Below the first screen arrives after the desk has painted, so its layout never joins the desk's in one long task.
// The timer covers hidden tabs and crawlers, where frames may never come.
const nextFrame = () => (direct ? Promise.resolve() : new Promise(resolve => {
  requestAnimationFrame(() => setTimeout(resolve));
  setTimeout(resolve, 100);
}));
const main = app.querySelector('main');
for (const section of [
  `<section class="features" id="features" aria-labelledby="features-title">
    <h2 id="features-title">What Defi does</h2>
    <p class="section-lede left">A tiling window manager built around one idea from Niri: columns that scroll, on the Mac you already use.</p>
    <div class="bento">
      ${card('b-hero card-video', recording('feature-overview.mp4', 'feature-overview.jpg', 'Defi Overview browsing workspace rows and their windows'), 'Every window at a glance', 'Zoom out to every workspace, with live pictures of your windows. Type to filter them by title or app, click one to go there, or drag it to another workspace.')}
      ${card('b-side', `<div class="ill-native"><div class="cmdtab">${['safari', 'ghostty', 'xcode', 'messages', 'music'].map((a, i) => `<span class="${i === 2 ? 'on' : ''}">${appIcon(a)}${i === 2 ? '<em>Xcode</em>' : ''}</span>`).join('')}</div><p>${kbd(['⌘'])}<span>+</span>${kbd(['⇥'])}</p></div>`, 'Still a Mac', 'Clicks, the Dock and Command-Tab take you to the right workspace. Full-screen apps keep their place in the strip.')}
      ${card('b-split', `<div class="hz-light" aria-hidden="true">${[0.33, 0.5, 0.8, 0.5, 0.33].map((w, i) => `<i class="${i === 2 ? 'on' : ''}" style="flex:${w}"></i>`).join('')}</div><p class="ill-hz" aria-label="120 Hz"><b aria-hidden="true">120</b><span>Hz</span></p>`, 'Fast as your keys', 'Animations at up to 120&nbsp;Hz. Commands never wait for a slow app.')}
      ${card('b-5 b-rules', `<img class="ill-shot" src="${media('feature-app-rules.webp')}" alt="Defi's Settings listing application rules, such as Xcode on the dev workspace" width="1000" height="384" loading="lazy">`, 'Every app in its place', 'Rules send an app to its named workspace, keep it floating or set its width when its window opens.')}
      ${card('b-7', menuBarArt, 'Your strip in the menu bar', 'Every workspace of every display, one click away. Turn on the columns item for a map of the strip.')}
      ${card('b-7', `<div class="ill-monitors"><div class="mini mon">${miniWin('safari', 'on')}${miniWin('ghostty')}${miniWin('notes')}</div><div class="mini mon small">${miniWin('music', 'on')}${miniWin('mail')}</div></div>`, 'One layout per monitor', 'Each display keeps its own workspaces, focus and scroll, with an empty workspace always ready.')}
      ${card('b-5', `<div class="ill-swipe" aria-hidden="true"><div class="swipe-view"><div class="swipe-track">${['finder', 'notes', 'safari', 'ghostty', 'xcode', 'music', 'mail', 'messages', 'safari'].map(a => miniWin(a)).join('')}</div></div><div class="trackpad"><i></i><i></i></div></div>`, 'Swipe the strip', 'Turn on trackpad swipes and slide along your columns with your fingers, or swipe up to the Overview.')}
    </div>
  </section>`,
  `<section class="shortcuts" id="shortcuts" aria-labelledby="shortcuts-title">
    <h2 id="shortcuts-title">Hold <span class="key-pair"><kbd class="key-option" aria-label="Control"><small>⌃</small><span>control</span></kbd><kbd class="key-option" aria-label="Option"><small>⌥</small><span>option</span></kbd></span></h2><div><p class="section-lede left">Forget a shortcut? Hold Control and Option for a moment and Defi shows them all on the screen you are using. Release them and they are gone.</p><a class="text-link" href="${repo}/blob/main/CONFIGURATION.md">Change them in Settings or the config ${arrow}</a></div>
    <div class="sheet-shot" aria-hidden="true"></div>
  </section>`,
  `<section class="faq" id="faq" aria-labelledby="faq-title">
    <div><h2 id="faq-title">Questions</h2><p class="section-lede left">Short answers about compatibility, permissions and the beta.</p><a class="text-link" href="${repo}#troubleshooting">Troubleshooting notes ${arrow}</a></div>
    <div class="faq-list">${faq.map(([q, a]) => `<details><summary>${q}<i aria-hidden="true"></i></summary><p>${a}</p></details>`).join('')}</div>
  </section>`,
  `<section class="cta" id="install" aria-labelledby="cta-title">
    ${icon(72)}
    <h2 id="cta-title">Try Defi on your Mac.</h2>
    <p class="section-lede">Paste the command into Terminal, then open Defi from Applications.</p>
    <div class="actions">${installButton()}<a class="pill pill-dark pill-lg" href="${repo}">${githubIcon}<span>Star on GitHub</span></a></div>
  </section>`,
]) {
  await nextFrame();
  main.insertAdjacentHTML('beforeend', section);
}
await nextFrame();
app.insertAdjacentHTML('beforeend', `<div class="closing">
<div class="foot-art" aria-hidden="true"><div class="fl-track">${lightColumns}${lightColumns}</div></div>
<footer class="footer"><a class="wordmark" href="#top">${icon(22)}<span>Defi</span></a><p>Beta · <a href="${repo}/blob/main/LICENSE">MIT</a> · Inspired by <a href="https://github.com/YaLTeR/niri">Niri</a></p><a href="${repo}">GitHub</a></footer>
</div>`);
closing = app.querySelector('.closing');
footArt = closing.querySelector('.foot-art');
const sheetShot = app.querySelector('.sheet-shot');
new ResizeObserver(([entry]) => entry.target.style.setProperty('--scale', entry.contentRect.width / 1440)).observe(sheetShot);
const sheetDraw = new IntersectionObserver(([entry]) => {
  if (!entry.isIntersecting) return;
  sheetDraw.disconnect();
  sheetShot.innerHTML = `<div class="sheet-screen"><div class="win" style="left:8px;width:944px">${windowMarkup({ app: 'safari', title: 'GitHub — qeude/Defi' })}</div><div class="win" style="left:960px;width:472px">${windowMarkup({ app: 'ghostty', title: '~' })}</div><div class="cheatsheet on">${cheatsheetMarkup()}</div></div>`;
}, { rootMargin: '100%' });
sheetDraw.observe(sheetShot);
// After the browser's own layout of the new sections, so reading geometry forces none.
new ResizeObserver(updateScroll).observe(closing);

// The page's own rubber band: pulled past an end, the content moves away and the glow behind it stretches to fill the
// gap, where the native one would show flat background. style.css turns the native one off.
const footer = closing.querySelector('.footer');
const heroBg = app.querySelector('.hero-bg');
let stretch = 0;
let settleTimer = 0;
let settleFrame = 0;
let pullClock = 0;
const applyPull = () => {
  const pull = 180 * (1 - 1 / (1 + Math.abs(stretch) * 0.55 / 180));
  const y = Math.sign(stretch) * pull;
  main.style.translate = y ? `0 ${y}px` : '';
  footer.style.translate = stretch < 0 ? `0 ${y}px` : '';
  footArt.style.scale = stretch < 0 ? `1 ${1 + pull / footArt.offsetHeight}` : '';
  heroBg.style.translate = stretch > 0 ? `0 ${-y}px` : '';
  heroBg.style.scale = stretch > 0 ? `1 ${1 + pull / heroBg.offsetHeight}` : '';
};
const settlePull = time => {
  const elapsed = time - pullClock;
  pullClock = time;
  stretch *= Math.exp(-(elapsed || 16) / 110);
  if (Math.abs(stretch) < 1) stretch = 0;
  applyPull();
  settleFrame = stretch ? requestAnimationFrame(settlePull) : 0;
};
addEventListener('wheel', event => {
  if (reducedMotion.matches || event.ctrlKey || event.defaultPrevented || Math.abs(event.deltaX) > Math.abs(event.deltaY)) return;
  const delta = event.deltaY * (event.deltaMode ? 16 : 1);
  const atTop = scrollY <= 0;
  const atBottom = scrollY >= document.documentElement.scrollHeight - innerHeight - 1;
  // Positive stretch is a pull past the top, negative past the bottom; turning back lets the page scroll and settles.
  const pulling = (delta < 0 && atTop) || (delta > 0 && atBottom);
  if (!pulling && (!stretch || settleFrame)) return;
  cancelAnimationFrame(settleFrame);
  settleFrame = 0;
  clearTimeout(settleTimer);
  if (pulling) { stretch -= delta; applyPull(); }
  settleTimer = setTimeout(() => { pullClock = performance.now(); settleFrame = requestAnimationFrame(settlePull); }, pulling ? 90 : 0);
}, { passive: true });

// Feature clips play while on screen in a visible tab; reduced motion shows controls instead.
const videos = [...app.querySelectorAll('video')];
const onScreen = new Set();
const syncVideo = video => {
  video.controls = reducedMotion.matches;
  if (!onScreen.has(video) || document.hidden || reducedMotion.matches || video.dataset.userPaused) video.pause();
  else video.play().catch(() => {});
};
const videoObserver = new IntersectionObserver(entries => entries.forEach(({ target, isIntersecting }) => {
  if (isIntersecting) onScreen.add(target);
  else onScreen.delete(target);
  syncVideo(target);
}));
videos.forEach(video => videoObserver.observe(video));
// A click or tap pauses or resumes a clip, and the pause sticks; native controls handle this under reduced motion.
videos.forEach(video => video.addEventListener('click', () => {
  if (video.controls) return;
  if (video.paused) delete video.dataset.userPaused;
  else video.dataset.userPaused = 'true';
  syncVideo(video);
}));
document.addEventListener('visibilitychange', () => videos.forEach(syncVideo));
reducedMotion.addEventListener('change', () => videos.forEach(syncVideo));

// The speed card snaps from 0 to 120 Hz: the count races up and brakes on an exponential curve while the number
// rises into place from a blur; Hz settles in just after. It plays once, when the card comes into view.
const hz = app.querySelector('.ill-hz');
const [hzValue, hzUnit] = hz.children;
const settle = 'cubic-bezier(.16,1,.3,1)';
const countHz = () => {
  const start = performance.now();
  const step = now => {
    const t = Math.min(1, (now - start) / 600);
    hzValue.textContent = Math.round(120 * (1 - 2 ** (-10 * t)) / (1 - 2 ** -10));
    if (t < 1) requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
  hzValue.animate([{ filter: 'blur(10px)', transform: 'translateY(.12em)', opacity: 0 }, { filter: 'blur(0)', transform: 'none', opacity: 1 }], { duration: 700, easing: settle });
  hzUnit.animate([{ transform: 'translateY(-.3em)', opacity: 0 }, { transform: 'none', opacity: 1 }], { duration: 500, delay: 380, easing: settle, fill: 'backwards' });
  // Defi's columns, as the footer's light, rise behind the number in a quick stagger, the focused one in the middle first.
  hz.parentElement.querySelectorAll('.hz-light i').forEach((column, i) => column.animate([{ transform: 'scaleY(0)', opacity: 0 }, { transform: 'none', opacity: 1 }], { duration: 650, delay: Math.abs(i - 2) * 60, easing: settle, fill: 'backwards' }));
};
if (!reducedMotion.matches) {
  hzValue.textContent = '0';
  new IntersectionObserver(([entry], observer) => {
    if (!entry.isIntersecting) return;
    observer.disconnect();
    setTimeout(countHz, 150);
  }, { threshold: 0.6 }).observe(hz);
}

// Reveal on scroll.
const setUpReveal = () => {
  const reveal = new IntersectionObserver(entries => entries.forEach(entry => {
    if (!entry.isIntersecting) return;
    entry.target.classList.add('in');
    reveal.unobserve(entry.target);
  }), { threshold: 0.12 });
  app.querySelectorAll('.card, .shortcuts, .faq, .cta, .features > h2').forEach(element => {
    element.classList.add('reveal');
    reveal.observe(element);
  });
};
if (!reducedMotion.matches) {
  // After load when the browser is restoring a position: the reveal's offset would move the place it restores to.
  if (direct) addEventListener('load', () => setTimeout(setUpReveal));
  else setUpReveal();
}

// The title's reveal waits for the work above, which would otherwise block it and show every word at once.
await nextFrame();
mountHeroTitle(app.querySelector('.hero'), reducedMotion);
document.documentElement.classList.remove('hold-title');
