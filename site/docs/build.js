// Builds the documentation: each page in pages/ is short Markdown that pulls its reference sections from
// CONFIGURATION.md, README.md and contrib/, so every option is described once. An unused section, a broken link
// or an unknown page fails the build.
import { execFileSync } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { Marked } from 'marked';

const site = resolve(import.meta.dirname, '..');
const repo = resolve(site, '..');
const blob = 'https://github.com/qeude/Defi/blob/main';
const origin = 'https://getdefi.app';

export const NAV = [
  ['Get started', ['index', 'installation', 'first-steps', 'shortcuts', 'switching']],
  ['Using Defi', ['columns', 'workspaces', 'overview', 'floating', 'mouse-and-trackpad', 'displays']],
  ['Configuration', ['config-file', 'layout', 'app-rules', 'keyboard', 'appearance', 'menu-bar', 'defaults']],
  ['Automation', ['commands', 'cli', 'event-stream', 'sketchybar']],
  ['Compare', ['mac-window-managers', 'scrolling-window-managers', 'niri-for-mac', 'aerospace-alternative', 'yabai-alternative']],
  ['Help', ['troubleshooting', 'legal']],
];
const slugs = NAV.flatMap(([, pages]) => pages);
const pathOf = slug => (slug === 'index' ? '/docs/' : `/docs/${slug}/`);

const escape = s => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
const plain = html => html.replace(/<span class="d-sr">.*?<\/span>/g, '').replace(/<[^>]+>/g, '').replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, '&').replace(/\s+/g, ' ').trim();
// The same slug GitHub gives a heading, so links written for GitHub resolve here too.
const slugify = s => s.toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, '').trim().replace(/\s/g, '-');

// Splits a Markdown file into { slug: body }, one entry per heading, without the text of its subsections.
export function sections(markdown) {
  const out = {};
  let id = '', fenced = false;
  for (const line of markdown.split('\n')) {
    if (line.startsWith('```')) fenced = !fenced;
    const heading = !fenced && line.match(/^#{1,6} (.+)/);
    if (heading) out[id = slugify(heading[1])] = '';
    else if (id) out[id] += `${line}\n`;
  }
  return out;
}

const chars = { left: '←', right: '→', up: '↑', down: '↓', return: 'Return', tab: 'Tab', space: 'Space', home: 'Home', end: 'End', pageup: 'Page Up', pagedown: 'Page Down', minus: '−', equal: '=', leftbracket: '[', rightbracket: ']', semicolon: ';', quote: "'", backslash: '\\', comma: ',', period: '.', slash: '/', grave: '`', '<arrow>': '←↑↓→', cmd: '⌘', shift: '⇧', alt: '⌥', ctrl: '⌃' };
const spoken = { cmd: 'Command', shift: 'Shift', alt: 'Option', ctrl: 'Control', pageup: 'Page Up', pagedown: 'Page Down', leftbracket: 'Left Bracket', rightbracket: 'Right Bracket', grave: 'Backtick', '<arrow>': 'an arrow key' };
const keysOf = accelerator => accelerator.replace(/^mod(?=-|$)/, 'ctrl-alt').split('-');
const symbols = accelerator => keysOf(accelerator).map(k => chars[k] ?? k.toUpperCase()).join('');
// Screen readers hear the names of the keys; the caps are drawn for everyone else.
export function chord(accelerator) {
  const keys = keysOf(accelerator);
  return `<span class="d-chord"><span class="d-sr">${keys.map(k => spoken[k] ?? k[0].toUpperCase() + k.slice(1)).join(' ')}</span>${keys.map(k => `<kbd aria-hidden="true">${escape(chars[k] ?? k.split('/').map(c => c.toUpperCase()).join(' '))}</kbd>`).join('')}</span>`;
}

// Drawings, called by `<!-- figure: name -->`: panels with a caption each, which stack on a phone.
const panels = (kind, label, list) => `<figure class="d-figure ${kind}" role="img" aria-label="${label}">${list.map(([art, caption]) => `<div>${art}<p>${caption}</p></div>`).join('')}</figure>`;
const svg = (w, h, art) => `<svg viewBox="0 0 ${w} ${h}">${art}</svg>`;
const box = (x, y, w, h, kind = '', r = 8) => `<rect x="${x}" y="${y}" width="${w}" height="${h}" rx="${r}" class="${kind}"/>`;
// The marks of the menu bar item as MenuBar.swift draws them: dev is active, web has windows, 3 is empty.
const marks = (shape, style) => `<span class="mb ${shape} ${style}">${['dev', 'web', '3'].map((name, i) => `<i class="${['on', '', 'none'][i]}">${shape === 'circle' ? i + 1 : name}</i>`).join('')}</span>`;
const FIGURES = {
  staircase: panels('two', 'Left, two displays side by side, as you arranged them. Right, the same two while Defi runs: the second one starts where the first one ends, so they touch only at a corner.', [
    [svg(280, 150, box(14, 38, 124, 74) + box(142, 38, 124, 74)), 'Your arrangement'],
    [svg(280, 150, box(14, 6, 124, 68, 'on') + box(142, 76, 124, 68, 'on')), 'While Defi runs'],
  ]),
  marks: `<figure class="d-figure marks" role="img" aria-label="The four indicators, dot, pill, box and circle, with inactive workspaces filled, then outlined. The active workspace is solid, one with windows is dimmer, and an empty one is the faintest."><b></b><b>filled</b><b>outlined</b>${['dot', 'pill', 'box', 'circle'].map(shape => `<b>${shape}</b>${marks(shape, 'filled')}${marks(shape, 'outlined')}`).join('')}</figure>`,
  columns: panels('two', 'Left, a strip of five columns, with the screen framed around the second, third and fourth. The third holds the focus. Right, the menu bar item: one bar per column, with the same frame.', [
    [svg(280, 110, box(4, 30, 40, 50, 'off', 5) + box(50, 30, 52, 50, '', 5) + box(108, 30, 76, 50, 'on', 5) + box(190, 30, 40, 23, '', 5) + box(190, 57, 40, 23, '', 5) + box(236, 30, 40, 50, 'off', 5) + box(45, 24, 190, 62, 'view', 8)), 'The strip, and your screen'],
    [svg(280, 110, box(66, 31, 20, 48, 'b28', 6) + box(94, 31, 26, 48, 'b55', 6) + box(128, 31, 38, 48, 'b100', 6) + box(174, 31, 20, 22, 'b55', 6) + box(174, 57, 20, 22, 'b55', 6) + box(202, 31, 20, 48, 'b28', 6) + box(88, 22, 112, 66, 'frame', 12)), 'The same in the menu bar'],
  ]),
  borders: panels('three', 'Three pictures of a focused window between two others. Outside: the border sits around the window. Inside: the border covers the edge of the window. Dimmed: the other windows are darker.', [
    [svg(200, 120, box(-40, 16, 84, 88, 'win') + box(58, 16, 84, 88, 'win') + box(156, 16, 84, 88, 'win') + box(55, 13, 90, 94, 'ring', 11)), '<code>"outside"</code>'],
    [svg(200, 120, box(-40, 16, 90, 88, 'win') + box(55, 16, 90, 88, 'win') + box(150, 16, 90, 88, 'win') + box(58, 19, 84, 82, 'ring', 5)), '<code>"inside"</code>'],
    [svg(200, 120, box(-40, 16, 84, 88, 'win dim') + box(58, 16, 84, 88, 'win') + box(156, 16, 84, 88, 'win dim') + box(55, 13, 90, 94, 'ring', 11)), '<code>inactive_dim</code> above 0'],
  ]),
};

const RULES = {
  toml: [['c', /#.*/], ['h', /^\s*\[\[?.*?\]\]?(?=\s*(?:#|$))/m], ['k', /^\s*(?:"[^"]*"|[\w.-]+)(?=\s*=)/m], ['s', /"[^"]*"/], ['n', /\b(?:true|false|-?\d[\d.]*)\b/]],
  sh: [['c', /(?<=^|\s)#.*/m], ['s', /"[^"]*"|'[^']*'/], ['k', /^\s*(?:[\w./~-]+)/m], ['n', /(?<=\s)--?[\w-]+/]],
  json: [['k', /"[^"]*"(?=\s*:)/], ['s', /"[^"]*"/], ['n', /\b(?:true|false|null|-?\d[\d.]*)\b/]],
};
export function highlight(code, lang) {
  const rules = RULES[lang];
  if (!rules) return escape(code);
  const all = new RegExp(rules.map(([, re]) => `(${re.source})`).join('|'), 'gm');
  let html = '', at = 0;
  for (const m of code.matchAll(all)) {
    html += `${escape(code.slice(at, m.index))}<i class="t-${rules[m.slice(1).findIndex(g => g !== undefined)][0]}">${escape(m[0])}</i>`;
    at = m.index + m[0].length;
  }
  return html + escape(code.slice(at));
}

const icons = {
  search: '<circle cx="7" cy="7" r="4.5"/><path d="m10.5 10.5 3 3"/>',
  copy: '<rect x="5.5" y="5.5" width="8" height="8" rx="2"/><path d="M10.5 3.5v-.5a1.5 1.5 0 0 0-1.5-1.5H4A2.5 2.5 0 0 0 1.5 4v5A1.5 1.5 0 0 0 3 10.500h.5"/>',
  menu: '<path d="M2.5 5h11M2.5 11h11"/>',
  close: '<path d="m4 4 8 8M12 4l-8 8"/>',
  play: '<path class="go" d="M5 3.200v9.600l7.500-4.800Z"/><path class="stop" d="M5.500 3.500v9M10.500 3.500v9"/>',
  prev: '<path d="M10 3.5 5.5 8l4.5 4.5"/>',
  next: '<path d="M6 3.5 10.5 8 6 12.5"/>',
  NOTE: '<circle cx="8" cy="8" r="6.2"/><path d="M8 7.300v3.700M8 5v.100"/>',
  TIP: '<path d="M6 13.500h4M5.5 10.500a4.3 4.3 0 1 1 5 0c-.5.4-.700.7-.700 1.200H6.200c0-.500-.200-.800-.700-1.200Z"/>',
};
const icon = name => `<svg aria-hidden="true" width="16" height="16" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">${icons[name]}</svg>`;

// `<!-- FILE.md#section -->` pulls in a section, `<!-- FILE.md -->` a whole file below its title.
// `<!-- search: words -->` adds search words to the heading above it.
// `options-last "Title"` moves the section's example and table under a heading at its end.
const INCLUDE = /^<!-- ([\w./-]+\.md)(?:#([\w-]+))?(?: options-last "(.+)")? -->$/gm;

export function buildDocs() {
  const files = {}, used = new Set(), anchors = {};
  const file = name => (files[name] ??= readFileSync(resolve(repo, name), 'utf8'));
  const include = (_, name, id, last, offset, page) => {
    let body = id ? sections(file(name))[id] : file(name).replace(/^# .*\n/, '');
    if (body === undefined) throw new Error(`docs: no section #${id} in ${name}`);
    used.add(`${name}#${id ?? ''}`);
    if (last) body = body.replace(/^([\s\S]*?)(```toml\n[\s\S]*?```\n\n(?:\|.*\n)+)([\s\S]*)$/, (_, before, options, after) => `${before}${after.trim()}\n\n**${last}**\n\n${options}`);
    // A line that is only bold text is a heading in all but name: it gets an anchor and a place in the outline.
    body = body.replace(/^\*\*(.+)\*\*$/gm, `${/^## /m.test(page.slice(0, offset)) ? '###' : '##'} $1`);
    return `<!-- at ${name}#${id ?? ''} -->\n\n${body.trim()}`;
  };

  const pages = slugs.map(slug => {
    const source = readFileSync(resolve(site, `docs/pages/${slug}.md`), 'utf8');
    // `seo` replaces the title in search results, where the page stands without the site around it.
    const [, title, seo, description, body] = source.match(/^---\ntitle: (.+)\n(?:seo: (.+)\n)?description: (.+)\n---\n([\s\S]*)$/) ?? [];
    if (!body) throw new Error(`docs: ${slug}.md needs a title and a description`);
    return { slug, title, seo, description, path: pathOf(slug), file: body.match(INCLUDE) ? '' : `site/docs/pages/${slug}.md`, markdown: body.replace(INCLUDE, include).trim() };
  });

  // First pass: render, collecting each page's outline, search entries and the place of every included section.
  for (const page of pages) {
    const ids = new Set(), toc = [], search = [{ id: '', heading: '', text: page.description }];
    let last = '', section = search[0], outer; // the entry that following text belongs to
    const unique = base => { let id = base, n = 1; while (ids.has(id)) id = `${base}-${n++}`; ids.add(id); return id; };
    const inline = tokens => marked.Parser.parseInline(tokens);
    const marked = new Marked({
      renderer: {
        heading({ tokens, depth }) {
          const html = this.parser.parseInline(tokens);
          const id = last = unique(slugify(plain(html)));
          if (depth <= 3) toc.push({ id, html: html.replace(/<\/?a[^>]*>/g, ''), depth });
          search.push(section = { id, heading: plain(html), text: '' });
          return `<h${depth} id="${id}"><a class="d-anchor" href="#${id}">${html.replace(/<\/?a[^>]*>/g, '')}</a></h${depth}>\n`;
        },
        paragraph({ tokens }) {
          const html = this.parser.parseInline(tokens);
          section.text += ` ${plain(html).replace(/^\[!\w+\] /, '')}`;
          return `<p>${html}</p>\n`;
        },
        listitem(item) { if (!item.loose) section.text += ` ${plain(this.parser.parse(item.tokens))}`; return false; },
        // A short name stays on one line; only long paths may wrap.
        codespan({ text }) { return `<code${text.length < 32 ? ' class="nb"' : ''}>${escape(text)}</code>`; },
        code({ text, lang: info = '' }) {
          const [lang, named] = info.split(' ');
          const title = named ?? (lang === 'toml' ? 'config.toml' : lang === 'sh' ? 'Terminal' : lang);
          return `<div class="d-code"><div class="d-code-bar"><span>${title}</span><button type="button" data-copy-code>${icon('copy')}<span class="copy-label">Copy</span></button></div><pre data-scroll="${title}"><code>${highlight(text, lang)}</code></pre></div>\n`;
        },
        blockquote({ tokens, raw }) {
          const kind = raw.match(/\[!(NOTE|TIP)\]/)?.[1];
          const html = this.parser.parse(tokens);
          return kind ? `<div class="d-note" role="note">${icon(kind)}<div>${html.replace(/\[!(NOTE|TIP)\]\s*/, '')}</div></div>\n` : `<blockquote>${html}</blockquote>\n`;
        },
        html({ text }) {
          if (text.startsWith('</details>') && outer) { section = outer; outer = null; }
          const at = text.match(/^<!-- at (\S+) -->/);
          if (at) { anchors[at[1]] = { page, id: last }; return ''; }
          const fold = text.match(/<summary>(.*?)<\/summary>/);
          if (fold) {
            const id = unique(slugify(plain(fold[1])));
            outer = section;
            search.push(section = { id, heading: plain(fold[1]), text: '', fold: true });
            return text.replace('<details>', `<details id="${id}">`);
          }
          const desk = text.match(/^<!-- desk: (.+?) -->/);
          if (desk) {
            const [loop, setup = ''] = desk[1].split('|').reverse().map(s => s.trim());
            return `<div class="d-desk" data-desk="${loop}" data-setup="${setup}"><div class="desk" tabindex="0" role="application" aria-label="Live Defi demo. Use the Next button below, or Control-Option shortcuts."></div><div class="d-cast"><span class="d-cast-keys" data-keys aria-hidden="true"></span><p><b data-label>Live demo</b><code data-command></code></p><span class="d-cast-count" data-count></span><span class="d-cast-go"><button type="button" data-next>Next</button><button type="button" data-play>${icon('play')}<span>Play</span></button></span></div></div>\n`;
          }
          if (text.startsWith('<!-- shortcuts -->')) return shortcuts();
          const figure = text.match(/^<!-- figure: (\w+) -->/);
          if (figure) return FIGURES[figure[1]];
          // Other words a reader may search this place by.
          const also = text.match(/^<!-- search: (.+) -->/);
          if (also) { section.also = also[1]; return ''; }
          return text.replace(/\{([\w<>/-]+)\}/g, (_, keys) => chord(keys));
        },
        text(token) { return token.tokens ? this.parser.parseInline(token.tokens) : token.text.replace(/\{((?:mod|cmd|ctrl|alt|shift)[\w<>/-]*)\}/g, (_, keys) => chord(keys)); },
        table(token) {
          const cell = c => this.parser.parseInline(c.tokens);
          const head = token.header.map(c => c.text);
          const rows = token.rows.map(r => r.map(cell));
          const entry = (id, name, text, keys = '') => { search.push({ id, heading: plain(name), text, group: section.heading, keys: [...keys.matchAll(/<code[^>]*>(.*?)<\/code>/g)].map(m => plain(m[1])) }); };
          if (head[0] === 'Setting') return `<div class="d-opts">${rows.map(([name, fallback, values, text]) => {
            const id = unique(slugify(`${last}-${plain(name).split(',')[0]}`));
            entry(id, name, plain(text));
            return `<div class="d-opt" id="${id}"><div class="d-opt-head"><a href="#${id}">${name}</a><span>${/unset/.test(fallback) ? 'Unset by default' : `Default ${fallback}`}</span></div><p>${text}</p>${plain(values) === 'boolean' ? '' : `<p class="d-opt-values">Accepts ${values}</p>`}</div>`;
          }).join('')}</div>\n`;
          if (head[0] === 'Command' || head[0] === 'Option') return `<div class="d-opts">${rows.map(([name, text, keys = '']) => {
            const id = unique(slugify(plain(name).split(/[ |<[]/)[0]));
            entry(id, name, plain(text), keys);
            return `<div class="d-opt d-cmd" id="${id}"><div class="d-opt-head"><a href="#${id}">${name}</a>${keyed(keys)}</div><p>${text}</p></div>`;
          }).join('')}</div>\n`;
          section.text += ` ${rows.flat().map(plain).join(' ')}`;
          return `<div class="d-table" data-scroll="Table"><table${token.header.length > 2 ? ' class="d-wide"' : ''} role="table"><thead role="rowgroup"><tr role="row">${token.header.map(c => `<th role="columnheader">${cell(c)}</th>`).join('')}</tr></thead><tbody role="rowgroup">${rows.map(r => `<tr role="row">${r.map((c, i) => `<td role="cell" data-head="${escape(plain(cell(token.header[i])))}">${c}</td>`).join('')}</tr>`).join('')}</tbody></table></div>\n`;
        },
      },
    });
    const keyed = html => (!html || html === 'unset' ? '' : `<span class="d-keys">${html.split(/[,;] /).map(way => `<span>${way.replace(/<code[^>]*>(.*?)<\/code>/g, (_, k) => chord(plain(k)))}</span>`).join('')}</span>`);
    // The bound rows of every command table, grouped as CONFIGURATION.md groups them.
    page.shortcuts = '';
    const shortcuts = () => sections(file('CONFIGURATION.md')).commands.split(/^\*\*(?=[^*\n]+\*\*$)/m).slice(1).map(group => {
      const [title] = group.split('**');
      const table = marked.lexer(group).find(t => t.type === 'table');
      const rows = table.rows.filter(r => r[2].text !== 'unset');
      if (!rows.length) return '';
      const id = last = unique(slugify(title));
      page.shortcuts += `## ${title}\n\n| Shortcut | What it does |\n| --- | --- |\n${rows.map(r => `| ${r[2].text.replace(/`([^`]+)`/g, (_, k) => symbols(k))} | ${r[1].text} |`).join('\n')}\n\n`;
      toc.push({ id, html: title, depth: 2 });
      search.push({ id, heading: title, text: rows.map(r => plain(marked.parseInline(r[1].text))).join(' '), keys: rows.flatMap(r => [...r[2].text.matchAll(/`([^`]+)`/g)].map(m => m[1])) });
      return `<h2 id="${id}"><a class="d-anchor" href="#${id}">${title}</a></h2><div class="d-shortcuts">${rows.map(r => `<div><p>${marked.parseInline(r[1].text)}</p>${keyed(marked.parseInline(r[2].text))}</div>`).join('')}</div>`;
    }).join('');
    // A list of links after `<!-- cards -->` becomes cards.
    const tokens = marked.lexer(page.markdown.replace(/^<!-- cards -->\n((?:- .+\n)+)/m, (_, list) => `<div class="d-cards">\n${list.replace(/^- \[(.+?)\]\((.+?)\): (.+)$/gm, '<a href="$2"><b>$1</b>$3</a>')}</div>\n`));
    // The first `defi` command of a page tells how to make it work in a new terminal.
    let depth = 0;
    const bare = ['cli', 'troubleshooting', 'legal'].includes(page.slug) ? -1 : tokens.findIndex(t => {
      if (t.type === 'html') depth += (t.raw.match(/<details/g) ?? []).length - (t.raw.match(/<\/details/g) ?? []).length;
      return !depth && (t.type === 'code' ? t.lang?.startsWith('sh') && /^defi /m.test(t.text) : ['paragraph', 'list', 'table'].includes(t.type) && /`defi [a-z]/.test(t.raw));
    });
    if (bare >= 0) tokens.splice(bare + 1, 0, ...marked.lexer('<!-- hint -->\n\nIf Terminal does not know `defi`, [add it once](/docs/cli/).'));
    page.html = marked.parser(tokens).replace(/<!-- (hint|live) -->\s*<p>/g, '<p class="d-$1">');
    // Every command of the page by name, under its group.
    page.html = page.html.replace('<!-- names -->', () => [...Map.groupBy(search.filter(e => e.group), e => e.group)].map(([group, list]) => `<p class="d-names"><b>${group}</b>${list.map(e => [e, e.heading.split(/ [|/] | /)[0]]).map(([e, name], _, all) => `<a href="#${e.id}">${escape(all.filter(o => o[1] === name).length > 1 ? e.heading : name)}</a>`).join('')}</p>`).join(''));
    // Shortcuts read as keys everywhere but on the page that teaches how to write them.
    if (page.slug !== 'keyboard') page.html = page.html.replace(/<code class="nb">(mod-[^<]+?)<\/code>/g, (_, keys) => chord(keys.replace(/&lt;/g, '<').replace(/&gt;/g, '>')));
    Object.assign(page, { ids, toc, search });
  }

  for (const id of Object.keys(sections(file('CONFIGURATION.md')))) {
    if (id !== 'configuration' && !used.has(`CONFIGURATION.md#${id}`)) throw new Error(`docs: CONFIGURATION.md#${id} is on no page`);
  }

  // Second pass: links. GitHub anchors go to the page that shows the section, other repository files to GitHub.
  const relative = (from, to) => `${from.slug === 'index' ? './' : '../'}${to.slug === 'index' ? '' : `${to.slug}/`}`;
  for (const page of pages) {
    const link = href => {
      if (/^(https?:|mailto:)/.test(href)) return href;
      const own = href.match(/^\/docs\/(?:([\w-]+)\/)?(?:#(.+))?$/);
      if (own) {
        const to = pages.find(p => p.slug === (own[1] ?? 'index'));
        if (!to || (own[2] && !to.ids.has(own[2]))) throw new Error(`docs: ${page.slug} links to ${href}, which does not exist`);
        return relative(page, to) + (own[2] ? `#${own[2]}` : '');
      }
      const [name, id] = href.replace(/^(\.\.\/)+/, '').split('#');
      if (!name && page.ids.has(id)) return href;
      const at = anchors[`${name || 'CONFIGURATION.md'}#${id ?? ''}`];
      if (at) return at.page === page ? `#${at.id || 'main'}` : relative(page, at.page) + (at.id && `#${at.id}`);
      if (!name || !existsSync(resolve(repo, name))) throw new Error(`docs: ${page.slug} links to ${href}, which does not exist`);
      return `${blob}/${name}${id ? `#${id}` : ''}`;
    };
    page.html = page.html.replace(/href="([^"]*)"/g, (_, href) => `href="${link(href)}"`)
      // A full stop or comma never starts a line on its own after a key or a name.
      .replace(/<code class="nb">[^<]*<\/code>[.,:;)]+/g, '<span class="nb">$&</span>')
      .replace(/<span class="d-chord">(?:<span class="d-sr">[^<]*<\/span>)(?:<kbd[^>]*>[^<]*<\/kbd>)+<\/span>[.,:;)]/g, '<span class="nb">$&</span>');
    page.md = markdownOf(page, href => new URL(link(href), origin + page.path).href);
  }

  const index = pages.flatMap(p => p.search.map(({ id, heading, text, group, keys, also, fold }) => ({ u: `${p.slug === 'index' ? '' : `${p.slug}/`}${id ? `#${id}` : ''}`, p: p.title, h: heading, t: text.trim(), g: group || undefined, k: keys?.length ? keys : undefined, a: also, f: fold })));
  return { pages, index };
}

const template = readFileSync(resolve(site, 'docs/page.html'), 'utf8');
export function renderPage(page, pages) {
  const at = pages.indexOf(page), prev = pages[at - 1], next = pages[at + 1];
  const root = page.slug === 'index' ? './' : '../';
  const to = p => `${root}${p.slug === 'index' ? '' : `${p.slug}/`}`;
  const outline = page.toc.map(({ id, html, depth }) => `<a class="l${depth}" href="#${id}">${html}</a>`).join('');
  const values = {
    title: escape(page.seo ? `${page.seo} | Defi` : page.slug === 'index' ? 'Defi documentation' : `${page.title} | Defi documentation`),
    breadcrumbs: JSON.stringify({ '@context': 'https://schema.org', '@type': 'BreadcrumbList', itemListElement: [['Defi', '/'], ['Documentation', '/docs/'], ...(page.slug === 'index' ? [] : [[page.title, page.path]])].map(([name, path], i) => ({ '@type': 'ListItem', position: i + 1, name, item: origin + path })) }),
    description: escape(page.description),
    url: origin + page.path,
    root,
    home: `${root}../`,
    version: readFileSync(resolve(site, 'index.html'), 'utf8').match(/<small>(.*?)<\/small>/)[1],
    h1: page.title,
    lead: escape(page.description),
    group: NAV.find(([, list]) => list.includes(page.slug))[0],
    nav: NAV.map(([group, list]) => `<div><p>${group}</p>${list.map(slug => pages.find(p => p.slug === slug)).map(p => `<a href="${to(p)}"${p === page ? ' aria-current="page"' : ''}>${p === page ? '<i></i>' : ''}<span>${p.title}</span></a>`).join('')}</div>`).join(''),
    toc: outline ? `<p>On this page</p>${outline}` : '',
    tocMobile: outline ? `<details class="d-toc-m"><summary>On this page</summary>${outline}</details>` : '',
    content: page.html,
    pager: `${prev ? `<a rel="prev" href="${to(prev)}">${icon('prev')}<span><small>Previous</small>${prev.title}</span></a>` : '<i></i>'}${next ? `<a rel="next" href="${to(next)}"><span><small>Next</small>${next.title}</span>${icon('next')}</a>` : ''}`,
    edit: `https://github.com/qeude/Defi/edit/main/site/docs/pages/${page.slug}.md`,
    search: icon('search'), copy: icon('copy'), menu: icon('menu'), close: icon('close'),
  };
  return template.replace(/\{\{(\w+)\}\}/g, (_, key) => values[key]);
}

// The day a page last changed, in UTC. None in a shallow clone, which would date every page from its only commit,
// and none for a page that pulls in other files: most of their changes land on another page.
const git = (...args) => { try { return execFileSync('git', args, { cwd: repo, encoding: 'utf8', env: { ...process.env, TZ: 'UTC' }, stdio: ['ignore', 'pipe', 'ignore'] }).trim(); } catch { return ''; } };
const changed = file => (file && git('rev-parse', '--is-shallow-repository') === 'false' ? git('log', '-1', '--format=%cd', '--date=format-local:%Y-%m-%d', '--', file) : '');
const sitemap = pages => `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${[['/', 'site/index.html'], ...pages.map(p => [p.path, p.file])].map(([path, file]) => {
  const day = changed(file);
  return `  <url><loc>${origin}${path}</loc>${day && `<lastmod>${day}</lastmod>`}</url>`;
}).join('\n')}\n</urlset>\n`;

// https://llmstxt.org: an index of the Markdown copies, for language models.
const llms = pages => `# Defi

> Defi is a free, open-source scrolling tiling window manager for macOS, inspired by Niri. It lays windows out as columns on a strip that scrolls sideways, so opening a window never shrinks the others.

Defi is a native Mac app and has nothing to do with decentralized finance. It needs macOS 15.4 or later on Apple Silicon, works with System Integrity Protection on, and is in beta. Install it with \`brew install --cask qeude/tap/defi\`. Source: https://github.com/qeude/Defi

${NAV.map(([group, list]) => `## ${group}\n\n${list.map(slug => pages.find(p => p.slug === slug)).map(p => `- [${p.title}](${origin}${p.path}index.md): ${p.description}`).join('\n')}`).join('\n\n')}
`;

export default function docs() {
  const fileOf = page => resolve(site, `.${page.path}index.html`);
  let built;
  return {
    name: 'defi-docs',
    config: () => ({ build: { rolldownOptions: { input: [resolve(site, 'index.html'), ...slugs.map(slug => resolve(site, `.${pathOf(slug)}index.html`))] } } }),
    buildStart() { built = buildDocs(); },
    resolveId(id) { return built?.pages.some(p => fileOf(p) === id) ? id : undefined; },
    load(id) { const page = built?.pages.find(p => fileOf(p) === id); return page && renderPage(page, built.pages); },
    // Fonts asked for with the page arrive before the text would move.
    transformIndexHtml: { order: 'post', handler: (_, { path, bundle }) => (path.startsWith('/docs/') && bundle ? Object.keys(bundle).filter(f => f.endsWith('.woff2')).map(f => ({ tag: 'link', attrs: { rel: 'preload', as: 'font', type: 'font/woff2', crossorigin: '', href: `${'../'.repeat(path.split('/').length - 2)}${f}` }, injectTo: 'head' })) : []) },
    generateBundle() {
      this.emitFile({ type: 'asset', fileName: 'docs/search.json', source: JSON.stringify(built.index) });
      for (const p of built.pages) this.emitFile({ type: 'asset', fileName: `${p.path.slice(1)}index.md`, source: p.md });
      this.emitFile({ type: 'asset', fileName: 'llms.txt', source: llms(built.pages) });
      this.emitFile({ type: 'asset', fileName: 'sitemap.xml', source: sitemap(built.pages) });
    },
    configureServer(server) {
      server.watcher.add([resolve(repo, 'CONFIGURATION.md'), resolve(repo, 'README.md'), resolve(repo, 'contrib'), resolve(site, 'docs/pages')]);
      server.watcher.on('change', path => { if (path.endsWith('.md')) server.ws.send({ type: 'full-reload' }); });
      server.middlewares.use(async (req, res, next) => {
        const url = req.url.split('?')[0];
        if (!url.startsWith('/docs/')) return next();
        try {
          const { pages, index } = buildDocs();
          if (url === '/docs/search.json') return res.end(JSON.stringify(index));
          const page = pages.find(p => p.path === url || `${p.path}index.md` === url);
          if (!page) return next();
          if (url.endsWith('.md')) return res.end(page.md);
          res.setHeader('Content-Type', 'text/html; charset=utf-8');
          res.end(await server.transformIndexHtml(url, renderPage(page, pages)));
        } catch (error) { next(error); }
      });
    },
  };
}

// The page as Markdown, for the Copy page button: demos out, shortcuts as a table, links absolute.
const markdownOf = (page, link) => {
  let fenced = false;
  const body = page.markdown.replace('<!-- shortcuts -->', () => page.shortcuts).replace(/^<!--.*-->\n*/gm, '').split('\n').map(line => {
    if (line.startsWith('```')) fenced = !fenced;
    if (fenced) return line;
    return line.replace(/\]\(([^)\s]+)\)/g, (_, href) => `](${link(href)})`).replace(/\{((?:mod|cmd|ctrl|alt|shift)[\w<>/-]*)\}/g, (_, keys) => symbols(keys));
  }).join('\n');
  return `# ${page.title}\n\n${page.description}\n\n${body}\n`;
};
