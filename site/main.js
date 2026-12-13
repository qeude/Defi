import './style.css';
import { mountDesk, appIcon, windowMarkup } from './desk.js';

const repo = 'https://github.com/qeude/Defi';
const release = `${repo}/releases/latest`;
const brew = 'brew install --cask qeude/tap/defi';
const anim = !navigator.webdriver && !matchMedia('(prefers-reduced-motion: reduce)').matches;
const kbd = keys => keys.map(k => `<kbd>${k}</kbd>`).join('');
const apple = '<svg aria-hidden="true" width="15" height="18" viewBox="0 0 814 1000" fill="currentColor"><path d="M788 341c-6 4-108 62-108 190 0 149 131 201 135 203-1 3-21 72-69 142-43 62-88 123-156 123s-85-39-163-39c-76 0-103 41-166 41s-106-57-156-127C47 790 0 663 0 541c0-194 126-297 250-297 66 0 121 43 162 43 40 0 102-46 177-46 29 0 131 3 199 100zM554 160c31-37 53-88 53-139 0-7-1-14-2-20-50 2-110 34-146 76-28 32-55 83-55 135 0 8 1 16 2 18 3 1 8 1 13 1 45 0 102-30 135-71z"/></svg>';

// Mounts the real desk; the visitor takes it over with a touch or a Control-Option shortcut.
function desk(root, { onYours }) {
  const controller = mountDesk(root, { reducedMotion: matchMedia('(prefers-reduced-motion: reduce)'), onCommand: code => code === 'Swipe' && onYours(), size: root.getBoundingClientRect() });
  root.insertAdjacentHTML('beforeend', '<i class="desk-veil" aria-hidden="true"></i>');
  let onScreen = true;
  setTimeout(() => controller.launch({ quick: !anim }), anim ? 900 : 0);
  new IntersectionObserver(([entry]) => { onScreen = entry.isIntersecting; }, { threshold: .25 }).observe(root);
  root.addEventListener('pointerdown', onYours);
  document.addEventListener('keydown', ev => {
    if (!onScreen) return;
    if (!(ev.ctrlKey && ev.altKey)) {
      // Once the visitor has the desk, plain arrows, Return and Escape drive its Overview and pinned cheatsheet.
      if (yours && !ev.target.closest('a, button, summary') && controller.pressInOverview(ev.code)) ev.preventDefault();
      return;
    }
    if (ev.key === 'Control' || ev.key === 'Alt') { if (!ev.repeat) controller.holdModifier(); return; }
    onYours();
    controller.hideSheet();
    if (controller.press(ev.code, ev.shiftKey, ev.metaKey)) ev.preventDefault();
  });
  document.addEventListener('keyup', ev => {
    if (!['Control', 'Alt'].includes(ev.key)) return;
    controller.hideSheet();
    controller.release();
  });
  return { controller };
}

function copyButtons(root = document) {
  root.querySelectorAll('[data-copy]').forEach(btn => btn.addEventListener('click', async () => {
    const label = btn.querySelector('.copy-label') || btn;
    const was = label.textContent;
    try { await navigator.clipboard.writeText(btn.dataset.copy); label.textContent = 'Copied'; } catch { label.textContent = 'Select it'; }
    setTimeout(() => { label.textContent = was; }, 1600);
  }));
}

// The landing page: the real desk driven by feature tabs, a bento grid of features, the FAQ and the closing.
const $ = s => document.querySelector(s);
const chord = s => kbd([...s]);
document.querySelectorAll('[data-k]').forEach(el => { el.innerHTML = chord(el.dataset.k); });
document.querySelectorAll('[data-actions]').forEach(el => {
  el.innerHTML = `<a class="w-btn" href="${release}">${apple}<span>Download for Mac</span></a><button type="button" class="w-btn soft w-copy" data-copy="${brew}"><code>${brew}</code><span class="copy-label">Copy</span></button>`;
});
document.querySelector('[data-gh]').insertAdjacentHTML('afterbegin', '<svg aria-hidden="true" width="18" height="18" viewBox="0 0 16 16" fill="currentColor"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82a7.65 7.65 0 0 1 4 0c1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.01 8.01 0 0 0 16 8c0-4.42-3.58-8-8-8Z"/></svg>');
copyButtons();

// 1. The real desk. The feature tabs under it drive it until the visitor takes over.
const hero = desk($('.w-hero .desk'), { onYours: () => yieldDesk() });

// Swipe: real windows on a strip; each swipe moves one column with Defi's spring, and the fingers move with it.
const STRIP = [['safari', 'GitHub — qeude/Defi', 900], ['ghostty', '~', 460], ['notes', 'Launch list', 700], ['xcode', 'WorkspaceScrolling.swift', 900], ['mail', 'Inbox', 700], ['messages', 'Hermance', 700]];
const swipeArt = $('[data-swipe]');
swipeArt.innerHTML = `<div class="x-strip"><div class="x-strip-track">${STRIP.map(([app, title, w]) => `<div class="win" style="width:${w}px">${windowMarkup({ app, title })}</div>`).join('')}</div></div><div class="x-pad"><i></i><i></i></div>`;
{
  const track = swipeArt.querySelector('.x-strip-track'), wins = [...track.children], pad = swipeArt.querySelector('.x-pad');
  const GAP = 16, lefts = STRIP.reduce((a, [, , w], i) => (a.push(i ? a[i - 1] + STRIP[i - 1][2] + GAP : 0), a), []);
  let col = 0, x = 0, v = 0, seen = false, last = 0, acc = 0, next = 0;
  const focus = i => { col = i; wins.forEach((w, k) => w.classList.toggle('is-focused', k === i)); };
  focus(0);
  const paint = () => { track.style.transform = `translateX(${-x}px)`; };
  if (anim) {
    new IntersectionObserver(([e]) => { seen = e.isIntersecting; }, { threshold: .3 }).observe(swipeArt);
    const tick = t => {
      requestAnimationFrame(tick);
      if (!seen) { last = 0; return; }
      if (t > next) {
        const back = col === 3;
        focus(back ? 0 : col + 1);
        pad.classList.remove('l', 'r'); void pad.offsetWidth; pad.classList.add(back ? 'r' : 'l');
        next = t + 1800;
      }
      acc += Math.min(.1, (t - (last || t)) / 1000); last = t;
      while (acc >= STEP) { acc -= STEP; v += (-SK * (x - lefts[col]) - SC * v) * STEP; x += v * STEP; }
      paint();
    };
    requestAnimationFrame(tick);
  }
}
// Recent windows switcher: live window previews across workspaces (including two Safari windows), driven by ⌃⌥⇥.
const RECENT = [['safari', 'GitHub — qeude/Defi', 'qeude/Defi'], ['xcode', 'WorkspaceScrolling.swift', 'WorkspaceScrolling.swift'], ['safari', 'docs', 'Developer Documentation'], ['ghostty', '~', 'Ghostty']];
$('[data-recent]').innerHTML = `<div class="x-rw-track"><div class="x-rw-bar">${RECENT.map(([app, title, label], i) => `<div class="x-rw-card${i === 1 ? ' on' : ''}"><div class="x-rw-shot"><div class="x-rw-win">${windowMarkup({ app, title })}</div>${appIcon(app)}</div><span>${label}</span></div>`).join('')}</div></div><p class="x-keys"><span class="x-cap sm"><i>⌃</i><b>control</b></span><span class="x-cap sm"><i>⌥</i><b>option</b></span><span class="x-cap tab"><i>⇥</i><b>tab</b></span></p>`;
{
  const box = $('[data-recent]'), bar = box.querySelector('.x-rw-bar'), cards = [...bar.children], tab = box.querySelector('.tab');
  let at = 1, t = 0;
  const paint = () => {
    cards.forEach((c, i) => c.classList.toggle('on', i === at));
    const card = cards[at];
    const shift = card.offsetLeft + card.offsetWidth / 2 - bar.parentElement.clientWidth / 2;
    bar.style.transform = `translateX(${-shift}px)`;
  };
  requestAnimationFrame(paint);
  new ResizeObserver(paint).observe(box);
  if (anim) {
    const press = () => { at = (at + 1) % RECENT.length; paint(); tab.classList.remove('down'); void tab.offsetWidth; tab.classList.add('down'); };
    new IntersectionObserver(([e]) => { clearInterval(t); if (e.isIntersecting) t = setInterval(press, 2200); }, { threshold: .4 }).observe(box);
  }
}
// A MacBook and a Studio Display, each with its own strip: the laptop scrolls along its columns while the display
// switches between its workspaces, on their own schedules.
const LAP = [['safari', .5], ['ghostty', .34], ['notes', .5], ['xcode', .66]];
const EXT = [[['music', .5], ['mail', .5]], [['messages', .4], ['safari', .6]]];
const strip = cols => `<div class="x-ds-strip">${cols.map(([a, w]) => `<span style="width:${w * 100}%">${appIcon(a)}</span>`).join('')}</div>`;
$('[data-mons]').innerHTML = `<div class="x-ds"><div class="x-lap"><div class="x-scr"><p class="x-dbar"><i class="on"></i><i></i><i></i></p><div class="x-ds-view">${strip(LAP)}</div></div><div class="x-lap-base"></div></div><div class="x-ext"><div class="x-scr"><p class="x-dbar"><i></i><i class="on"></i></p><div class="x-ds-view x-ds-ws">${EXT.map(strip).join('')}</div></div><div class="x-ext-stand"></div></div></div>`;
{
  const box = $('[data-mons]'), lap = box.querySelector('.x-lap .x-ds-strip'), lapCols = [...lap.children];
  const ws = box.querySelector('.x-ds-ws'), wsDots = [...box.querySelectorAll('.x-ext .x-dbar i')], extStrips = [...ws.children];
  let c = 0, view = 0, w = 0;
  const lefts = LAP.map((_, i) => LAP.slice(0, i).reduce((a, [, x]) => a + x, 0));
  const paintLap = () => {
    view = Math.min(lefts[c], Math.max(view, lefts[c] + LAP[c][1] - 1));
    lap.style.transform = `translateX(${-view * 100}%)`;
    lapCols.forEach((el, i) => el.classList.toggle('on', i === c));
  };
  const paintExt = () => {
    ws.style.transform = `translateY(${-w * 100}%)`;
    wsDots.forEach((el, i) => el.classList.toggle('on', i === w));
    extStrips.forEach((s, i) => [...s.children].forEach((el, j) => el.classList.toggle('on', i === w && j === 0)));
  };
  paintLap(); paintExt();
  if (anim) {
    let a = 0, b = 0;
    new IntersectionObserver(([e]) => {
      clearInterval(a); clearInterval(b);
      if (!e.isIntersecting) return;
      a = setInterval(() => { c = (c + 1) % LAP.length; if (!c) view = 0; paintLap(); }, 1400);
      b = setInterval(() => { w = 1 - w; paintExt(); }, 2600);
    }, { threshold: .4 }).observe(box);
  }
}
// The menu bar, zoomed in: Defi's workspaces item (box indicator, icons) and its columns item. The active workspace
// and the focused column change as if someone were working.
const WS = [
  ['dev', '<path d="M8 5C6 5 6 6.5 6 8s-1 3-2 4c1 1 2 2.5 2 4s0 3 2 3M16 5c2 0 2 1.5 2 3s1 3 2 4c-1 1-2 2.5-2 4s0 3-2 3"/>', [[.5], [.66], [.33], [.5]]],
  ['web', '<circle cx="12" cy="12" r="8"/><path d="M4 12h16M12 4c2.5 2.5 2.5 13.5 0 16M12 4c-2.5 2.5-2.5 13.5 0 16"/>', [[.66], [.5], [.5]]],
  ['build', '<path d="M14 6l4 4-9 9-4-4zM14 6l2-2 4 4-2 2"/>', [[.5], [.5]]],
  ['tools', '<path d="M5 19l7-7M14 5a4 4 0 0 0 5 5l-3 3-5-5zM5 5l4 4"/>', [[.8], [.33]]],
];
{
  const U = 30, GAP = 2;
  const rowWidths = WS.map(([, , cols]) => Math.ceil(cols.reduce((a, [f]) => a + f, 0) * U) + 2);
  const maxW = Math.max(...rowWidths), minW = Math.min(...rowWidths);
  const rowsMarkup = WS.map(([, , cols], i) =>
    `<div class="x-mb-row" style="width:${rowWidths[i]}px"><span>${cols.map(([f]) => `<i style="width:${f * U - GAP}px"></i>`).join('')}</span><b style="width:${U + 2}px"></b></div>`
  ).join('');
  $('[data-menu]').innerHTML = `<div class="x-mb"><span class="x-mb-ws"><b></b>${WS.map(([n, d]) => `<i title="${n}"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">${d}</svg></i>`).join('')}<i class="empty">5</i></span><span class="x-mb-cols" style="width:${maxW}px"><span class="x-mb-track">${rowsMarkup}</span></span><svg viewBox="0 0 20 14"><path d="M10 13l2.2-2.6a3 3 0 0 0-4.4 0zM4.5 7.3l1.6 1.8a5.5 5.5 0 0 1 7.8 0l1.6-1.8a8 8 0 0 0-11 0zM1 3.6l1.6 1.8a10.5 10.5 0 0 1 14.8 0L19 3.6a13 13 0 0 0-18 0z" fill="currentColor"/></svg></div><p class="x-mb-tags"><span>Your workspaces</span><span>Your place in the strip</span></p>`;

  const box = $('[data-menu]'), mb = box.querySelector('.x-mb'), wsWrap = box.querySelector('.x-mb-ws'), ws = [...wsWrap.querySelectorAll('i')], wsHi = wsWrap.querySelector('b');
  const track = box.querySelector('.x-mb-track'), rows = [...box.querySelectorAll('.x-mb-row')], [tagWs, tagCols] = box.querySelectorAll('.x-mb-tags span');
  const fit = () => {
    if (!box.clientWidth) return;
    const z = Math.min(1.45, box.clientWidth / 270);
    mb.style.zoom = z;
    // Anchor each static arrow to the overlap midpoint of its item so it always points at it without moving text.
    const colsRight = box.clientWidth - (16 + 16 + 12) * z;
    const colsX = colsRight - (minW / 2) * z;
    const wsX = colsRight - ((maxW + minW) / 2 + 12 + 66) * z;
    tagCols.style.left = `${Math.min(colsX, box.clientWidth - tagCols.offsetWidth / 2 - 12)}px`;
    tagWs.style.left = `${Math.max(wsX, tagWs.offsetWidth / 2 + 12)}px`;
  };
  fit();
  new ResizeObserver(fit).observe(box);
  // Each workspace keeps its own column bars, focus and scroll position; items stay right-aligned against Wi-Fi.
  const state = WS.map(([, , cols], i) => {
    const widths = cols.map(([f]) => f);
    const lefts = widths.map((_, j) => widths.slice(0, j).reduce((a, b) => a + b, 0));
    return { widths, lefts, rowW: rowWidths[i], c: i === 0 ? 1 : 0, view: 0, bars: [...rows[i].querySelectorAll('i')], frame: rows[i].querySelector('b') };
  });
  let w = 0;
  const paintRow = i => {
    const s = state[i];
    s.view = Math.min(s.lefts[s.c], Math.max(s.view, s.lefts[s.c] + s.widths[s.c] - 1));
    const seen = j => s.lefts[j] < s.view + 1 - .01 && s.lefts[j] + s.widths[j] > s.view + .01;
    s.bars.forEach((el, j) => { el.className = j === s.c ? 'on' : seen(j) ? 'in' : ''; });
    s.frame.style.transform = `translateX(${s.view * U}px)`;
  };
  const paint = () => {
    ws.forEach((el, i) => el.classList.toggle('on', i === w));
    wsWrap.style.transform = `translateX(${maxW - state[w].rowW}px)`;
    wsHi.style.transform = `translateX(${w * 27}px)`;
    track.style.transform = `translateY(${-w * 21}px)`;
    rows.forEach((el, i) => el.classList.toggle('on', i === w));
    paintRow(w);
  };
  state.forEach((_, i) => paintRow(i));
  paint();
  if (anim) {
    let t = 0, n = 0;
    // Three column moves, then a workspace switch.
    const step = () => {
      if (++n % 4) state[w].c = (state[w].c + 1) % state[w].widths.length;
      else w = (w + 1) % WS.length;
      paint();
    };
    new IntersectionObserver(([e]) => { clearInterval(t); if (e.isIntersecting) t = setInterval(step, 1300); }, { threshold: .4 }).observe(box);
  }
}
// Tabbed & stacked column inside a real strip: neighboring columns on both sides, Defi's left icon rail toggling tabs and a vertical stack.
const TABS = [['safari', 'GitHub — qeude/Defi', 'qeude/Defi'], ['ghostty', '~', 'Ghostty']];
const tabBox = $('[data-tabbed]');
tabBox.innerHTML = `<div class="x-tab-strip"><div class="x-tab-row">
  <div class="x-tab-side"><div class="win">${windowMarkup({ app: 'xcode', title: 'WorkspaceScrolling.swift' })}</div></div>
  <div class="x-tab-main">
    <div class="x-tab-rail"><i class="x-tab-disc"></i>${TABS.map(([app, , label], i) => `<button type="button" class="x-tab-ico${i === 0 ? ' on' : ''}" data-i="${i}" tabindex="-1" aria-label="${label}">${appIcon(app)}<span class="x-tab-tip">${label}</span></button>`).join('')}</div>
    <div class="x-tab-col">${TABS.map(([app, title], i) => `<div class="x-tab-win${i === 0 ? ' on' : ''}"><div class="win${i === 0 ? ' is-focused' : ''}">${windowMarkup({ app, title })}</div></div>`).join('')}</div>
  </div>
  <div class="x-tab-side"><div class="win">${windowMarkup({ app: 'notes', title: 'Launch list' })}</div></div>
</div></div>`;
{
  const main = tabBox.querySelector('.x-tab-main'), disc = tabBox.querySelector('.x-tab-disc');
  const icos = [...tabBox.querySelectorAll('.x-tab-ico')], wins = [...tabBox.querySelectorAll('.x-tab-win')];
  let active = 0, stacked = false, step = 0, t = 0;
  const paint = () => {
    main.classList.toggle('is-stacked', stacked);
    disc.style.transform = `translateY(${active * 32}px)`;
    icos.forEach((el, i) => el.classList.toggle('on', i === active));
    wins.forEach((el, i) => {
      const focused = stacked ? i === 0 : i === active;
      el.classList.toggle('on', i === active);
      el.firstElementChild.classList.toggle('is-focused', focused);
    });
  };
  paint();
  tabBox.querySelector('.x-tab-rail').addEventListener('click', ev => {
    const b = ev.target.closest('.x-tab-ico');
    if (!b) return;
    stacked = false; active = Number(b.dataset.i); paint();
  });
  if (anim) {
    // 0, 1: step through the 2 tabs; 2: unfold into a vertical stack.
    const next = () => {
      step = (step + 1) % 3;
      if (step < 2) { stacked = false; active = step; }
      else stacked = true;
      paint();
    };
    new IntersectionObserver(([e]) => { clearInterval(t); if (e.isIntersecting) t = setInterval(next, 2400); }, { threshold: .4 }).observe(tabBox);
  }
}

// The agent card: a prompt is typed and sent, the agent reads the docs, edits config.toml, Defi reloads it.
const RUNS = [
  ['Always open Safari on my web workspace.', ['[[rules]]', 'app_id = "com.apple.Safari"', 'workspace = "web"'], 'Safari now opens on web.'],
  ['Give Xcode two thirds of the screen.', ['[[rules]]', 'app_id = "com.apple.dt.Xcode"', 'initial_column_width = 0.66'], 'Xcode now opens at two thirds.'],
];
const ICON = {
  read: '<path d="M7 3h7l4 4v14H7z"/><path d="M10 12h5M10 16h5"/>',
  edit: '<path d="M4 20h4L19 9l-4-4L4 16z"/>',
  ok: '<path d="M5 12.5l4.5 4.5L19 7"/>',
};
const msgs = $('[data-agent]'), ask = $('[data-ask]');
const add = (cls, html) => { const el = document.createElement('div'); el.className = cls; el.innerHTML = html; msgs.append(el); return el; };
const tool = (kind, label) => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${ICON[kind]}</svg><span>${label}</span><i class="x-spin"></i>`;
const diff = lines => `<pre><b>config.toml</b>${lines.map(l => `<s>+ ${l}</s>`).join('')}</pre>`;
const staticRun = ([q, lines, done]) => { add('you', q); add('step done', tool('read', 'Read CONFIGURATION.md')); add('step done', tool('edit', 'Edited config.toml') + diff(lines)); add('step done', tool('ok', 'Defi reloaded its settings')); add('bot', done); };
if (!anim) RUNS.forEach(staticRun);
else {
  const wait = ms => new Promise(r => setTimeout(r, ms));
  let seen = false, running = false;
  const play = async () => {
    running = true;
    for (;;) {
      for (const [q, lines, done] of RUNS) {
        for (let i = 1; i <= q.length; i++) { ask.textContent = q.slice(0, i); await wait(28); }
        await wait(350); ask.textContent = ''; add('you', q); await wait(500);
        const think = add('think', 'Thinking'); await wait(900); think.remove();
        let s = add('step', tool('read', 'Reading CONFIGURATION.md')); await wait(900);
        s.classList.add('done'); s.querySelector('span').textContent = 'Read CONFIGURATION.md';
        s = add('step', tool('edit', 'Editing config.toml') + diff(lines)); await wait(1200);
        s.classList.add('done'); s.querySelector('span').textContent = 'Edited config.toml';
        s = add('step', tool('ok', 'Defi reloaded its settings')); await wait(500); s.classList.add('done');
        await wait(300); add('bot', done); await wait(1800);
      }
      await wait(2500);
      while (!seen) await wait(300);
      msgs.innerHTML = '';
    }
  };
  new IntersectionObserver(([e]) => { seen = e.isIntersecting; if (seen && !running) play(); }, { threshold: .3 }).observe(msgs);
}

const icon = d => `<svg aria-hidden="true" width="40" height="40" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
const GRID = [
  ['<g class="m"><path d="M9 4v10l3-3 2.5 5 2-1-2.5-5H18z"/></g>', 'Drag to reorder'],
  ['<rect x="3" y="4" width="18" height="16" rx="3"/><path d="M7 9l3 3-3 3"/><g class="m"><path d="M12.5 15h4"/></g>', 'CLI & Raycast extension'],
  ['<rect x="3" y="4" width="18" height="16" rx="2.5"/><g class="m"><rect x="6.5" y="4" width="11" height="8" rx="1.5"/><path d="M10 9.5h4"/></g>', 'Scratchpad'],
  ['<g class="m"><path d="M3.5 12.5V4.5a1 1 0 0 1 1-1h8l8.5 8.5-9 9z"/><circle cx="8" cy="8" r="1.4"/></g>', 'Named workspaces'],
  ['<rect x="3" y="8" width="13" height="11" rx="2"/><g class="m"><rect x="9" y="4" width="12" height="9" rx="2"/></g>', 'Floating windows'],
  ['<rect x="9" y="5" width="5" height="14" rx="1.5"/><rect x="16" y="5" width="5" height="14" rx="1.5"/><g class="m"><path d="M2.5 4v16"/><rect x="3" y="5" width="4" height="14" rx="1.5"/></g>', 'Pinned columns'],
  ['<rect x="5" y="11" width="14" height="9" rx="2"/><g class="m"><path d="M8 11V8a4 4 0 0 1 8 0v3"/></g>', 'Private by design'],
  ['<path d="M4 7h16M10 4h4M6 7l1 13h10l1-13"/><g class="m"><path d="M10 11v5M14 11v5"/></g>', 'Gone in one command'],
];
$('[data-grid]').innerHTML = GRID.map(([d, t]) => `<li>${icon(d)}<b>${t}</b></li>`).join('');

// The feature tabs: each tab is a state of the hero desk. Picking one leaves the current state and enters its own;
// the tabs advance on their own until someone picks one or takes over the desk.
const SVG = {
  scroll: '<rect x="2" y="5" width="6" height="14" rx="1.5"/><rect x="10" y="5" width="6" height="14" rx="1.5"/><path d="M19 9l3 3-3 3"/>',
  overview: '<rect x="3" y="4" width="8" height="7" rx="1.5"/><rect x="13" y="4" width="8" height="7" rx="1.5"/><rect x="3" y="13" width="8" height="7" rx="1.5"/><rect x="13" y="13" width="8" height="7" rx="1.5"/>',
  widths: '<rect x="3" y="5" width="7" height="14" rx="1.5"/><rect x="12" y="5" width="9" height="14" rx="1.5"/><path d="M15 12h3"/>',
  workspaces: '<rect x="4" y="3" width="16" height="8" rx="1.5"/><rect x="4" y="13" width="16" height="8" rx="1.5"/>',
  sheet: '<rect x="2" y="6" width="20" height="12" rx="2"/><path d="M6 10h2M11 10h2M16 10h2M7 14h10"/>',
};
const k = s => `<span class="w-k">${chord(s)}</span>`;
// enter: keys that reach the state; leave: keys that undo it; loop: keys repeated while it shows.
const STATES = [
  { id: 'scroll', lead: 'Scroll the strip.', rest: `${k('⌃⌥←')} and ${k('⌃⌥→')} move focus from column to column; the strip follows.`, loop: ['ArrowRight', 'ArrowRight', 'ArrowLeft', 'ArrowLeft'], every: 1100 },
  { id: 'overview', lead: 'See everything.', rest: `${k('⌃⌥O')} zooms out to every workspace. Type to filter.`, enter: ['KeyO'], leave: ['KeyO'] },
  { id: 'widths', lead: 'Widths that snap.', rest: `${k('⌃⌥R')} steps a column through ⅓, ½, ⅔ and 80%.`, loop: ['KeyR'], every: 1300 },
  { id: 'workspaces', lead: 'More room, one swipe down.', rest: `${k('⌃⌥U')} and ${k('⌃⌥I')} move between workspaces. Each display keeps its own.`, loop: ['KeyU', 'KeyI'], every: 1500 },
  { id: 'sheet', lead: 'Every shortcut, one hold away.', rest: `Hold ${k('⌃⌥')} and Defi shows them all. Try it on the desk.`, enter: ['Shift+Slash'], leave: ['Shift+Slash'] },
];
const tabs = $('[data-tabs]'), stage = $('.w-hero .desk');
tabs.innerHTML = STATES.map((s, i) => `<button type="button" role="tab" aria-selected="${!i}" data-i="${i}">${icon(SVG[s.id])}<p><b>${s.lead}</b> ${s.rest}</p><i class="x-bar"><i></i></i></button>`).join('');
new ResizeObserver(([e]) => stage.style.setProperty('--tabs-h', `${e.borderBoxSize[0].blockSize}px`)).observe(tabs);
const SHOW = 6000;
let cur = -1, run = 0, net = {}, live = false, advance = 0;
// Plays keys one after another; a newer call cancels the rest of an older one.
const play = (keys, gap, then) => {
  const id = ++run;
  const step = i => {
    if (id !== run) return;
    if (i >= keys.length) return then?.();
    const code = keys[i];
    hero.controller.press(code.replace('Shift+', ''), code.startsWith('Shift+'));
    net[code] = (net[code] || 0) + 1;
    setTimeout(() => step(i + 1), gap);
  };
  step(0);
};
const loop = s => { let i = 0; const go = () => play([s.loop[i++ % s.loop.length]], s.every, go); go(); };
const show = i => {
  if (i === cur) return;
  const prev = STATES[cur], next = STATES[i];
  // Leaving a loop walks back to where it started, so every state begins from the same desk.
  const down = (net.KeyU || 0) - (net.KeyI || 0), right = (net.ArrowRight || 0) - (net.ArrowLeft || 0);
  const back = prev?.loop && !yours ? [...Array(Math.max(0, down)).fill('KeyI'), ...Array(Math.max(0, right)).fill('ArrowLeft')] : [];
  cur = i; net = {};
  [...tabs.children].forEach((b, j) => { b.setAttribute('aria-selected', j === i); b.style.setProperty('--d', `${SHOW}ms`); const bar = b.querySelector('.x-bar i'); bar.style.animation = 'none'; void bar.offsetWidth; bar.style.animation = ''; });
  // On phones the tabs are a row that scrolls; keep the playing one in view without moving the page.
  if (tabs.scrollWidth > tabs.clientWidth) tabs.scrollTo({ left: tabs.children[i].offsetLeft - 16, behavior: anim ? 'smooth' : 'auto' });
  play([...back, ...(prev?.leave || []), ...(next.enter || [])], 110, () => { net = {}; if (next.loop && anim) loop(next); });
};
let yours = false;
function yieldDesk() { yours = true; run++; clearTimeout(advance); tabs.classList.add('paused'); }
const auto = () => { clearTimeout(advance); tabs.classList.toggle('paused', !live || yours); if (yours) return; if (live && anim) advance = setTimeout(() => { show((cur + 1) % STATES.length); auto(); }, SHOW); };
tabs.addEventListener('click', ev => { const b = ev.target.closest('button'); if (!b) return; if (yours) { yours = false; cur = -1; hero.controller.hideSheet(true); hero.controller.pressInOverview('Escape'); } show(+b.dataset.i); auto(); });
// The desk plays its launch first; the tabs start once it has settled.
new IntersectionObserver(([e]) => { live = e.isIntersecting; if (live && cur < 0) setTimeout(() => cur < 0 && !yours && show(0), anim ? 2600 : 0); auto(); }, { threshold: .4 }).observe(stage);

// The 120 fps card: one schematic window glides with Defi's default spring (stiffness 800, damping ratio 0.9),
// stepped at 120 Hz, and leaves an outline at each frame, like a stroboscope. The number counts up once.
const strobe = $('[data-strobe]'), count = $('[data-count]');
const TRAIL = 14, SK = 800, SC = 2 * 0.9 * Math.sqrt(SK), STEP = 1 / 120, ENDS = [0.05, innerWidth < 900 ? 0.51 : 0.69];
strobe.innerHTML = '<i class="x-sg"></i>'.repeat(TRAIL) + '<i class="x-sw"></i>';
const ghosts = [...strobe.querySelectorAll('.x-sg')], sw = strobe.querySelector('.x-sw');
let sx = ENDS[0], sv = 0, st = ENDS[0], hist = [];
const springStep = () => { const f = -SK * (sx - st) - SC * sv; sv += f * STEP; sx += sv * STEP; hist.push(sx); if (hist.length > TRAIL) hist.shift(); };
const paintStrobe = () => {
  sw.style.left = `${sx * 100}%`;
  ghosts.forEach((g, n) => { const p = hist[hist.length - 1 - n]; const far = p !== undefined && Math.abs(p - sx) > 0.004; g.style.left = `${(p ?? sx) * 100}%`; g.style.opacity = far ? (0.55 * (1 - n / TRAIL)).toFixed(2) : 0; });
};
if (anim) {
  count.textContent = 0;
  let seen = false, nextAt = 0, last = 0, acc = 0, side = 0;
  new IntersectionObserver(([e]) => {
    seen = e.isIntersecting;
    if (!seen || count.dataset.done) return;
    count.dataset.done = 1;
    const t0 = performance.now();
    const up = t => { const p = Math.min(1, (t - t0) / 650); count.textContent = Math.round(120 * (1 - (1 - p) ** 3)); if (p < 1) requestAnimationFrame(up); else count.parentElement.classList.add('pop'); };
    requestAnimationFrame(up);
  }, { threshold: .4 }).observe(strobe);
  const tick = t => {
    requestAnimationFrame(tick);
    if (!seen) { last = 0; return; }
    if (t > nextAt) { side = 1 - side; st = ENDS[side]; nextAt = t + 1500; }
    acc += Math.min(0.1, (t - (last || t)) / 1000); last = t;
    while (acc >= STEP) { acc -= STEP; springStep(); }
    paintStrobe();
  };
  requestAnimationFrame(tick);
} else {
  // A still page shows the glide mid-way, with the frames it has left behind.
  st = ENDS[1];
  for (let i = 0; i < 9; i++) springStep();
  paintStrobe();
}

// The closing light: columns at Defi's preset widths, one focused, scrolling past and rising as the page ends.
const FL = [0.5, 0.33, 0.8, 0.5, 0.66, 0.33, 0.66, 0.5, 0.33, 0.66, 0.5, 0.8].map((w, i) => `<i class="${i === 2 ? 'on' : ''}" style="width:${Math.round(w * 420)}px;--h:${[100, 72, 88, 64, 94, 78, 60, 90, 70, 84, 66, 96][i]}%"></i>`).join('');
const fl = $('[data-fl]'), closing = $('.x-closing');
fl.innerHTML = FL + FL;
const rise = () => fl.style.setProperty('--rise', anim ? Math.min(1, Math.max(0, (innerHeight - closing.getBoundingClientRect().top) / closing.offsetHeight)).toFixed(3) : 1);
addEventListener('scroll', rise, { passive: true });
rise();
const FAQ = [
  ['Is Defi free?', `<p>Yes. Defi is free and open source under the MIT license, with no account and nothing to buy. If it earns a place on your Mac, <a href="${repo}">star it</a> or <a href="https://github.com/sponsors/qeude">sponsor it</a> on GitHub.</p>`],
  ['How do I start?', `<p>Install it with Homebrew:</p><button type="button" class="x-cmd" data-copy="${brew}"><code><i>$</i> ${brew}</code><span class="copy-label">Copy</span></button><p>Then open Defi and allow Accessibility and Screen Recording when macOS asks. It works right away with its built-in defaults.</p>`],
  ['Which Macs does Defi support?', '<p>Apple Silicon Macs running macOS 15.4 or newer.</p>'],
  ['Does it work with macOS Spaces?', '<p>Defi has its own workspaces, and they replace Spaces: keep one Space per display and switch workspaces with a shortcut. Each display keeps its own.</p><p>Full-screen apps still open in their own Space, as usual.</p>'],
  ['Which permissions does it need, and why?', '<p><b>Accessibility</b> lets Defi move, resize and focus your windows.</p><p><b>Screen Recording</b> lets Defi animate pictures of your windows, so motion stays smooth even when an app is slow. The pictures stay in memory and never leave your Mac.</p>'],
  ['Does it support several monitors?', '<p>Yes. Each monitor keeps its own workspaces, active workspace and layout. Switching on one leaves the others as they are.</p>'],
  ['Can I change the shortcuts?', `<p>Yes. In Settings, click a shortcut and press the new keys. They also live in <code>config.toml</code>; see the <a href="${repo}/blob/main/CONFIGURATION.md">configuration reference</a>.</p>`],
  ['Is it ready for everyday use?', `<p>Defi is in beta, self-signed and not notarized. Behavior and configuration may change before 1.0, and the release notes list every configuration change. Read <a href="${repo}#get-started">Get started</a> before installing.</p>`],
];
$('[data-faq]').innerHTML = FAQ.map(([q, a]) => `<details><summary>${q}<i aria-hidden="true"></i></summary><div class="x-ans">${a}</div></details>`).join('');
copyButtons($('[data-faq]'));
// Answers open and close with a spring instead of jumping.
if (anim) document.querySelectorAll('.w-faq details').forEach(d => d.querySelector('summary').addEventListener('click', ev => {
  ev.preventDefault();
  const p = d.querySelector('.x-ans');
  if (d.open) {
    p.animate([{ height: `${p.offsetHeight}px` }, { height: '0px', paddingBottom: '0px', opacity: 0 }], { duration: 260, easing: 'cubic-bezier(.4,0,.2,1)' }).onfinish = () => { d.open = false; };
  } else {
    d.open = true;
    p.animate([{ height: '0px', paddingBottom: '0px', opacity: 0, transform: 'translateY(-8px)' }, { height: `${p.offsetHeight}px`, opacity: 1, transform: 'none' }], { duration: 650, easing: getComputedStyle(document.documentElement).getPropertyValue('--x-bounce').trim() || 'ease-out' });
  }
}));

// Headings are tossed in letter by letter; each letter lands at its own slight angle, fixed by a seed so every visit
// looks the same.
let seed = 7;
const rnd = () => ((seed = (seed * 9301 + 49297) % 233280) / 233280 * 2 - 1).toFixed(2);
const letters = (node, line) => [...node.childNodes].forEach(ch => {
  if (ch.nodeType === 1) return letters(ch, line);
  ch.replaceWith(...ch.textContent.split(/(\s+)/).map(w => {
    if (!w.trim()) return document.createTextNode(w);
    const i = document.createElement('i'); i.className = 'x-w';
    i.append(...[...w].map(c => { const s = document.createElement('span'); s.className = 'x-c'; s.textContent = c; s.style.cssText = `--c:${line.c++};--r:${rnd()}`; return s; }));
    return i;
  }));
});
if (anim) document.querySelectorAll('.w-hero h1').forEach(el => {
  const lines = [[]];
  [...el.childNodes].forEach(ch => (ch.nodeName === 'BR' ? lines.push([]) : lines.at(-1).push(ch)));
  el.replaceChildren(...lines.flatMap((nodes, i) => { const s = document.createElement('span'); s.className = 'x-l'; s.style.setProperty('--l', i); s.append(...nodes); return i ? [document.createElement('br'), s] : [s]; }));
  el.querySelectorAll('.x-l').forEach(l => letters(l, { c: 0 }));
  el.classList.add('x-lines');
});
// Below the hero, headings, cards and grid items rise once as they first come into view, a few at a time.
if (anim) {
  // Items that enter together rise in reading order; one entering alone starts at once.
  const io = new IntersectionObserver(es => es.filter(e => e.isIntersecting).map(e => e.target)
    .sort((a, b) => a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1)
    .forEach((el, i) => { el.style.setProperty('--i', Math.min(i, 6)); el.classList.add('in'); io.unobserve(el); }), { rootMargin: '0px 0px -8% 0px' });
  document.querySelectorAll('.w-sec h2, .x-card, .w-grid li, .w-faq details, .w-end h2').forEach(el => { el.classList.add('x-rv'); io.observe(el); });
}

// The headline's icon leans towards the pointer: rotation only, by how far left or right it is.
if (anim && matchMedia('(pointer: fine)').matches) {
  const logo = $('.w-hero .x-logo');
  const clamp = v => Math.max(-1, Math.min(1, v));
  const look = x => logo.style.setProperty('--lr', `${x * 16}deg`);
  addEventListener('pointermove', e => {
    const r = logo.getBoundingClientRect();
    look(clamp((e.clientX - r.left - r.width / 2) / (innerWidth / 2)));
  }, { passive: true });
  document.documentElement.addEventListener('pointerleave', () => look(0));
}
