---
paths:
  - "site/**"
  - "scripts/screenshots.sh"
  - "agtermUITests/ScreenshotUITests.swift"
---

## Website

- `agterm.com` is the static `site/` directory on Cloudflare Pages with no build step or repository deploy
  config. Dashboard-owned wiring deploys every master push. Canonical URLs omit `.html` because Pages
  redirects with 308.
- Assets are self-hosted: CSS, latin woff2 fonts, WebP screenshots, 1200x630 social card, and favicons.
  Inline page styles started as a design-tool export but are edited in place; the export archive on the
  maintainer's Desktop no longer matches them, so never regenerate a page from it.
- The look is "Deep Blue", shared by all three pages and keyed to the app icon's blue: navy grounds
  (`#1b263a` page, `#212d44` panels, `#182234` recessed), text `#e9ede9` down to `#8a93a3`, periwinkle
  accent `#b4cdf2`, agterm's status colours unchanged (`--idle` stays `#6d8688`; `--fg4` is text, not status). Newsreader for h1/h2 and the wordmark, Hanken Grotesk for prose and UI, Fragment Mono for code.
  The index page's inline `<style>` owns its tokens (`:root`); docs and commands carry the same values inline.
- The owner rejected a flattened restyle as bland and primitive. Dark only, never near-black (no ground
  darker than `#182234`); keep every icon, accent highlight, status dot and window chrome;
  glow and gradients stay subtle, and headline text is solid colour, never a gradient.
- The landing page has no eyebrow label above a heading and no pill above the H1. A keycap
  (`<kbd class="key">`) shows only a real default shortcut, checked against `BuiltinAction.defaultChord`;
  a descriptive symbol is a `.glyph` icon, never a keycap.
- Browsers cache `style.css` for 4 hours, so a page change that depends on a `style.css` change bumps the
  `?v=` on its `<link>` in every page, or cached visitors get new HTML with old CSS.
- Hero images must match the fixed `1187 / 696` ratio, about 1.70:1; capture dense dashboards at that
  ratio before WebP conversion; existing shots are 2374x1392. Dense shots (dashboard, agent pair) run
  230-305k at WebP quality 70, single-window shots 90-205k at 82.
  The index page's `#shots` grid is the one ordered list of full-window shots: its script pages the grid
  and rotates the hero through the same figures, so a shot is added or reordered there alone.
- Auto-fit feature grids can strand orphan cards. Use a fixed column count, explicit spans, and narrow
  media fallbacks as in `.surfaces-grid`.
- Demo and screenshot staging shows two or three agent statuses at most, and never notification badges
  next to statuses; they are alternative mechanisms.
- A screenshot may show the username, the hostname, the agent's plan and usage, and Claude Code or codex working
  on agterm itself with nothing private in it. A feature that serves agents is shown with real agents on agterm,
  other sessions with made-up output; never another project's content, private folder or host names.
  Start codex with `--no-daemon`: a bare `codex` runs its hooks in the background service, which reports no status.
- Site and README shots are staged by `agtermUITests/ScreenshotUITests` and captured with
  `scripts/screenshots.sh [method...]` into `build/screenshots`; the script sets
  `TEST_RUNNER_AGTERM_SCREENSHOTS=1`, without which the suite skips, and takes over the screen and
  keyboard. Retake a shot by rerunning its scene.
  A WKWebView's AX frame can span the whole document, so a scene positions its target relative to
  `app.windows.firstMatch.frame`; a scroll loop bounded by the web view's own frame can scroll past it.
  On a laptop display the launch window can open far enough right that a hero-size frame runs off screen
  and the capture clips, so a scene runs `window move` before `sizeWindow`.
  A Graphite system accent draws accent-colored UI gray; a scene that shows an accent color seeds
  `AppleAccentColor` through `seededDefaults`, as `testProgressBars` does.
