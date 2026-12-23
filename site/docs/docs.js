import '../style.css';
import './docs.css';

const $ = s => document.querySelector(s);
const $$ = s => [...document.querySelectorAll(s)];
const root = document.body.dataset.root;
const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
const said = $('#said');
const say = text => { said.textContent = ''; requestAnimationFrame(() => { said.textContent = text; }); };

async function copy(button, text) {
  const label = button.querySelector('.copy-label');
  const was = (label.dataset.was ??= label.textContent);
  // Safari takes a promise here; a write after an await no longer counts as part of the click.
  const blob = Promise.resolve(text()).then(t => new Blob([t], { type: 'text/plain' }));
  try { await navigator.clipboard.write([new ClipboardItem({ 'text/plain': blob })]); label.textContent = 'Copied'; } catch { label.textContent = 'Not copied'; }
  say(label.textContent);
  clearTimeout(button.timer);
  button.timer = setTimeout(() => { label.textContent = was; }, 1600);
}
$$('[data-copy-code]').forEach(b => b.addEventListener('click', () => copy(b, () => b.closest('.d-code').querySelector('code').textContent)));
$('[data-copy-page]').addEventListener('click', ev => copy(ev.currentTarget, async () => {
  const response = await fetch('./index.md');
  if (!response.ok) throw new Error(response.status);
  return response.text();
}));

// Code and tables take focus only while they scroll sideways, so the keyboard can reach what is cut off.
const wide = new ResizeObserver(entries => entries.forEach(({ target: el }) => {
  if (el.scrollWidth > el.clientWidth + 1) { el.tabIndex = 0; el.setAttribute('role', 'region'); el.setAttribute('aria-label', el.dataset.scroll); }
  else ['tabindex', 'role', 'aria-label'].forEach(name => el.removeAttribute(name));
}));
$$('[data-scroll]').forEach(el => wide.observe(el));

// The outline marks the last heading above the reading line, or the last one of all at the page's end.
const links = $$('.d-toc a'), heads = links.map(a => document.getElementById(a.hash.slice(1)));
const mark = () => {
  const end = scrollY > 0 && innerHeight + scrollY >= document.documentElement.scrollHeight - 2;
  const at = end ? heads.length - 1 : heads.findLastIndex(h => h.getBoundingClientRect().top < 140);
  links.forEach((a, i) => (i === at ? a.setAttribute('aria-current', 'location') : a.removeAttribute('aria-current')));
  const on = links[Math.max(0, at)], box = $('.d-toc');
  if (on && box.scrollHeight > box.clientHeight) box.scrollTop = on.offsetTop - box.clientHeight / 2;
};
if (links.length) { addEventListener('scroll', mark, { passive: true }); mark(); }

// A link to a folded block, or to something inside one, opens it.
const reveal = () => { const el = location.hash && document.getElementById(location.hash.slice(1)); const fold = el && el.closest('details'); if (fold) { fold.open = true; el.scrollIntoView(); } };
addEventListener('hashchange', reveal);
reveal();

// The page list keeps its place from page to page, and moves only to show the current one.
const side = $('.d-side'), current = side.querySelector('[aria-current]');
const place = () => {
  try { side.scrollTop = sessionStorage.getItem('d-side') ?? 0; } catch { /* storage is off */ }
  const top = current.offsetTop - 24, bottom = current.offsetTop + current.offsetHeight + 72;
  if (top < side.scrollTop) side.scrollTop = top;
  else if (bottom > side.scrollTop + side.clientHeight) side.scrollTop = bottom - side.clientHeight;
};
place();
addEventListener('pagehide', () => { try { sessionStorage.setItem('d-side', side.scrollTop); } catch { /* storage is off */ } });

// On a phone the list covers the page, so the page behind it is out of reach until it closes.
const menu = $('.d-menu');
side.addEventListener('toggle', ev => {
  const open = ev.newState === 'open';
  $('main').inert = open;
  menu.setAttribute('aria-label', open ? 'Close menu' : 'Menu');
  if (open) place();
});
// A turned tablet has room for the list beside the page: the menu closes.
matchMedia('(min-width: 901px)').addEventListener('change', () => side.matches(':popover-open') && side.hidePopover());

// Search: the index loads on first use; each entry is a page, a section, an option or a command.
const dialog = $('.d-search'), input = dialog.querySelector('input'), results = $('#results'), found = $('#found');
let index, picked = 0;
const esc = s => s.replace(/[&<>"]/g, c => `&#${c.charCodeAt()};`);
const SAME = [
  ['shortcut', 'hotkey', 'keybinding', 'keybind', 'binding', 'key'], ['display', 'monitor', 'screen'], ['color', 'colour', 'theme'], ['stack', 'split'],
  ['width', 'resize', 'size', 'wider', 'wide', 'bigger', 'larger'], ['gaps', 'gap', 'margin', 'padding', 'spacing'], ['pin', 'sticky'], ['scratchpad', 'dropdown'], ['cheatsheet', 'help'], ['float', 'popup'],
  ['reads', 'location', 'path'], ['uninstall', 'remove', 'delete'], ['animation', 'motion', 'speed'], ['workspace', 'desktop'], ['appearance', 'dark'], ['quit', 'exit'], ['install', 'download'], ['narrow', 'small'], ['login', 'startup'], ['swipe', 'gesture'], ['tab', 'accordion'], ['column', 'tile', 'tiling'], ['allow', 'permission', 'accessibility'],
];
const flat = s => s.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '').replace(/[-_+/.]+/g, ' ').replace(/\s+/g, ' ').trim();
const stem = w => (w.length > 3 ? w.replace(/(?<!s)s$/, '') : w);
const SMALL = new Set('change set a an and another are by can do does for from how i in is it my of on or the to what when where why with'.split(' '));
// One letter wrong, missing, added or swapped.
const near1 = (a, b) => {
  if (a === b || Math.abs(a.length - b.length) > 1) return false;
  let i = 0, j = 0;
  while (a[i] && a[i] === b[i]) i++;
  while (j < Math.min(a.length, b.length) - i && a.at(-1 - j) === b.at(-1 - j)) j++;
  const x = a.slice(i, a.length - j), y = b.slice(i, b.length - j);
  return (x.length <= 1 && y.length <= 1) || (x.length === 2 && x === [...y].reverse().join(''));
};
let known;
const spell = w => {
  // Headings and option names come first, so a slip lands on them before a word of the text.
  known ??= [...new Set([...index.map(e => `${e.h} ${e.p}`), ...index.map(e => `${e.a ?? ''} ${e.t}`)].flatMap(s => flat(s).split(/[^\p{L}\p{N}]+/u)).concat(SAME.flat()))];
  const close = k => k.length > 3 && near1(w, k);
  return w.length < 4 || known.some(k => k.startsWith(w)) ? w : known.find(k => k[0] === w[0] && close(k)) ?? known.find(close) ?? w;
};
const kept = query => { const all = flat(query).split(' ').filter(Boolean), some = all.filter(w => !SMALL.has(w)); return some.length ? some : all; };
const wordsOf = query => kept(query).map(spell).map(w => { const s = stem(w); return [s, ...(SAME.find(g => g.some(x => stem(x) === s)) ?? []).map(stem).filter(x => x !== s)]; });
// "mod-r", "ctrl+alt+r" and "⌃⌥R" all look a shortcut up.
const chordOf = query => query.toLowerCase().replace(/⌃⌥/g, 'mod-').replace(/⌘/g, 'cmd-').replace(/⇧/g, 'shift-').trim().replace(/[\s+-]+/g, '-').replace(/^(ctrl|control)-(alt|option)(?=-)/, 'mod').match(/^mod-.+/)?.[0];
const find = query => {
  const terms = wordsOf(query);
  if (!terms.length) return { hits: index.filter(e => !e.h).slice(0, 8) };
  const read = kept(query).map(spell).join(' '), fixed = read === kept(query).join(' ') ? '' : read;
  const keys = chordOf(query), bound = keys ? index.filter(e => e.k?.includes(keys)) : [];
  if (bound.length) return { hits: bound };
  const scored = index.map(e => {
    const h = flat(e.h || e.p), p = flat(e.p), t = flat(e.t), also = (e.a ?? '').split(', ').map(a => kept(a).join(' '));
    let score = e.h ? (e.f ? -8 : e.g === undefined ? 6 : 0) : 15, matched = 0;
    if (h === read) score += 50;
    // A command by its bare name comes before what mentions it.
    if (e.g && /-/.test(e.h) && flat(e.h.split(' ')[0]) === flat(query)) score += 300;
    if (also.includes(read)) score += 200;
    for (const words of terms) {
      const s = Math.max(...words.map((w, i) => (stem(h) === w ? 60 : new RegExp(`(^| )${w.replace(/\W/g, '\\$&')}`).test(h) ? 32 : h.includes(w) || (w.length > 4 && h.replaceAll(' ', '').includes(w)) ? 20 : also.some(a => a.split(' ').some(x => stem(x) === w)) ? 26 : p.includes(w) ? 10 : new RegExp(`(^| )${w.replace(/\W/g, '\\$&')}`).test(t) ? 4 : 0) * (i ? .7 : 1)));
      if (s) matched++;
      score += s;
    }
    return { e, score, matched };
  }).filter(r => r.matched).sort((a, b) => b.matched - a.matched || b.score - a.score);
  const full = scored.filter(r => r.matched === terms.length);
  return full.length ? { hits: full.slice(0, 12).map(r => r.e), all: full.length, fixed } : { hits: scored.filter(r => r.matched >= terms.length / 2 && r.score > 20).slice(0, 5).map(r => r.e), close: true };
};
const lit = (text, query) => {
  const terms = wordsOf(query).flat().map(t => esc(t).replace(/[.*+?^${}()|[\]\\]/g, '\\$&'));
  return terms.length ? esc(text).replace(new RegExp(`(?<![\\w&#])(${terms.join('|')})(?![^&]*;)`, 'gi'), '<mark>$1</mark>') : esc(text);
};
const snippet = (text, query) => {
  const low = text.toLowerCase(), at = Math.min(...wordsOf(query).flat().map(w => low.indexOf(w)).filter(i => i >= 0));
  return (at > 60 && at < Infinity ? `…${text.slice(text.indexOf(' ', at - 40) + 1)}` : text).slice(0, 220);
};
const pick = i => {
  const items = [...results.children];
  if (!items.length) return input.removeAttribute('aria-activedescendant');
  picked = (i + items.length) % items.length;
  items.forEach((a, n) => a.setAttribute('aria-selected', n === picked));
  input.setAttribute('aria-activedescendant', items[picked].id);
  items[picked].scrollIntoView({ block: 'nearest' });
};
const row = (i, href, title, where, text) => `<a role="option" id="r${i}" tabindex="-1" href="${href}"><b>${title}</b><small>${where}</small><span>${text}</span></a>`;
const status = (q, shown, all, close, fixed) => {
  if (fixed) return `Showing results for “${fixed}”`;
  if (close) return shown ? 'No exact match. These are close:' : `Nothing matches “${q}”. Try one of these:`;
  if (!q) return '';
  return all > shown ? `First ${shown} of ${all} results` : `${all} result${all === 1 ? '' : 's'}`;
};
const draw = () => {
  const q = input.value, { hits, close, fixed, all = hits.length } = find(q);
  const rows = hits.map((e, i) => row(i, root + e.u, lit(e.h || e.p, q).replace(/_/g, '_<wbr>'), e.h ? esc(e.g ? `${e.p} › ${e.g}` : e.p) : 'Page', lit(snippet(e.t, q), q)));
  if (close) {
    if (!hits.length) rows.push(row('a', `${root}troubleshooting/`, 'Troubleshooting', 'Help', 'Find what you see, and what to do about it.'), row('b', `${root}shortcuts/`, 'Shortcuts', 'Get started', 'Every built-in shortcut on one page.'));
    rows.push(row('c', 'https://github.com/qeude/Defi/discussions', 'Ask on GitHub', 'Discussions', 'Describe what you are looking for.'));
  }
  results.innerHTML = rows.join('');
  input.setAttribute('aria-expanded', rows.length > 0);
  found.className = close || fixed ? '' : 'd-sr';
  found.textContent = status(q.trim(), hits.length, all, close, fixed);
  results.scrollTop = 0;
  pick(0);
};
const open = async () => {
  if (dialog.open) return;
  dialog.showModal();
  input.select();
  if (!index) { found.className = ''; found.textContent = 'Loading…'; }
  try { index ??= await (await fetch(`${root}search.json`)).json(); draw(); } catch { found.className = ''; found.textContent = 'Search could not load. Check your connection, then close and open it again.'; }
};
$('[data-find]').addEventListener('click', open);
$('[data-find]').addEventListener('pointerenter', () => fetch(`${root}search.json`).catch(() => {}), { once: true });
input.addEventListener('input', () => index && draw());
dialog.querySelector('[data-close]').addEventListener('click', () => dialog.close());
dialog.addEventListener('click', ev => { if (ev.target === dialog || ev.target.closest('#results a')) dialog.close(); });
results.addEventListener('pointermove', ev => { const a = ev.target.closest('a'); if (a) { const i = [...results.children].indexOf(a); if (i !== picked) pick(i); } });
dialog.addEventListener('keydown', ev => {
  if (ev.key === 'Escape') { ev.preventDefault(); dialog.close(); }
  if (ev.key === 'ArrowDown' || ev.key === 'ArrowUp') { ev.preventDefault(); pick(picked + (ev.key === 'ArrowDown' ? 1 : -1)); }
  if (ev.key === 'Enter' && ev.target === input) { ev.preventDefault(); results.children[picked]?.click(); }
});
addEventListener('keydown', ev => { if (ev.key === 'k' && (ev.metaKey || ev.ctrlKey) && !ev.altKey) { ev.preventDefault(); open(); } });
// The page for a wrong address sends its search here.
const asked = new URLSearchParams(location.search).get('q');
if (asked) { input.value = asked; open(); }

// The live screens: the landing's desk plays the keys of its section twice, then waits for the reader.
const desks = [];
let used; // The screen the reader touched last.
const names = { ArrowLeft: '←', ArrowRight: '→', ArrowUp: '↑', ArrowDown: '↓', Semicolon: ';', Quote: "'", Period: '.', Comma: ',', Minus: '−', Equal: '=', BracketLeft: '[', BracketRight: ']', Slash: '/', Tab: 'Tab', Home: 'Home', End: 'End', Hold: '', Release: '' };
const does = {
  'focus-column left': 'Go to the column on the left', 'focus-column right': 'Go to the column on the right', 'focus-window up': 'Go to the window above', 'focus-window down': 'Go to the window below',
  'move-column left': 'Move the column left', 'move-column right': 'Move the column right', 'move-window up': 'Move the window up', 'move-window down': 'Move the window down',
  'join-window left': 'Join the column on the left', 'join-window right': 'Join the column on the right', 'unjoin-windows': 'Take the window out of the stack',
  'focus-workspace up': 'Go up a workspace', 'focus-workspace down': 'Go down a workspace', 'move-column-to-workspace up': 'Take the column up', 'move-column-to-workspace down': 'Take the column down',
  'focus-column first': 'Go to the first column', 'focus-column last': 'Go to the last column', 'move-column first': 'Move the column to the start', 'move-column last': 'Move the column to the end', 'center-column': 'Center the column',
  'activate-floating': 'Go to the floating windows or back', 'focus-floating previous': 'Previous floating window', 'focus-floating next': 'Next floating window', 'activate-window': 'Bring the window forward',
  'reorder-workspace up': 'Move the workspace up', 'reorder-workspace down': 'Move the workspace down', 'recent-windows next': 'Select the next window', 'recent-windows previous': 'Select the previous window', 'recent-windows': 'Open the selected window', 'toggle-cheatsheet': 'Show or hide the shortcuts',
};
// A shortcut that does one of two things says which one it did.
const width = s => ({ .33: 'Width: a third', .5: 'Width: half', .66: 'Width: two thirds', .8: 'Width: 80%', 1: 'Full width' })[s.width] ?? 'Change the width';
const join = side => s => (s.stacked ? `Stack it on the ${side}` : `Take it out on the ${side}`), pin = s => (s.pinned ? 'Pin the column' : 'Unpin the column');
const did = {
  'cycle-width next': width, 'cycle-width previous': width, 'maximize-column': s => (s.width === 1 ? 'Full width' : 'Back to the old width'),
  'consume-or-expel-window left': join('left'), 'consume-or-expel-window right': join('right'), 'pin-column left': pin, 'pin-column right': pin,
  'toggle-column-tabbed-display': s => (s.tabbed ? 'Turn the stack into tabs' : 'Stack the tabs again'), 'toggle-overview': s => (s.overview ? 'Open the Overview' : 'Close the Overview'),
  ...Object.fromEntries(['left', 'right'].flatMap(side => [[`focus-column ${side}`, s => (s.floating ? `Go to the floating window on the ${side}` : does[`focus-column ${side}`])], [`move-column ${side}`, s => (s.floating ? `Move the window ${side}` : does[`move-column ${side}`])]])),
  'center-column': s => (s.floating ? 'Center the window' : does['center-column']),
  'toggle-floating': s => (s.floating ? 'Float the window' : 'Put it back in a column'), 'toggle-scratchpad': s => (s.shown ? 'Show the scratchpad' : 'Hide the scratchpad'),
  'toggle-scratchpad-window': s => (s.floating ? 'Take it out of the scratchpad' : 'Add it to the scratchpad'),
};
const parse = key => { const parts = key.split('+'), code = parts.pop(); return { code, shift: parts.includes('Shift'), cmd: parts.includes('Cmd') }; };
const caps = ({ code, shift, cmd }) => ['⌃', '⌥', ...(shift ? ['⇧'] : []), ...(cmd ? ['⌘'] : []), names[code] ?? code.replace(/^(Key|Digit)/, '')].filter(Boolean).map(k => `<kbd>${k}</kbd>`).join('');
const told = (name, state) => (state && did[name]?.(state)) ?? does[name] ?? name?.replace(/^focus-workspace-position (\d)$/, 'Go to workspace $1').replace(/^move-column-to-workspace-position (\d)$/, 'Take the column to workspace $1') ?? '';
const LOOPS = 2;

async function mount(figure) {
  const { mountDesk } = await import('../desk.js');
  const part = name => figure.querySelector(`[data-${name}]`);
  const keys = part('keys'), label = part('label'), command = part('command'), count = part('count'), playButton = part('play');
  const steps = figure.dataset.desk.split(' ').map(parse);
  const desk = { figure, seen: false, yours: false, playing: false };
  let i = 0, timer, quiet, sent;
  const show = (key, name) => { keys.innerHTML = key ? caps(key) : ''; const now = desk.controller?.state();
    // A shortcut with nothing to act on says so: Defi does nothing either.
    label.textContent = desk.was && desk.was === now.all && !/^(recent|toggle-cheat)/.test(name) ? 'Nothing to do here' : told(name, now); command.textContent = label.textContent === name ? '' : name ?? ''; };
  desk.send = key => {
    sent = key;
    desk.was = ['Hold', 'Release'].includes(key.code) ? null : desk.controller.state().all;
    let done = true;
    if (key.code === 'Hold') { show(key, 'Hold to see the shortcuts'); desk.controller.holdModifier(); }
    else if (key.code === 'Release') { desk.controller.release(); show(null, 'Let go to open the window'); }
    else done = desk.controller.press(key.code, key.shift, key.cmd);
    sent = desk.was = null;
    return done;
  };
  const start = () => {
    const old = figure.querySelector('.desk'), stage = old.cloneNode(false);
    old.replaceWith(stage);
    quiet = true;
    desk.controller = mountDesk(stage, { reducedMotion: matchMedia('(prefers-reduced-motion: reduce)'), size: stage.getBoundingClientRect(), onCommand: (code, name) => { if (!quiet && (sent || does[name] || did[name])) show(code && sent, name); } });
    desk.controller.launch({ quick: true });
    // The screen is one stop for the keyboard; its Dock and windows answer the pointer.
    stage.querySelectorAll('button, a, [tabindex]').forEach(el => { el.tabIndex = -1; });
    [...stage.children].forEach(el => { el.ariaHidden = 'true'; });
    figure.dataset.setup.split(' ').filter(Boolean).map(parse).forEach(desk.send);
    quiet = false;
    // A click, not a touch: scrolling the page with a thumb on the screen leaves the demo running.
    stage.addEventListener('click', desk.take, true);
    desk.yours = false;
    i = 0;
  };
  const step = () => {
    if (i >= steps.length * LOOPS) i = 0;
    const key = steps[i % steps.length];
    desk.controller.hideSheet();
    desk.send(key);
    i++;
    count.textContent = steps.length > 1 ? `${(i - 1) % steps.length + 1} of ${steps.length}` : '';
    return key.code === 'Hold' ? 6000 : 1900;
  };
  const pause = () => { clearTimeout(timer); desk.playing = false; playButton.classList.remove('on'); playButton.lastChild.textContent = 'Play'; };
  const run = () => {
    if (!desk.told || document.hidden || dialog.open) { timer = setTimeout(run, 500); return; }
    const wait = step();
    timer = setTimeout(i >= steps.length * (steps[0].code === 'Hold' ? 1 : LOOPS) ? () => { pause(); desk.controller.hideSheet(); } : run, wait);
  };
  const play = wait => { if (desk.yours) start(); desk.playing = true; playButton.classList.add('on'); playButton.lastChild.textContent = 'Pause'; timer = setTimeout(run, wait); };
  desk.take = click => {
    if (desk.yours) return;
    pause();
    desk.yours = true;
    count.textContent = '';
    if (!click) return;
    const keys = matchMedia('(hover: hover)').matches;
    show(null, keys ? 'Your turn: hold ⌃⌥ and press a shortcut' : 'Your turn: tap a window');
    if (keys) command.textContent = 'Is Defi running, or VoiceOver? Use Next instead.';
  };
  playButton.addEventListener('click', () => (desk.playing ? pause() : play(0)));
  part('next').addEventListener('click', () => { pause(); if (desk.yours) start(); step(); say(label.textContent); });
  for (const type of ['pointerdown', 'focusin']) figure.addEventListener(type, () => { used = desk; });
  start();
  if (still) show(steps[0], 'Press Next to play this demo'); else play(900);
  new IntersectionObserver(([e]) => { desk.seen = e.isIntersecting; }, { threshold: .4 }).observe(figure);
  // It plays once its caption, which names the keys, is on screen too.
  new IntersectionObserver(([e]) => { desk.told = e.isIntersecting; }, { threshold: .8 }).observe(figure.querySelector('.d-cast'));
  desk.told = false;
  desk.said = () => say(label.textContent);
  desks.push(desk);
}
const near = new IntersectionObserver(entries => entries.filter(e => e.isIntersecting).forEach(e => { near.unobserve(e.target); mount(e.target); }), { rootMargin: '400px' });
$$('[data-desk]').forEach(figure => near.observe(figure));

// Control-Option shortcuts drive the screen in view, as on the landing page.
addEventListener('keydown', ev => {
  const middle = d => { const r = d.figure.getBoundingClientRect(); return Math.abs(r.top + r.bottom - innerHeight); };
  const desk = used?.seen ? used : desks.filter(d => d.seen).sort((a, b) => middle(a) - middle(b))[0];
  if (!desk || dialog.open) return;
  if (!(ev.ctrlKey && ev.altKey)) {
    if (desk.yours && !ev.target.closest('a, button, summary, input, pre') && desk.controller.pressInOverview(ev.code)) { desk.said(); ev.preventDefault(); }
    return;
  }
  if (ev.key === 'Control' || ev.key === 'Alt') { if (!ev.repeat) desk.controller.holdModifier(); return; }
  if (['Shift', 'Meta'].includes(ev.key)) return;
  // Only Defi's own shortcuts: any other one goes on to the browser and the system.
  if (desk.send({ code: ev.code, shift: ev.shiftKey, cmd: ev.metaKey })) { desk.take(); desk.said(); ev.preventDefault(); }
});
addEventListener('keyup', ev => { if (['Control', 'Alt'].includes(ev.key)) desks.forEach(d => { if (d.yours || !d.playing) d.controller.hideSheet(); d.controller.release(); }); });
