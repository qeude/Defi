# Defi landing-page design

Warm black, heavy type, and the product shown large in rounded frames. Every
picture on the page is Defi itself: the real desk, real app icons, a capture
of its Settings, its cheatsheet and its menu bar item.

The background is a warm black (`#0f0f10`), cards one step lighter
(`#161617`) with a hairline inset border, ink an off-white (`#f3f2ef`) and
secondary text a warm grey (`#97938c`). The headline is one color. Color comes
from the product: the desk's blue wallpaper, the app icons, and one tint per
bento card, faint behind its illustration; the 120 fps card alone is violet.
[Allo](https://allo.joshpuckett.me/) sets headings at 800 with tight tracking
and text at 500, its roundness axis at 0 everywhere. IBM Plex Mono sets
commands and code. The white button is the primary action; soft grey buttons
are secondary.

1. Navigation: icon, wordmark and version, Docs, FAQ, GitHub and Download. It floats
   over a progressive blur, strongest at the top and fading out under the bar.
2. Hero: “Endless screens / On the one you have”, the app icon closing the
   second line, slightly askew; it turns a little towards the pointer.
   One sentence under it says what Defi is, in the words people search for.
   Download for Mac and the Homebrew command with
   its copy button, then the interactive desk in a rounded frame (see
   README.md), then five tabs that drive it: scrolling, Overview, widths,
   workspaces, and last the cheatsheet, to invite a try. Each tab names its
   shortcut, and a bar under it fills while it shows. The desk and its tabs
   fit one screen under the nav; a short window gets a wider desk.
   On phones the tabs scroll sideways, one at a time.
3. Built for the Mac: a three-column bento of cards of different spans, each
   a title, one line, and an illustration that bleeds off the card's edge:
   120 fps (a window gliding with Defi's spring, drawn like a stroboscope),
   recent windows switcher (`⌃⌥⇥` with miniature window previews), app rules
   (a capture of Settings › App Rules), the trackpad swipe, stacked and tabbed
   columns (Defi's left icon rail toggling full-height tabs and vertical stacks),
   an agent editing `config.toml`, the menu bar item, a MacBook and a Studio
   Display each with its own layout. A small card says Defi is MIT-licensed,
   and a grid of eight more features closes the section, from drag to reorder
   and Scratchpad to “Gone in one command”.
4. FAQ, “Fair questions”: answers open with a spring.
5. Closing: “Always room for one more window”, the two install actions, then
   the footer over Defi's columns drawn as light, which rise as the page ends
   and scroll sideways in a loop.

Motion uses one spring curve, `--x-bounce` (a CSS `linear()` overshoot). The
headline's letters are tossed in one by one and land at a slight angle, the
icon last; the buttons and the desk follow. Below the hero, headings, cards
and grid items only fade up a little as they first come into view. The card
illustrations loop while on screen, and each grid icon plays its gesture once
per hover. Reduced motion shows everything at rest.

The documentation keeps the same colors and type, set for reading: text at 17 px
in lines of 75 characters at most, pages on the left, the page's outline on the right.
Secondary text is 15 px, never under 13. Its one accent is `#7FC8FF`,
the color Defi draws around the focused window. The current page wears that border, and it slides to the next page as focus does between
windows. Features are shown on the live desk, which says what each shortcut does as it
plays, can be paused or stepped, stops after two loops, and is yours at the first click.
Settings and commands are entries with their own link, never wide tables.

Under 900 px the bento becomes one column. The fake apps inside the desk are
hidden from assistive technology.
