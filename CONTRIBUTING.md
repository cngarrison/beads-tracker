# Contributing to Beads Tracker

Thank you for your interest in contributing! This project started as a 30-minute experiment in AI-assisted development — and contributions made the same way are absolutely welcome. You don’t need to know Swift.

---

## The spirit of this project

Beads Tracker is a small native SwiftUI app with a deliberately simple build: a handful of `.swift` files compiled directly with `swiftc` by a `Makefile`. No Xcode project, no Swift Package Manager, no third-party dependencies. This keeps the codebase approachable for people who aren’t professional Swift developers.

The app is a GUI over the `bd` CLI: every data operation shells out to `bd`. It keeps no database or API layer of its own, and changes to `bd` itself belong in the [beads](https://github.com/cngarrison/beads) repo, not here.

Please keep it that way: add to the existing files where a change fits, and open an issue to discuss before adding new files, dependencies or build steps.

---

## Ways to contribute

### Without writing any code
- **File a bug** — run `bd create` in this repo and describe what’s wrong
- **Suggest a feature** — check `bd list` and [ROADMAP.md](ROADMAP.md) first, then `bd create` if it’s new
- **Improve the docs** — the user guide in [docs/](docs/README.md) (how to use the app), the developer notes in [dev-docs/](dev-docs/) (how it works inside), README, ROADMAP, and this file are all fair game
- **Test on your hardware** — especially Intel Macs and different macOS versions

### With code
- Pick an issue from `bd ready` (or an item from [ROADMAP.md](ROADMAP.md))
- Claim it with `bd update <id> --claim` if you’re working from this repo
- Write the Swift, rebuild with `make`, run `make test`, try it in the app, send a PR

---

## You don’t need to know Swift

This project was built by someone with no Swift experience, using [Beyond Better](https://BeyondBetter.app) and Claude. If you want to add a feature:

1. Open Beyond Better, Claude Code, or any Claude interface with this repo as context
2. Describe the feature you want to add, referencing the relevant `bd` CLI commands from `bd --help`
3. Iterate on any compile errors (there are usually very few)
4. Test with `make run`
5. Send a PR

Instructions for AI assistants live in [CLAUDE.md](CLAUDE.md) (Claude Code) and [GUIDELINES.md](GUIDELINES.md) (Beyond Better). They list the project’s known pitfalls, which are worth reading whether or not you use an assistant.

---

## Issue Tracker Sync

Beads Tracker uses [beads](https://github.com/cngarrison/beads) (`bd`) for issue tracking. Issues live in a Dolt database (`bt`), synced through this Git repo under `refs/dolt/data` alongside the source code — no separate account or service needed.

**First-time setup** (after cloning):
```bash
bd bootstrap   # pulls the issue database from the remote
bd list        # verify issues are visible
```

**Day-to-day:**
```bash
bd dolt pull   # pull latest issues before starting work
bd dolt push   # push your changes after creating/closing issues
```

With the git hooks installed (`make setup`), `git pull`/`git merge` runs `bd dolt pull` and `git push` runs `bd dolt push` for you.

---

## Development setup

```bash
# Clone the repo
git clone https://github.com/cngarrison/beads-tracker.git
cd beads-tracker

# One-time setup: git hooks + issue tracker bootstrap
make setup

# Build (native architecture)
make

# Build, sign and open the app
make run

# Run the tests
make test

# Universal binary (arm64 + x86_64), as built by the release workflow
make universal

# Rebuild the app icon from the SVGs (requires: brew install librsvg)
make icon && make

# Remove build output
make clean
```

`make setup` points git at the `.githooks` directory (hooks that sync the issue database with `bd dolt pull`/`bd dolt push`, and set up `bd` in new git worktrees) and runs `bd bootstrap` to pull the issue database from the repo.

No Xcode project, no Swift Package Manager, no dependencies beyond the Xcode Command Line Tools and `bd` on your `PATH`.

```bash
xcode-select --install   # if you don’t have them already
```

### Tests

`make test` compiles the app’s sources together with `tests/*.swift` into a separate program, `BeadsTrackerTests`, and runs it. It names each test, lists the ones that failed, and exits non-zero if a test fails or the build does. None of it goes into the app, and it doesn’t need `bd`, Claude or a window.

To add a test, put it in the `tests/` file named after the source file it covers:

```swift
test("ReviewTools: question labels are recognised") {
    check(itemLabel("(3) Which option?"), "(3)")   // actual, expected
}
```

For a source file without one yet, add `tests/<Source>Tests.swift` with a function like `reviewToolsTests()`, and call it from `main()` in `tests/TestRunner.swift`; tests that aren’t called from there don’t run. A few simple cases are enough: parsing, matching, filtering and other logic with a checkable answer. Tests can’t reach `private` code; test it through what calls it rather than restructuring it.

For code that has to be awaited, use `await asyncTest(…)` in an `async` function, and `waitUntil` rather than sleeping for a fixed time. `TestIsolation` in `tests/TestRunner.swift` replaces the home folder, the app’s settings, the folders commands are found in and the network for the whole run, so a test can’t touch the real ones: put a fake `bd` in `TestIsolation.bin`, and set `NetworkStub.respond` to answer a request. The Keychain isn’t replaced, so don’t call code that reads the API key; pass a made-up one.

### Debug logging

The app is normally launched with `open`, so `print()` output goes nowhere. Use `BTLog` instead; it writes to a log file you can follow while testing:

```bash
tail -f ~/Library/Logs/BeadsTracker/beads-tracker.log
```

---

## Project layout

```
ContentView.swift          ── App entry point (@main), ContentView, top bar, project picker
Models.swift               ── Enums, data structs, date helpers, FormDraftManager, AppDelegate
BeadsRunner.swift          ── CLI interaction layer: all `bd` subprocess calls
BeadsEventsWatcher.swift   ── `bd events tail --follow` subprocess for live updates
WorkspaceStore.swift       ── Shared in-memory copy of a workspace's issues, patched from events
CreateIssueView.swift      ── CreateIssueView, IssueFormContent, shared form helpers
IssueListView.swift        ── Issue list, detail card, Markdown rendering, detail/edit sheets
ReviewTools.swift          ── Detail-panel review: Needs you rules, Claude Haiku extraction, replies to Notes
FreeformCreate.swift       ── Describe mode: Claude proposes a new issue's fields from plain words
FreeformUpdate.swift       ── Describe changes: Claude proposes single changes to an issue; the app runs them
QuickChat.swift            ── Ask Claude about a Needs-you item: one answer, with the documents it refers to
BTLog.swift                ── File-based diagnostic logger

Info.plist                 ── App bundle metadata, including the version (set by the release script)
BeadsTracker.entitlements  ── Entitlements used when signing releases
Makefile                   ── Build system, tests + icon pipeline
tests/                     ── Tests run by `make test`; TestRunner.swift is the entry point
                              and holds the helpers and `TestIsolation`
BeadsTracker.svg           ── App icon source, 64 px and up (edit to change the icon)
BeadsTracker-small.svg     ── App icon source for 16 and 32 px; keep it in step with the main one
.githooks/                 ── post-merge / pre-push hooks that sync the issue database;
                              post-checkout sets up `bd` in new worktrees
.github/workflows/         ── release.yml: build, sign, notarize and publish on version tags
scripts/sign-local.sh      ── Signs the build that `make run` opens; keychain settings at the top
scripts/release-version.sh ── Bump version, tag and push a release
scripts/release-notes.sh   ── Release notes from the commits since the previous tag
README.md                  ── Overview, screenshots, install, links into docs/
docs/                      ── User guide: how to use the app (README.md is its index)
docs/images/               ── Screenshots used in README.md and docs/, and the flat and one-colour logos
dev-docs/                  ── Developer notes: claude-brief.md (how the Claude brief works),
                              how-it-was-built.md (project history),
                              agent-workflow.md (working issues with Claude agents),
                              app-icon.md (app icon and logo design)
.claude/agents/            ── Claude Code agents that triage, implement and review issues
ROADMAP.md                 ── Feature ideas and backlog
BEADS.md                   ── Quick reference for agents using `bd` in this repo
CONTRIBUTING.md            ── This file
```

---

## Code conventions

There aren’t many rules, but please follow these:

**Follow the file you’re in** — each file starts with a header comment saying what it holds, and uses `// MARK: -` sections. Put new code where it belongs and follow the existing patterns (file-scope helper functions, `@SceneStorage` vs `@State` usage, SF Symbols and styling).

**`BeadsRunner`** — all `bd` calls go through `BeadsRunner` (most via its `run(_:in:)` helper). The one long-running exception is the `bd events tail` process owned by `BeadsEventsWatcher`. Don’t spawn `Process` directly in views.

**`WorkspaceStore`** — the issue list reads from one in-memory store per workspace path, shared by every window showing it. It is baselined from `bd list --all --json`, patched from `bd events tail`, and re-read in the background every few minutes (the journal doesn’t record `bd dolt pull`, merges or `bd sql` writes). Filters and search are applied in memory, so don’t add `bd list` calls for filtering (comments are the one exception: the store reads them separately, only while a window’s search is set to Comments); after a change made through `BeadsRunner`, call `store.expectOwnChange()` rather than re-reading.

**Don’t guess `bd` output** — check real output (`bd show <id> --json`, `bd list --json`, `bd <command> --help`) before relying on a JSON field or flag.

**Main thread** — `@State` mutations must happen on the main actor. Use `Task.detached` for background work and `DispatchQueue.main.async` (or `await` on the main actor) to update state.

**Closures and struct views** — views like `IssueListView` are structs. A closure stored by a long-lived object (e.g. `BeadsEventsWatcher`) must not rely on implicitly capturing `self`’s properties: copy what it needs into a local first (`let dir = workingDirectory`) and pass it in explicitly (`loadIssues(dir: dir)`).

**Toolbar layout** — the toolbar sits inside the left column of the `HSplitView` on purpose. Moving it to full width breaks dragging the detail-panel divider.

**Unsaved drafts** — `FormDraftManager` and the quit confirmation in `AppDelegate` stop unsaved issue forms being lost when the app quits; `ReplyDraftStore` saves unsent replies and notes as they are typed. Don’t remove or bypass them. Describe changes requests (`DescribeDrafts`) and answers drafted on a Claude brief (`NeedsYouAI`, saved with their brief) are kept the same way.

**No third-party dependencies** — only the Swift standard library and Apple frameworks (SwiftUI, AppKit, WebKit).

**macOS 13.0 minimum** — check API availability before using newer APIs. Known pitfall: `.monospaced()` on `Text` requires 13.3+; use `.font(.system(.body, design: .monospaced))` instead.

**Activation policy** — because the app is built with `swiftc -parse-as-library` rather than through Xcode, `NSApplication` can default to a non-regular activation policy (no Dock icon, no ⌘-Tab entry). `BeadsTrackerApp.init()` explicitly calls `NSApplication.shared.setActivationPolicy(.regular)` to fix this. Don’t remove it.

**Raw string Unicode escapes** — Swift raw string literals (`#"..."#`) do **not** process `\u{XXXX}` escape sequences. Use regular string literals when you need Unicode characters in regex patterns or string comparisons.

---

## Submitting a PR

1. Fork the repo and create a branch: `git checkout -b my-feature`
2. Make your changes
3. Confirm `make` succeeds with no errors and `make test` passes
4. Test the feature manually with a real beads repository
5. Close the related `bd` issue (and update `ROADMAP.md` if the item is listed there)
6. Open a pull request with a brief description of what you changed and why

Please don’t change the version in `Info.plist`; that’s done at release time.

---

## Releases (maintainers)

Releases are cut from `main` with the release script, which replaces a plain `git push`:

```bash
./scripts/release-version.sh           # patch: 1.2.3 → 1.2.4 (default)
./scripts/release-version.sh --minor   # 1.2.3 → 1.3.0
./scripts/release-version.sh --major   # 1.2.3 → 2.0.0
```

From a clean working tree, the script bumps `CFBundleShortVersionString` and `CFBundleVersion` in `Info.plist`, commits that as `chore: bump version to X.Y.Z (build N)`, creates an annotated `vX.Y.Z` tag and pushes the commit and the tag to `origin`.

The tag triggers [`.github/workflows/release.yml`](.github/workflows/release.yml), which checks the tag matches `Info.plist`, builds a universal binary, signs it with the Developer ID certificate, packages and notarizes a DMG, and publishes it as a GitHub Release.

The release notes are built by [`scripts/release-notes.sh`](scripts/release-notes.sh) from the commits since the previous `v*` tag: one entry per commit, grouped by its prefix (`feat:`, `fix:`, `perf:`, `ci:`/`build:`, `docs:`, anything else under "Other changes"), with the commit message body as the detail. Merge commits and version bumps are skipped. Because changes are squashed into commits that each describe one change, write those messages for a reader of the release notes: a subject that names the change, and a body that says what changed and why. To preview the next release's notes:

```bash
./scripts/release-notes.sh HEAD
```

---

## Reporting bugs

Please include:
- macOS version (`sw_vers`)
- CPU architecture (`uname -m`)
- Output of `bd --version`
- Steps to reproduce
- What you expected vs. what happened
- Any relevant lines from `~/Library/Logs/BeadsTracker/beads-tracker.log`

---

## Questions?

Open an issue or start a discussion. This is a small, friendly project.
