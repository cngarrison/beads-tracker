# Creating and editing issues

[User guide](README.md) › Creating and editing issues

## Creating an issue

![The create form](images/beads-tracker-create.png)

Click **Create** at the left of the top bar. If you have saved an Anthropic API key (see
[Reviewing issues](reviewing.md#settings)), the sheet opens in **Describe** mode; otherwise it
opens the form. Switch between the two with **Describe | Form** at the top of the sheet.

### Describing an issue in your own words

In **Describe** mode, write what you want in plain words: what's wrong or wanted, how urgent it
is, and any issues it belongs under, depends on or follows on from. For example: *"Quit hangs
when an events tail is running. Pretty urgent; follow-up to the events watcher work."* Then
click **Fill In Form** (`⌘↵`).

Claude fills in the form: title, description, type, priority, labels, parent, dependencies,
and design notes or acceptance criteria if you described them. Nothing is created yet. The form
opens with a banner saying Claude filled it in; check and change anything, then click **Create
Issue** as usual. **Edit Description** goes back to your text to change it and try again.

- **Possible duplicates.** If existing issues, open or closed, look like they already cover
  the same thing, a banner lists them with Claude's reason. **Link as Related** adds a
  `related:` dependency on that issue.
- **Suggestions, if you ask.** If your description asks for ideas (*"suggest something more
  intuitive"*), a list of Claude's own appears above the form's fields. **Add to Design** puts
  one in the design notes, marked as a suggestion from Claude; the rest aren't saved with the
  issue. **Dismiss** hides the list.
- **Your original text is kept.** It is put in the new issue's **Notes**, quoted under
  "Original request from *your initials*, *date*", so nothing you wrote is lost.
- **Only real issue ids.** Claude gets a list of this project's issues to link to: every issue
  that isn't closed, closed issues whose words match your description, the most recently
  changed closed issues, and any issue you name by id. Any id it returns that isn't on that
  list is left out, and the banner says which.

This sends your description and that issue list (ids, titles and the start of each
description) to the Anthropic API, using the model, effort and output limit from the review
settings, billed to your API key. Each request and Claude's answer are saved in
`~/Library/Logs/BeadsTracker/briefs/` (files ending `-new-issue.json`). **Stop** cancels a
request that is taking too long.

### Filling in the form

Fill in at least the **Title** (marked `*`), then click **Create Issue** or press `⌘↵`.
**Create & Add Another** creates the issue and keeps the sheet open for the next one; **Clear**
empties the form and your description.

A green banner shows the new issue's ID, with **Copy ID** to put it on the clipboard.

The form mirrors `bd create-form`:

| Field | `bd create` flag | Notes |
|---|---|---|
| Title | `--title` | Required |
| Description | `--description` | Multi-line |
| Type | `--type` | task, bug, feature, epic or chore, plus any other type `bd types` lists for the repository (such as decision, spike or a custom type) |
| Priority | `--priority` | P0 (critical) to P4 (backlog); P2 by default |
| Assignee | `--assignee` | Username or email |
| Labels | `--labels` | Comma-separated |
| External Reference | `--external-ref` | e.g. `gh-123` |
| Parent | `--parent` | The epic or issue this one belongs under; the new issue gets a child id such as `bd-a3f8.1` |
| Dependencies | `--deps` | Comma-separated, e.g. `blocks:bd-15, related:bd-20` |
| Design Notes | `--design` | Multi-line |
| Acceptance Criteria | `--acceptance` | Multi-line |
| Notes | `--notes` | Multi-line; holds your original text when Claude filled in the form |

### Drafts

If you quit while the create form (or your description in Describe mode) has unsaved content, Beads Tracker asks first: **Save Draft
& Quit** keeps what you typed, **Discard & Quit** throws it away, and **Cancel** keeps the app
open. Next time you open the form, a banner offers to **Resume** the draft or **Discard** it.

An unsent [reply or note](reviewing.md#reply-in-notes) in the detail panel is kept without asking.

## Editing an issue

Open the edit sheet with the pencil on a detail card, **Edit** in the detail panel's toolbar,
**Edit…** in a row's right-click menu, or by double-clicking a row. Change any of the fields
above, then click **Save** (`⌘↵`); **Cancel** (`Esc`) leaves the issue as it was.

The sheet also has:

- **Dates**: set or clear the **Due** and **Defer** dates.
- **Dependencies**: add one by typing an issue ID and picking its type (blocks, tracks,
  related, parent-child or discovered-from), or remove one with its button. These are applied
  straight away.
- **Notes**: saved with the other fields when you click **Save**. If you edited them and they
  have also changed elsewhere since you opened the sheet (a reply, or an agent's note), nothing
  is saved and the sheet says so, so that neither version is lost. To add a signed, dated line
  without opening the sheet, use the note button on a card instead (see
  [Reply in Notes](reviewing.md#reply-in-notes)).
- **Comments**: type a comment and click **Add**. If you click **Save** with a comment typed but
  not added, the app asks whether to add it or discard it.

## Describing changes in your own words

With an Anthropic API key saved, the wand button beside the note button on a card opens
**Describe changes**. Write what you want in plain words, for example *"bump to P1, this
blocks bt-elk, defer to next week"*, and click **Propose Changes** (`⌘↵`).

Claude proposes a list of single changes, each with a checkbox, saying what changes from what
to what, and a line on why:

| Change | Made with |
|---|---|
| Title, type, priority, assignee | `bd update --title / --type / --priority / --assignee` |
| Add to, or replace, the description, design or acceptance criteria | `bd update --description / --design / --acceptance` |
| Status (open, in progress, blocked, deferred) | `bd update --status` |
| Close, with a reason | `bd close --reason` |
| Add or remove a label | `bd update --add-label / --remove-label` |
| Due or defer date, set or cleared | `bd update --due / --defer` |
| Parent, set or removed | `bd update --parent` |
| Link: blocked by, blocks, related, discovered from | `bd link` |
| Remove a link | `bd dep remove` |
| Reply to a question the issue's brief is waiting on | `bd update --append-notes` |
| Your request, signed and dated | `bd update --append-notes` |

Untick anything you don't want, then click **Apply** (`⌘↵`). Each change runs as its own
`bd` command, in that order, with closing last. Each row shows a ✓ or ✗; a failed change
shows `bd`'s error, and the rest still run. **Edit Request** goes back to your text.

- **Your request is kept.** A change near the end of the list appends it to Notes as a signed, dated line
  (`CNG 2026-11-02: bump to P1, …`), like a [reply](reviewing.md#reply-in-notes). Untick it if
  you don't want it.
- **Answers.** If the issue already has a [Claude brief](reviewing.md#the-claude-brief) with
  open questions and your request answers any of them, each answer is listed as **Reply to** the
  question. It is added to Notes just as answering in the brief does, so the brief counts the
  question as answered. Your whole request is still added too.
- **Text fields.** "Add a criterion: all leaked keys are rotated" adds a line to the end of
  the acceptance criteria, in the same style as the lines already there. Claude replaces a
  whole field only when you ask it to rewrite or replace it. It never does that to a field
  longer than 4,000 characters, since Claude only sees the start of one that long.
- **Dates.** Relative dates ("next week", "Friday") are worked out from today and shown as
  dates.
- **What's left out.** Changes that would leave things as they are (already P1, already
  linked), ids that weren't in the issue list sent to Claude, and values the app doesn't set
  are listed under **Left out**. A change you asked for that Claude couldn't make is listed
  under **Not turned into a change**. Background such as reasons or timing isn't listed there,
  since it is already in the Notes line with your request.

This sends your request, the issue's fields and links, its description, design and acceptance
criteria, the end of its notes, any open questions from its brief, and the same
issue list as [describing a new issue](#describing-an-issue-in-your-own-words) to the Anthropic
API, using the review settings. Each request is saved in `~/Library/Logs/BeadsTracker/briefs/`
(files ending `-update.json`).

The text you type is kept until you apply the changes or click **Cancel**: if you select another
issue or quit, the panel is open again with your text when you come back to the issue. It is
also kept if none of the changes could be made, or if your request couldn't be added to Notes.
Claude's proposed changes are not kept; click **Propose Changes** again.

## Changing status

With one issue selected, the **Status** menu in the detail panel's toolbar sets it to Open, In
Progress, Blocked, Deferred or Closed. A row's right-click menu also has **Claim** (assign it
to you and mark it in progress, as `bd update --claim` does) and **Close**.

## Next

- [Reviewing issues](reviewing.md)
