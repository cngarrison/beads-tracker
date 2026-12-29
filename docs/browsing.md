# Browsing and filtering

[User guide](README.md) › Browsing and filtering

![The issue list](images/beads-tracker-issues.webp)

The list shows every issue in the repository. Epics expand to show their children, and the
list stays fast with a thousand issues because filtering, searching and sorting happen in
memory, without running `bd` each time.

The count above the list, such as *281 issues · 234 top-level*, covers every issue that matches
the filters, including children under collapsed rows. Top-level issues are the ones not nested
under another. When nothing is nested, only the total is shown.

When an issue matches the filters or search but its parent doesn't, the parent is still shown,
dimmed and expanded, so you can see where the issue belongs. Dimmed parents aren't counted.

## Filter, sort and group

The menus above the list filter by **status**, **priority**, **type** and **label**. The type
menu lists the types `bd` accepts for the repository, including custom ones set with
`types.custom`. The label menu lists the labels in use and shows issues with any of the labels
you tick. The sort menu orders
the list by:

- **Priority**: highest first, then newest created (the order `bd list` uses)
- **Last Modified**: most recently changed first. An epic counts the changes to its visible
  children, so it rises when work happens under it.
- **Created**: newest first
- **Status**: In Progress first, then Open, Blocked, Deferred and Closed; within a status, priority order

Children are sorted the same way within their parent.

**Group By**, in the same menu, divides the list into sections by **Type**, **Status**,
**Assignee** or **Label**, with the sort applied within each. A section's header shows how many of
its issues match the filters, children included.

- Children stay under their parent, in the parent's section. Grouped by status, an In Progress
  child of an open epic is under Open. A dimmed parent is in the section for its own value.
- Grouped by label, an issue is listed under each of its labels, so the sections can add up to
  more than the count above the list.
- Issues without a type, assignee or label are in a last section, such as **No label**.

## Search

Click the search field or press `⌘F`. The menu beside it picks what to search:

- **Title**, **Description** or **Notes**, or **All Content** for all three. Matching is
  case-insensitive, and the filters still apply.
- **Comments**: the text of the issues' comments; the filters still apply. Comments are loaded
  when you choose this, so the first results can take a moment, and are kept up to date while it
  stays chosen. **All Content** doesn't include them.
- **ID**: type one or more IDs separated by spaces or commas. Matching issues are shown
  whatever their status, priority, type or labels; the filter menus dim while they are ignored.

Each window remembers its filters, sort, grouping, search scope and search text when you quit and reopen the
app, so an ID search for the issues you are working on is still there next time. Clear the
search field to see the full list again.

## Select issues

Click a row to show the issue in the detail panel. `⌘`-click, `Shift`-click or drag to select
several; the panel then shows a card for each. **Hide Details** / **Show Details** in the
toolbar hides or shows the panel, and you can drag the divider to resize it.

Each card shows the issue's description, design, acceptance criteria, notes, comments,
dependencies, children and dates. On a card:

- the ID button copies the ID
- the pencil edits the issue (so does double-clicking its row); see
  [Editing an issue](creating-and-editing.md#editing-an-issue)
- the note button adds a signed, dated line to Notes; see
  [Reviewing issues](reviewing.md#reply-in-notes)
- the wand button describes changes in your own words for Claude to propose; see
  [Describing changes](creating-and-editing.md#describing-changes-in-your-own-words)

With one issue selected, the panel's toolbar also has **Edit**, a **Status** menu (Open, In
Progress, Blocked, Deferred, Closed), **Copy** (the issue as Markdown) and **Refresh**.

The bar above the cards holds **Find in details** and **Needs you**, described in
[Reviewing issues](reviewing.md).

## Right-click a row

The row's menu has **Edit…**, **View Detail** (the full issue in its own sheet), **Copy ID**,
**Copy Title**, **Copy Details as Markdown**, and **Claim** or **Close** when they apply.

## Copy several issues

**Copy Issue** / **Copy Issues** in the list's toolbar copies the selected issues as Markdown,
for pasting into a chat, a document or an agent's prompt.

## Next

- [Creating and editing issues](creating-and-editing.md)
- [Reviewing issues](reviewing.md)
