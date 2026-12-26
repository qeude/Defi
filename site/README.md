# getdefi.app

The landing page and, under `/docs/`, the documentation.

The landing is one page: a hero over Defi's interactive desk, feature tabs that drive it, a
bento grid of features, the FAQ and a closing install action.

```sh
cd site
npm ci
npm run dev -- --port 5173
```

Open `http://localhost:5173/`.

```sh
npm run build
npm run preview
```

The build creates `site/dist/` with relative asset URLs, suitable for a static
host or repository subpath. Pushes to `main` that touch `site/` or a file the
documentation reads are published to
GitHub Pages by `.github/workflows/site.yml`.

- `index.html` holds the whole page as plain HTML, so it paints before any
  script runs. The version beside the wordmark is written by hand; the release workflow
  refuses a stable tag until it matches the major and minor version.
- `main.js` mounts the desk, fills the illustrations of the bento cards, runs
  the feature tabs, the copy buttons, the FAQ's spring, the headline's entrance
  and the reveals on scroll.
- `desk.js` is the interactive preview: a Mac 900 points tall and at least 1440 wide, in dark mode,
  drawn in HTML at real size and scaled to fit. It uses Defi's built-in
  defaults: 8 pt gaps, a 4 pt border outside the focused window (drawn in white rather than the app default `#7FC8FF`),
  widths cycling through 0.33, 0.5, 0.66 and 0.8, scrolling only as far as
  needed (`center_focused_column = "never"`), one empty trailing workspace, an
  Overview drawn like OverviewView (zoom 0.5, rows 28 pt apart on their
  wallpaper, titles inside the cards, "← N" pills, 0.22 s zoom and 0.16 s moves),
  and Defi's spring (mass 1, stiffness 800). The menu bar carries Defi's workspace item and menu, the Dock activates
  an app's window on its workspace, and holding Control-Option shows the cheatsheet.
  Every built-in Control-Option shortcut drives it while it is on screen, with
  no click needed, following DefiCore: columns, stacks (`J`/`K`, join with `;`
  and `'`, unjoin with `.`, consume/expel with `[` and `]`), tabbed columns
  (`W`, with the clickable left icon rail), floating windows (`V`), scratchpad
  (`S`), pinned columns (`P`), recent windows switcher (`Tab` with live window
  previews), widths, workspaces and 1–9; Command moves. The monitor shortcuts
  do nothing, as on a single display.
  In the Overview, plain arrows put the selected column at the row's left edge,
  the pills page a row by one column, cards drag into a stack, a new column,
  or a new workspace in the gap between rows,
  and Return or Escape close it.
- The preview opens on an ordinary crowded desktop; Defi then opens from
  Spotlight and the windows leave the pile for their columns and workspaces.
  The five tabs under it (scrolling, Overview, widths, workspaces, cheatsheet)
  then play their shortcuts on the desk in turn. A click or a Control-Option
  key gives the desk to the visitor and stops the tabs until one is picked.
  The desk is capped so it and the tabs fit one screen under the nav; a short
  window widens the desk's Mac instead of pushing the tabs off.
- Windows beyond the screen stay hidden, as Defi parks them: the desk shows
  only what the display would.
- `style.css` holds every style: the base and the desk first, then the page.
  Sizes inside the preview use container units. The page's motion uses one
  spring curve, `--x-bounce`.
- `icons/` holds the app icons the desk and the cards draw.

## Documentation

- `docs/pages/` holds one short Markdown file per page. A line such as
  `<!-- CONFIGURATION.md#pinned-columns -->` pulls in that section, so options
  and commands are described once, in `CONFIGURATION.md`. `README.md` and
  `contrib/` work the same way. `options-last "Title"` after the section name moves its
  example and options under a heading of their own, below the prose.
- `<!-- desk: KeyO KeyO -->` places the landing's interactive desk and loops those
  keys on it; `<!-- desk: setup | loop -->` plays the first keys once, unseen. A
  loop should end where it starts. `Hold` holds the modifier for the cheatsheet. `{mod-left}` draws a shortcut as keycaps.
- `<!-- cards -->` turns the list of links below it into cards,
  `<!-- search: words, other words -->` adds what readers call the heading above it, and
  `<!-- figure: name -->` draws one of `FIGURES`. `<!-- live -->` marks a paragraph about the
  demos, left out where they do not show, and `<!-- names -->` lists the page's commands. A page that runs `defi` commands gets a
  line on adding it to the terminal.
- `docs/build.js` is the Vite plugin that renders the pages, the search index, a
  Markdown copy of each page, `sitemap.xml` and `llms.txt`. An optional `seo` line under a page's
  title is its title in search results. The sitemap dates a page from its own
  file's history. After a deployment, `site.yml` sends the pages dated today to
  IndexNow, with the key in `public/`. The page order is `NAV`, at its top. The build fails when a section of `CONFIGURATION.md` is on no page, or a
  link leads nowhere, so a new section needs a place in `docs/pages/`.
- `docs/page.html` is the template, `docs/docs.js` and `docs/docs.css` the search,
  outline, copy buttons and styles, on top of `style.css`. `SAME`, in `docs.js`, lists the
  words search treats as equal.
- `public/404.html` answers wrong addresses, and sends its search to `/docs/?q=`. It is
  served from any depth, so its links are absolute.

Under reduced motion, or when `navigator.webdriver` is set, the headline shows
at once, the desk launches without its intro, the tabs do not advance and the
card illustrations hold still.

See [DESIGN.md](DESIGN.md), [MEDIA.md](MEDIA.md) and
[THIRD-PARTY.md](THIRD-PARTY.md).
