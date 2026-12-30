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
- Assets are self-hosted: CSS, latin woff2 fonts with their license files, WebP screenshots, 1200x630 social card, and favicons.
  The card is `agterm-card.png`; `agterm-og.png` stays because links already posted still load it.
  Pages are edited in place; `prettier --print-width 120` formats everything except `docs.html`, whose long prose
  lines stay as they are.
- The look is "Blueprint", shared by all four pages: blue grounds (`--ground` `#242e55`, `--panel` `#303f70`,
  `--code-ground` `#1f294b`), light text, `--gold` `#ffdb9f` for small headings, selected tabs and callouts,
  `--link` `#bceaff`, and isometric line drawings of sessions and overlays. Fraunces for h1/h2, DM Sans for prose
  and UI, IBM Plex Mono for code.
  `style.css` owns the fonts, the colour tokens, the picture zoom and everything docs and commands use.
  `landing.css` and `landing.js` hold what the index and hub pages share, and the inline `<style>` of each holds only
  its own layout. Never add an inline style to docs or commands: a command entry
  is `.cmd` holding `.sig`, `.wire`, paragraphs and `.note`, with literals in `<code>`.
- The owner rejected a flattened restyle as bland and primitive. Dark only, never near-black (no ground
  darker than `--code-ground`); keep every icon, accent highlight, status dot and window chrome;
  glow and gradients stay subtle, and headline text is solid colour, never a gradient.
- A new section uses the page's existing styles: headings are plain text, links sit in the body text, sizes come
  from the shared rules.
  Compare its heading, text and link styles with the other sections before showing it.
- A small fix to an existing page goes straight to master once Eugene has approved it rendered.
  A new section or a redesign gets a PR.
- The landing page has no eyebrow label above a heading and no pill above the H1. A keycap (`<kbd>`) shows only
  a real default shortcut, checked against `Action.defaultChord`.
- A click on a screenshot enlarges it in place: a picture is a `figure > a > img` whose link is the
  image file, and `zoom.js` does the rest.
- Browsers cache `style.css`, `landing.css`, `landing.js`, `zoom.js` and `docs.js` for 4 hours, so a page change that depends on a change there
  bumps the file's `?v=` in every page, or cached visitors get new HTML with old CSS. `/assets/*` is cached for a
  year: a changed picture gets a new file name.
- Full-window shots are 2374x1392, or 2848x1670 when the detail needs it, about 1.70:1; capture dense dashboards at that ratio before WebP conversion.
  Dense shots (dashboard, agent pair) run 200-305k at WebP quality 70, single-window shots 90-205k at 82.
- Demo and screenshot staging shows two or three agent statuses at most, and never notification badges
  next to statuses; they are alternative mechanisms.
- A screenshot may show the username, the hostname, the agent's plan and usage, and Claude Code or codex working
  on agterm itself with nothing private in it. A feature that serves agents is shown with real agents on agterm,
  other sessions with made-up output; never another project's content, private folder or host names.
  Start codex with `--no-daemon`: a bare `codex` runs its hooks in the background service, which reports no status.
- Stage a feature the way Eugene runs it: read his settings, keymap and past sessions first. Clicked files open
  as 95% overlays, an agent's documents as chromeless page companions.
- Show both a rich sidebar and Eugene's own plain one (`plainSidebar` in `ScreenshotUITests`): no info lines, round
  status dots, and a sidebar barely wider than its names, about 17% of the window.
- An agent's words in a shot come from a real session, and no caption presents staged content as something that
  happened. An agterm screenshot is never the sample file in a viewer.
- A home page mockup is the complete page, companions and page sessions included. Illustrations communicate an
  idea and need not be exact.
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
