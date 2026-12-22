# Beads Tracker Roadmap

This file lists ideas for future development. The source of truth is this repo's own beads
database: run `bd list` or `bd ready` to see the current issues and their priorities.
Earlier items such as the detail view, close, claim, notes, filter and search, custom issue
types, sorting, the Terminal button and the label filter have shipped; see the
[user guide](docs/README.md).

Pull requests are very welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for how to get started (Swift experience not required).

---

## Next up

- **Open the issue edit sheet in its own window**, as a step towards multi-window and
  multi-project work (`bt-5od`).
- **Group the Issues list** by type, status or label (`bt-5pe`).
- **Search comments**, and find-in-details next/previous match navigation (`bt-sav`, `bt-c6h`).
- **Keep unsent reply text across quit** with the existing draft protection (`bt-0x9`).
- **Diagnostics window** listing recent `bd` commands and Claude requests with timings (`bt-5l9`).
- **Freeform Claude actions**: split an issue into children, bulk updates, a plain-words
  filter, a cross-issue Needs-you inbox (`bt-ah4` and its children).

## Lower priority / nice to have

- **Preferences panel** (`⌘ ,`): `bd` binary path, default type, priority and assignee (`bt-hr9`).
- **Menu bar extra** for quick issue creation (`bt-b7j`).
- **System notification** when an issue is created (`bt-09p`).
- **`bd create --dry-run` preview** before submitting (`bt-312`).
- **Real progress bar** while a large workspace loads (`bt-sf4`).
- **A CommonMark library** in place of the hand-rolled Markdown renderer (`bt-dw4`).
- **Tabs**: projects as native macOS tabs (`bt-5od.3`).
- **Restore windows to the right Space** on relaunch (`bt-d43`).

## Longer-term ideas

- **Create child issues** from the detail view (`bt-ef9`).
- **Dependency visualisation**: a graph of blocking and blocked-by relationships (`bt-9u1`).
- **Spotlight integration**: index open issues (`bt-uxc`).
- **Shortcuts app integration**: expose Create Issue as an action (`bt-0rd`).
- **GitHub sync**: clickable `--external-ref` links in the detail view (`bt-do0`).
- **Optional `bd serve` (SSE) transport** for real-time updates (`bt-r6p`).
