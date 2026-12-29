# Files: a native file tree page, with folder reviews

## Overview
- One page shows a folder: its tree on the left, the picked file on the right, drawn by the viewer agterm already has for that
  file (code, markdown, diff, CSV, JSON Lines, picture, PDF).
- It replaces Eugene's Repo Browser, a custom command that runs a Python web server and draws its own page.
- The same page can be a review of the whole folder: an agent pins cards to any files, the user adds notes to any file, and the
  agent gets one answer. Today a review covers one document or one diff.
- It works for a local session, a session of another Mac or a Linux host, and on the iPhone, in one PR.
- Acceptance: open it with a key in a repository, walk the tree, read each kind of file, open it again in the same place; then have
  an agent open a folder review, answer a card on the Mac, add a note to a second file on the iPhone, and read both in one answer.

## Decisions
Source: Eugene's answers on three review pages, 2026-12-29.

| Decision | State |
|---|---|
| Name: Files, `agtermctl session overlay open --folder DIR` | picked |
| Any folder opens, git adds marks and hides ignored files | picked |
| First version: worktrees, remembered open folders, selected row and divider width, ignored files | picked |
| Submodules listed as their own trees | not picked; a submodule is one plain entry |
| One-color system symbols | picked |
| Esc closes the page once nothing inside it is open | picked |
| iPhone in the same PR | picked |
| Review mode with notes and cards on every file | asked for |
| The opener decides: `overlay open --folder` and the key are reading only, `review open --folder` is a review | from his note; a Review button, notes without an agent and copying them are dropped |
| Notes on a file the user opened himself, "the next feature" in `completed/20261225-native-review.md` | dropped here for the same reason |
| A review stays on the worktree it was opened on | picked |
| The key opens the whole repository with the shell's folder opened in the tree | picked |
| When the pane's program works in another worktree than its shell, the key opens that worktree | asked for on the go/no-go page |
| An agent asked to show the folder can show its worktree or the normal checkout | asked for on the go/no-go page |
| Any part of a repository opens: `--folder src/api`, and Show Only This Folder in the tree | asked for |
| Thin gray edge instead of the thick blue one, in the existing diff review too | picked |
| The edge is dragged and its position remembered | asked for; read as one shared width for both lists |
| `.` shows ignored files, since `i` is a review's Inbox | shown as a change, no objection |
| A Diff switch shows the open file's changes and goes back; the tree stays whole | picked; one that also cuts the tree to changed files, and a separate filter for that, are not |
| Marks, folder dots and the diff compare with the main branch, uncommitted and new files included | picked over the last commit and over a switch between both |
| The diff's change buttons are the diff viewer's own | asked for |

## Context (from discovery)
- A page's `HtmlSource` never changes, and `HtmlOverlayRegistry` keeps one `OverlayPage` per page id. `NativeTextPage` draws text, markdown,
  diff and tables; pictures and PDF are web views (`HtmlPageWebView.swift`).
- The diff review's file list is `NativeReviewFiles` (`NativeTextPage+Diff.swift:321`), laid out by the text viewer's own container
  (`NativeTextView.swift:16-25,166-168`, fixed 230 pt), so it cannot stand beside a picture or a PDF.
- Files of a remote page are read on the machine that owns the session: `RemotePageResources`, `PageServeStream`, `PageServeFrames`.
  What a presenter can show is agreed by kinds in `PresentationHub`.
- A review is one text: `ReviewSource`, `ReviewContent` (`document` or `patch`), `ReviewRegistry` on disk. `ReviewAnchor.path` exists and is
  refused outside a diff. Answers already carry a `path`.
- `ReviewCommands.swift:128-135` adds side `new` to every note with a path and lines, before it knows the review's kind.
- A review's editor closes before the owner confirms the edit; on a refusal only the error is kept (`ReviewChannel.swift:350-369,478-529`).
- Page commands, Esc and reports find a page by the id in its slot (`AppStore+HtmlOverlay.swift:379-394,506-517`).
- The phone draws pages with web views and reviews with `agterm/Resources/review` through `ReviewPageBridge`.
- Near the 1000-line limit: `NativeTextPage.swift` 995, `AppSettings.swift` 963, `ControlServer.swift` 937. New code goes in new files.
- On a Mac, an agent that moved to a worktree leaves its shell, its wrapper script and the session's `cwd` in the main checkout. On Linux the
  session's `cwd` is the directory of the foreground group's leader (`PaneObserver.swift:151-171`), so there it depends on a wrapper. Of 14 panes with a
  running program here, two were in that state, and in both the agent's own process had the worktree as its directory.
- A note or reply of an answer carries `path` when its anchor names a file, as in a diff. Its text form is `## path:lines (mark)`, or
  `## path (file-level)` for a whole file (`ReviewAnswer.swift`).
- Measured here: `git ls-files` 10 ms and `git status` 10 ms for 1,917 entries; 23 ms for `status` on 3,302.
- Measured on a hostile repository: `git status` runs a clean filter named in its config even with `core.fsmonitor=false`.

## Development Approach
- **testing approach**: Regular. `CLAUDE.md`'s Tests section overrides the template: each task names its few tests, each for a
  failure a user would suffer.
- The gate (`make test`, `make test-app`, `make lint`, then `make test-ios` on its own) runs once, in Task 6. A task runs only the tests
  it touches and a build.
- Every commit on the branch builds. No capability is listed to a peer before its receiving side works.
- Revert `agtermCore/Package.resolved` after hosted runs, before each commit.
- Update this plan when the scope changes.

## Progress Tracking
- Mark a checkbox `[x]` when its outcome is true. Add a found task with a `+` prefix and a blocker with a `!` prefix.

## Solution Overview
- **One outer page.** `HtmlSource.files(root:)` never changes. `FilesPage` owns the tree, the divider and one preview, and replaces the
  preview when another file is picked. The preview is today's `NativeTextPage` or web page, unchanged in how it draws. A late read
  for a file no longer picked is dropped.
- **The outer page speaks for its preview.** `FilesPage` is the preview's sink and passes its reports on under the outer page's id. The
  outer `HtmlOverlay` carries the shown file's viewer and text state, so Esc, search, wrap, columns and changes reach it as on any page.
- **State of the page and of the root are separate.** What a page shows now (worktree, narrowed folder, picked file, open folders, ignored)
  belongs to that live page and moves with it. The remembered place per root is only read when a page opens.
- **The machine that owns the session lists and reads.** A local page calls the same code directly; a remote one asks over the page's own
  channel. Paths on the wire are relative to a root, and only the owner turns them into files.
- **One resolver** decides what may be read: inside the root after symlinks are resolved, never `.git` or a `..`, within the size and
  signature limits the file's own viewer has. Markdown pictures and card files use it too.
- **A folder review** is a review whose content is many files. The tree stays live. A file is copied into the review when it has a card at
  open or when a note editor opens on it, and from then on the review shows that copy and says so.
- **A note always lands on the text the user saw.** Each request names the version on screen, and the owner keeps that version beside a newer
  one it sends. Opening a note editor stops the refresh of that file and asks the owner to copy the version on screen. Edits for the file
  are sent only after the copy is confirmed. A refusal (the owner restarted, or the copies are full) keeps the editor open with its
  text and the reason. The page leaves a file only after the owner has answered every edit made there.
- **Unused copies.** A copy with no card and no note is not removed when the editor closes, since a note may still be on its way. The owner
  knows from the page's last `moved` which file is on screen and keeps that file's copy whatever else needs space. Once the page is on
  another file or its screen is gone, such a copy may be removed for another one, and it no longer counts: the page, a command's note and
  `show --content` take the file as if it had none. When the space is still short, the new copy is refused.

Rejected:
- Reusing the markdown link grant: an empty tree or a file with no viewer has no document to be the page's source.
- Copying the whole folder at open: slow, and large for a repository nobody will annotate in full.
- A trailing web view for tree and text together: the native viewers would be drawn twice.

## Technical Details

**Listing**
- `FileTreeReader` (agtermCore, not built for iOS) returns `FileTreeListing`: root, entries with relative path, kind and mark, branch, worktrees,
  and whether it was cut short. `FileTree` holds the folding, filter and selection rules both platforms use.
- In git: `ls-files -z --cached --others --exclude-standard` and `status --porcelain=v1 -z --untracked-files=all`, both limited to the
  opened folder, with `--no-optional-locks` and `-c core.fsmonitor=false`. `status` prints paths from the repository root and `ls-files` from
  the folder, so both are brought to the opened folder. Ignored entries come from a second `ls-files` only while shown, with a wholly
  ignored folder as one entry that is read when opened.
- Outside git: only opened folders are read. The filter walks once, up to 20,000 entries, and the tree says when it stopped.
- `/` and the home folder are refused, as for HTML pages. The key says so in a HUD on the session.
- On a Mac, git runs only when `xcode-select -p` succeeds, checked once; without it the folder is shown as a plain one and the page says git
  is not available, so no install dialog appears.
- Git runs off the main actor and is stopped after 5 s. When only `status` fails, the tree shows without marks and says so. When
  `ls-files` fails, the last listing stays with a line saying it is old, or a first one shows the error; it is never shown as a plain
  folder, which would reveal ignored files.
- Refresh while the page is on screen: the next one starts 2 s after the last ended, or ten times its duration when that is longer. An
  unchanged listing is answered with "unchanged". Of the files, only the shown one is checked, by its stamp; its scroll position stays.

**Changes**
- One comparison for marks, dots and the diff: the merge base of `HEAD` and `refs/remotes/origin/HEAD` against the files on disk, or `HEAD` when that
  remote branch is not known. `git status` gives way to `diff --name-status -z <base>` plus the untracked files; 18 ms here against 14 ms.
- It means "changed since the branch left the main one": work already squash-merged still shows in its old worktree, and a branch
  started from another feature branch shows that one's changes too.
- The diff of one file is read when it is asked for, with `review open --diff`'s arguments (no external diff, no textconv, whole-file context) and
  the literal path. It goes to the text viewer in memory, marked as a diff whatever the file's extension is: no review, no temporary file.
- Reading only. In a folder review Diff is off while a note editor is open, and notes are written on the file, never on a removed line.

**Root**
- The key asks the owner of the session, which finds the checkout of the pane's directory, or that directory outside git. The pane's
  directory here is the shell's own one on both systems, on Linux `/proc/<shell>/cwd` and not the session's `cwd`.
- When a process of the pane's foreground group works in another linked worktree of the same repository, that worktree is opened instead,
  with that process's folder opened in the tree. Parents are looked at before their children and the first such process decides. The main
  checkout never replaces the shell's worktree, and a directory in any other repository is ignored, since helpers of a program often
  run elsewhere. Directories are compared resolved, not as text. Which program it is does not matter.
- On a Mac all members of the group count (`processGroup`), not only the leader's children. On Linux the group and the parents are read from
  `/proc/<pid>/stat` when the key is pressed.
- It is the pane with the keyboard that counts, so with two agents in a split each pane opens its own worktree.
- `--folder DIR` opens exactly `DIR`. Show Only This Folder is a view filter inside the shown root and never leads above it.
- Worktrees are offered only when the opened root is a checkout, and never in a review. Each request names its root; the owner accepts the
  opened one or one `git worktree list` names for it. An answer for a root no longer shown is dropped. The strip, the read-back, the
  remembered place and a move to another screen use the shown root.

**Page and commands**
- `session overlay open --folder DIR` with the existing `--pane`, `--size-percent` and `--background-color`. `DIR` is required and the command never
  guesses: a worktree's path shows the worktree, the main checkout's path the normal one, whichever of them the caller stands in. The same
  holds for `review open --folder DIR`.
- `session overlay open-file PATH` (`session.overlay.open.file`) picks a file by its path in the root. `overlay files` keeps its meaning: a diff's
  files or a markdown file's headings. Search, wrap, changes, columns and copy act on the preview.
- `session overlay diff [on|off|toggle]` (`session.overlay.diff`) is the Diff switch.
- `htmlOverlays[].fileTree`: `root`, `path`, `kind`, `narrowed`, `ignored`, `diff`, `base`, `error`. The full listing is never in a reply.
- Action `open_files`, "Files", in the menu and the palette, with no default key.
- `review open --folder DIR [--cards FILE] [--title T] [--tag WORD] [--pane P] [--size-percent N]`; `--fit` and `--render` are refused with it.
  A card names a file by `path`, with `lines` as today (`null` for the whole file) and no `side`.
- `review note ID TEXT --path P (--file | --lines N-M)`. The CLI is unchanged and still sends side `new` when none is given; the
  owner drops that side for a folder review and refuses `old` there, so a diff note keeps working with any mix of versions.
- A command's note on a file with no copy makes the owner copy the file as it is at that moment and checks the lines on that copy. An
  editor already open on another version keeps its text and is told, never moved to the new copy.
- `review show --content --path P` prints the review's copy of a text file in a folder review. Without `--path`, for a file with no copy and
  for a picture or a PDF it is refused with the reason.
- An answer keeps today's format. Every anchor of a folder review has a `path`, relative to the opened folder, so each note and reply names
  its file. The JSON form also has the opened folder as its `path`. Notes are listed by file, then by line; replies stay in the order
  of the cards.
- A folder is refused as a page session (`session page`, `companion page`), which this feature does not offer.

**Keys**
- The tree's keys act only while the tree has the keyboard: `j` `k` and arrows move, `h` `l` close and open a folder, Tab and Return go to the
  text, `/` and ⌘F filter names, `.` shows ignored files. With the keyboard in the text all of today's viewer keys work.
- A folder review follows the diff review, which also has a list and a text: Tab switches between them, and Inbox, Notes, `a`, `A`, `n` and
  `p` keep their meaning.

**Cards and notes on files that are not text**
- A picture, a PDF or a file with no viewer has no lines, so its cards and its file note sit in a strip above the preview, drawn with the
  review's own card views.

**Stored state**
- `AppSettings.fileListWidth`, one value on this Mac for both lists. A narrow window clamps what is drawn, never what is saved.
- The owner keeps the open folders and the selected row, a file or a folder, in `<state>/files.json`, as the Repo Browser does: one entry per
  repository, shared by its worktrees, and one per folder outside git, the newest 100. It is a preference for the next open, written a moment
  after the user's last change, never by a refresh or by typing in the filter.
- A folder review adds `files/` to its folder in `<state>/reviews/<id>/`: each copied file with its pictures, up to 64 MB in total, the size of the
  largest single file a viewer takes. Cards over that are refused before the review opens, and a note over it as above. The folder is
  removed with the review's other content when it ends.

**Remote**
- A command reads the machine it runs on, as `--markdown`, `--text` and `review open FILE` do. An agent in an attached session runs on the
  owner, so its `--folder` and `--cards` are the owner's. Only the key and the action, used on an attached session, must ask the owner.
- They send `folder.open` with the pane's identity over the presentation stream, under the rule of a clicked file: this screen must present
  the session or lead the pane, and the owner must list `page.folder`. The viewer checks that before sending and says in a HUD why not.
  The owner may still refuse, as when it leads the main pane and this screen only the split.
  The owner finds the root and hands the page to that viewer, or answers `folder.refused`, shown the same way. Unlike a click it never
  replaces a hidden page, and it never takes the lead.
- `page.folder` in `PresentationHub` covers `folder.open` and the page, `page.review.folder` a folder review. Each is checked on every way to a
  viewer: open, second offer and lead move. A viewer that lists `page.review` alone is never sent a folder review: the review waits
  for a screen that can show it, as every review does today.
- New `PageServeFrame` request `folder(id, data)` carrying a `FolderRequest` (`list`, `read`, `moved`, and `copy` in a review), answered by the
  existing `head`, `chunk`, `end`, `failure` and `reply`. Sent only on the claimed channel of a folder page or a folder review.

**Security**
- Untrusted input: file names and contents in the folder, and requests from a viewer. New capability: reading files under a root the
  user or his script named. Bounds: the resolver above, checked on the owner for each read.
- `git status` can run a program from the repository's own config. The page therefore opens only by the user's key or command: a
  ⌘-click on a printed folder path keeps opening Finder, and `HtmlBridge` refuses a folder in `session.overlay.open` and `review.open`.
- Names are drawn as text; control characters in a name are shown escaped.

## What Goes Where
- **Implementation Steps**: everything in this repository.
- **Post-Completion**: Eugene's own key binding and the `webrev` skill, both after the release.

## Implementation Steps

### Task 1: A local Files page to try

**Files:**
- Create: `agtermCore/Sources/agtermCore/FileTree.swift`, `agtermCore/Sources/agtermCore/FileTreeReader.swift`
- Create: `agterm/Views/FilesPage.swift`, `agterm/Views/FilesTreeView.swift`, `agterm/Views/ListDivider.swift`
- Modify: `agtermCore/Sources/agtermCore/{HtmlOverlay,HtmlOverlay+Text,Session+HtmlOverlay,Snapshot,AppSettings,ControlProtocol,ControlErrors,ControlDispatcher+Overlay}.swift`
- Modify: `agtermCore/Sources/agtermCore/{AppStore+HtmlOverlay,AppStore+RemotePage,RemotePageResources,PageServeStream,HtmlBridge,MarkdownPage,ControlDispatcher+Companions}.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/ServerActions+Overlay.swift`, `agterm/Control/ControlServer+RemoteCompanions.swift`
- Modify: `agtermCore/Sources/agtermctlKit/SessionCommands.swift`, `agterm/Control/{ControlServer+SessionActions,ControlServer+Insert}.swift`, `agterm/{SettingsModel,AppActions+PageSearch}.swift`
- Modify: `agterm/Views/{HtmlOverlayRegistry,HtmlOverlayView,HtmlOverlayWebView,OverlayPage,HtmlPageWebView}.swift`
- Modify: `agterm/Views/{NativeTextView,NativeTextBar,NativeTextPage,NativeTextPage+Diff,NativeMarkdownNavigation}.swift`

- [x] `overlay open --folder DIR` opens the tree of any local folder, with git marks where there is git, and refuses `/`, home and a missing folder
- [x] picking a file shows it in its own viewer, a file with none shows one line, and fast movement never leaves an older file on screen
- [x] filter, focus switching, folding, Find, wrap and Esc work by keys and mouse; the picked row's color shows which side has the keys
- [x] the thin gray divider is dragged and remembered, in the tree and in the diff review's list
- [x] every switch over page sources handles the new one: a presenter is never sent it and the command answers that it cannot be shown there,
      a page session is refused, and a page's script cannot open a folder
- [x] an isolated Debug build runs on a real checkout, checked on screen in a wide and a narrow window with each kind of file, and is
      shown to Eugene; his remarks are applied before Task 2

### Task 2: Everything the Repo Browser does that was picked

**Files:**
- Create: `agtermCore/Sources/agtermCore/FilePlaces.swift`, `agtermCore/Sources/agtermctlKit/Session+OverlayOpenFile.swift`,
  `agterm/AppActions+Files.swift`
- Modify: `agtermCore/Sources/agtermCore/{FileTree,FileTreeReader,BoundedFile,HtmlOverlay,HtmlOverlay+Text,HtmlBridge}.swift`
- Modify: `agtermCore/Sources/agtermCore/{AppStore+HtmlOverlay,ControlProjection,MarkdownLink,LinkPolicy,AppSettings,Action,PaletteCatalog}.swift`
- Modify: `agtermCore/Sources/agtermCore/{ControlProtocol,ControlDispatcher,ControlDispatcher+Overlay,ControlDispatcherOptions}.swift`
- Modify: `agtermCore/Sources/agtermCore/{ControlActions,ControlActionsDefaults,ControlErrors}.swift`, `agtermCore/Sources/agtermctlKit/SessionCommands.swift`
- Modify: `agterm/Control/{ControlServer,ControlServer+SessionActions,ControlServer+TextPage}.swift`, `agterm/Ghostty/ForegroundProcess.swift`
- Modify: `agterm/Views/{FilesPage,FilesTreeView,HtmlOverlayRegistry,HtmlOverlayView}.swift`
- Modify: `agterm/Views/{NativeMarkdown,NativeMarkdownNavigation,NativeReview,NativeTextPage,NativeTextPage+Review}.swift`
- Modify: `agterm/{AppActions,AppActions+Palette,agtermApp,agtermApp+Menus}.swift`
- Test: `MarkdownPageTests`, `ServerCommandPolicyTests` and `NativeReviewTests`, adapted only

- [x] the `open_files` action opens the checkout with the shell's folder opened in the tree, from the menu, the palette and a bound key
- [x] with an agent working in a worktree and its shell in the main checkout, the action opens the worktree
- [x] worktrees switch from the bar, `.` shows ignored files, and Show Only This Folder narrows with a way back up
- [x] the page opens again with the same row selected, its file shown and the same folders open, also in another worktree of the repository
- [x] files changed, added and deleted outside show at the next refresh without moving the scroll position; nothing runs while the page is hidden
- [x] a markdown link to a file inside the root moves the tree to it
- [x] `overlay open-file` and `htmlOverlays[].fileTree` work, and the viewer commands act on the preview
- [x] the second refresh of an unchanged repository is measured and reported: processes started, time, and no file read

### Task 3: Changes since the main branch, and the Diff switch

**Files:**
- Create: `agtermCore/Sources/agtermCore/FileChanges.swift`, `agtermCore/Sources/agtermctlKit/Session+OverlayDiff.swift`
- Modify: `agtermCore/Sources/agtermCore/{FileTree,FileTreeReader,HtmlOverlay,HtmlOverlay+Text,AppStore+HtmlOverlay,HtmlBridge,ControlProjection}.swift`
- Modify: `agtermCore/Sources/agtermCore/{ControlProtocol,ControlDispatcher,ControlDispatcher+Overlay,ControlActions,ControlActionsDefaults,ControlErrors}.swift`
- Modify: `agterm/Views/{FilesPage,FilesTreeView,HtmlOverlayView,HtmlOverlayRegistry,HtmlOverlayWebView}.swift`
- Modify: `agterm/Views/{NativeTextBar,NativeTextDocument,NativeTextPage,NativeTextPage+Diff,NativeTextPage+Folds}.swift`
- Modify: `agterm/Control/{ControlServer,ControlServer+TextPage}.swift`, `agtermCore/Sources/agtermctlKit/SessionCommands.swift`
- Modify: `agtermCore/Tests/AgtermServerTests/ServerCommandPolicyTests.swift`

- [x] marks and dots show everything the branch changed since it left the main branch, committed or not, and new files
- [x] `d` and the bar's Diff show the open file's changes and return to the file at the same place; the switch stays on from file to file
- [x] an unchanged file stays readable with "no changes"; added, deleted, renamed, binary and mode-only files each say what changed
- [x] the change buttons, their count and keys are the diff viewer's; Find, wrap and colors work in the diff
- [x] the bar names the comparison, and says so when it falls back to the last commit
- [x] `overlay diff` sets it and `htmlOverlays[].fileTree` reads it back with the comparison's name

### Task 4: Another Mac and a Linux host

**Files:**
- Create: `agtermCore/Sources/agtermCore/{FolderRequest,FolderOwner,PresentationFolder}.swift`, `agterm/Views/{FilesView,FilePreview}.swift`
- Modify: `agtermCore/Sources/agtermCore/{PresentationPageFrames,PresentationHub,ZmxLead,AppStore+RemotePage,AppStore+ReplicaPage,AppStore+PageMove}.swift`
- Modify: `agtermCore/Sources/agtermCore/{RemotePageResources,PageServeFrames,PageServeStream,PageServeClient}.swift`
- Modify: `agtermCore/Sources/agtermCore/{PresentationFrames,PresentationFrame+Codable,RemotePresentationClient}.swift`
- Modify: `agtermCore/Sources/agtermCore/{AppStore+LinkClickRequest,AppStore+ForwardedClick,AppStore+RemoteTextPage}.swift`
- Modify: `agterm/Control/{RemotePageChannel,ControlServer+RemotePage,ControlServer+ForwardedClick,ControlServer+RemoteLinkClick}.swift`
- Modify: `agterm/Control/{ControlServer+Ask,ControlServer+RemotePresentation}.swift`, `agterm/AppActions.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/{ServerActions+Overlay,ServerStreams,ServerCommandPolicy,AgtermServer,PaneObserver}.swift`
- Test: `agtermCore/Tests/agtermCoreTests/{FolderOwnerTests,AppStorePageMoveTests}.swift`

- [x] the key and the action on an attached session open the owner's folder on that screen, or say there why not;
      checked with a Mac owner and a Linux host, and with the split and the main pane led from different screens
- [x] a command run on the owner, by an agent or a script, opens its folder on the screen that leads the session
- [x] listing, reading, refresh, ignored files, worktrees, the Diff switch and the remembered place work for a Mac and a Linux host
- [x] the key opens the agent's worktree on both, with the agent started directly and through a wrapper script
- [x] the page moves with the lead to another Mac and keeps its folder and file; a dropped link reconnects to the same file
- [x] with an older app on either side nothing new is sent, the user is told, and the session stays connected
- [x] test: a symlink inside the root that leads out of it is refused for a file and a markdown picture
- [x] test: a presenter without `page.folder` is never sent the source, a second offer after a reconnect included

### Task 5: Folder reviews on the Mac and the server

**Files:**
- Create: `agtermCore/Sources/agtermCore/ReviewFiles.swift`, `agterm/Views/{FilesPage+Review,FolderReview}.swift`
- Modify: `agtermCore/Sources/agtermCore/{Review,ReviewSource,ReviewAnchors,ReviewPlaces,ReviewRegistry,ReviewModel,ReviewChannel,ReviewCards,ReviewPage}.swift`
- Modify: `agtermCore/Sources/agtermCore/{PageServeStream+Review,AppStore+RemoteReview,HtmlOverlay,HtmlBridge,PresentationHub,ZmxLead}.swift`
- Modify: `agtermCore/Sources/agtermCore/{AppStore+HtmlOverlay,PageServeStream,FolderRequest}.swift`
- Modify: `agtermCore/Sources/agtermCore/{ControlReview,ControlDispatcher+Review}.swift`, `agtermCore/Sources/agtermctlKit/ReviewCommands.swift`
- Modify: `agterm/Control/ControlServer+Review.swift`, `agtermCore/Sources/AgtermServerKit/ServerActions+Review.swift`
- Modify: `agterm/Views/{NativeReview,NativeReviewKeys,NativeTextPage+Review,FilesPage,FilesTreeView}.swift`
- Test: `agtermCore/Tests/agtermCoreTests/{ReviewRegistryTests,ReviewChannelTests,AppStoreRemotePageTests}.swift`

- [x] `review open --folder` checks every card's file and lines before anything shows, and copies those files at once
- [x] cards and notes work on lines of any text file and on any file as a whole, pictures and PDFs included; the tree shows a speech bubble and the number of notes
- [x] Inbox and Notes list the whole review and jump to the file; Submit, Cancel, Later and the blocked state are today's
- [x] a copied file is labelled, stays reachable after it is deleted, filtered out or narrowed away, and survives an agterm restart
- [x] typed text reaches the owner before the file or the screen changes; a refused copy keeps the editor open with its text and the reason
- [x] it works on another Mac and a Linux host; with a viewer that cannot show it the review waits and that viewer stays connected
- [x] test: a file changed or deleted after its first note, read again from disk, still has its note on the original text, and notes on
      the same line of two files stay apart
- [x] test: a refresh that arrives as the editor opens still copies the text on screen; with that version gone the copy is refused and the
      typed text is still in the editor; a note saved at once, then a switch to another file while the owner has not answered, is kept; a command's
      note that needs more space than is left is refused while an editor holds its copy
- [x] test: a card naming a file through a symlink that leads out of the folder is refused (extends Task 4's case)
- [x] test: a viewer with `page.review` and `page.folder` but without `page.review.folder` is never sent a folder review (extends Task 4's test)
- [x] test: `review note` with a path and lines lands on the file's lines in a folder review

### Task 6: The iPhone, documentation and the gate

**Files:**
- Create: `ios/App/Pages/PhoneFiles.swift`
- Modify: `ios/App/Pages/{PanePages,PageLayer,PhoneWeb}.swift`, `ios/project.yml`, `agterm/Views/ReviewPageBridge.swift`, `agterm/Resources/review/{shared,document}.js`
- Modify: `agtermCore/Sources/agtermCore/{PresentationHub,ReviewPage}.swift`
- Modify: `site/{docs,commands,index}.html`, `site/llms.txt`, `README.md`, `ARCHITECTURE.md`, `.claude/rules/{control-api,menu-actions}.md`
- Modify: `plugins/agterm/skills/agterm/{SKILL,reference}.md`

- [x] the phone shows the tree as a list, then the picked file, with the Mac's order, symbols and marks; Back returns to the same place
- [x] Diff works there as on the Mac
- [x] a folder review works there: counts, cards, notes on any file, Inbox and Notes across files, Submit
- [x] going back to the list waits for a copy to be confirmed and never loses the last typed text; extend `ReviewPageBridgeTests` only if that path is new
- [x] the phone lists `page.folder` and `page.review.folder`
- [x] a build is installed on Eugene's phone and his remarks are applied
- [x] the guide with screenshots, the command reference, the rules and the agent skill describe the page and the folder review
- [x] the agent skill says which folder to show when the user asks for the tree: the worktree while the work is in one, the main checkout before
      any work or when he asks for the normal location
- [x] the acceptance walk from the Overview passes on two machines and the phone
- [x] `make test`, `make test-app` and `make lint` pass, then `make test-ios` on its own
- [x] this plan moves to `docs/plans/completed/`

## Post-Completion
- His `ctrl+a>p` moves from the Repo Browser script to `open_files`, and the script is removed from his dot-files, after the release he runs has it.
- The `webrev` skill learns `--folder` after that release.

Smells pre-check: skipped - non-Go project
