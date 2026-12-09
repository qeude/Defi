# Defi landing media

The page uses no recording: the hero is the interactive preview in `desk.js`,
and the bento cards are drawn in HTML by `main.js`.

`media/app-rules.jpg` (1264 × 972) is a crop of a Retina capture of
Settings › App Rules in Dark Mode, taken on 8 December 2026 from the installed
build on the maintainer's Mac, with its real rules. The card shows its top
left at the size Settings draws it.

`og.jpg` (1200 × 630) is the link preview image declared in `index.html`. It
is drawn, not captured: the icon, the wordmark and the tagline above a Mac
screen on the desk's wallpaper, holding three empty glass windows with the
real Ghostty, Xcode and Safari icons from `icons/`, and dimmed Notes and Music
windows past its edges. Real window content is unreadable at preview size, so
the windows carry only their app icons. It was rendered in headless Chromium
at 2x and downscaled. Its URLs are absolute, so they
must change if the site moves to another domain.

The film for the README and social media (not on the site) is one continuous
shot in the landing's art direction: 51 s, 1920 × 1080, H.264 two-pass with
a deep electro track synthesized for it on the film's beat grid, at 120 fps
(README) and 60 fps (X).
It is not footage: it is rendered frame by frame from real window pictures,
with Defi's column widths, stacks, Overview rows and spring (stiffness 800),
every key press on the music's beat grid. Two terminal pictures draw real
command output (`git log`, `ls`), and the second display reuses windows from
the first. The scene, renderer and pictures live outside the repository in
`~/.t3/defi-motion8`.
