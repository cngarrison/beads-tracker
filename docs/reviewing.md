# Reviewing issues

[User guide](README.md) › Reviewing issues

Issues written by agents can be long and dense, with the questions meant for you buried in the
notes. The bar above the detail cards helps you get through them.

![The review assistant turns an agent's dense notes into the decision waiting on you](images/beadstracker-review.png)

## Find in details

**Find in details** (`⌥⌘F`) highlights a word in every section and comment of the issues shown
in the detail panel, and counts the matches. (`⌘F` stays the list's search.)

Press `Return` or `⌘G` for the next match and `⇧⌘G` for the previous one, or use the arrows
beside the count. The panel scrolls to the match and shows it in orange; the count becomes your
place, such as *3 of 12*. After the last match it goes back to the first.

## Needs you

**Needs you** adds a box to the top of each card listing the questions and decisions waiting on
you, and highlights where they appear in the text. Click it to turn it on for the issues shown;
choose **Always Show** from its menu to turn it on for every issue (remembered across
relaunches).

By default the items are found with **built-in rules**, with no network: they look for question
sentences and phrases such as "decide whether", "decision needed" or "for CNG". For a clearer
picture, switch to Claude (see [Settings](#settings)) and get a brief instead.

## Reply in Notes

**Reply** to an item, or use the note button beside the pencil on a card, to add a line to the
issue's Notes (`bd update --append-notes`), signed with your initials and dated. Type your
answer and click **Add to Notes** (`⌘↵`):

```
CNG 2026-11-01 (re: (3) "Which option should we take?"): Option B. Keep it simple for now.
```

When the question is numbered or lettered in the issue (`(3)`, `2.`, `b)`, `Q4`), the reply
keeps that label, so your agents can tell which question it answers. Items that already have a
reply like this are marked ✓.

What you type is kept until you add it or click **Cancel** (`Esc`): you can select another issue,
or quit, and the reply is open again when you come back to the issue. You can have several
replies open at once; `⌘↵` and `Esc` apply to the one you are typing in.

Replies only ever add to Notes; nothing else in the issue changes, and you don't need to open
the edit sheet. (With the Claude brief, an answer can also make a change you tick; see below.)

## Ask Claude about an item

An item may mention something without saying where it is, such as "Question 2 in the design
note". Click **Ask Claude** on the item, then press `Return` to send the question already filled
in, *Which document or file does this refer to?*, or type your own first.

Claude reads the issue and answers in a sentence or two, with any documents it found listed
below: **Open** a file or web page, **Show in Finder**, or **Copy** the path. Files are looked for
in the repository folder. Scripts, folders and other files that aren't plain documents are only
shown in the Finder.

When this issue doesn't name the document, Claude can search the repository's other issues and
read the likeliest ones, such as the parent, before it answers. It says which issue the answer
came from. It makes only a few such lookups, each of which adds a few seconds, and doesn't see the
other issues' comments. The text of the issues it reads, and the titles and short excerpts of those
a search finds, are sent to Claude too.

It is one question and one answer: Claude doesn't open the files or remember earlier questions. If
it can't find the document, it says so.
Nothing is added to the issue. This needs an API key (see [Settings](#settings)), but works with
the built-in rules too.

## The Claude brief

With Claude chosen in the settings, the Needs you box becomes a **Brief**:

- A short summary of what the issue is about and where it stands, with the key points.
- Each item waiting on you as a plain question with its background and the options to choose
  from, the recommended one marked. **Show source** shows the original text.
- Pick options and add comments on as many items as you like, then click **Record answers in
  Notes** to add them all in one update. The brief is then remade from the new Notes, so the
  items you answered drop out.
- Some options come with a change to the issue that follows from them, shown under the option
  once you pick it: for example "Also: Defer until: none → 2026-11-09" for *hold off until next
  week*, or "Also: Close the issue" for *drop it*. These can change the status, close the
  issue, set the priority, due or defer date, or add or remove a label. They are ticked; untick
  any you don't want. Recording then makes the ticked changes (the button says how many) before
  adding your answers to Notes. A change that would leave the issue as it is isn't offered.
- Items Claude considers already answered are listed under **Answered**, with the line it took
  as your answer, so you can see why something isn't waiting on you.

You can also answer in plain words with
[Describe changes](creating-and-editing.md#describing-changes-in-your-own-words): it adds a reply
for each of the brief's open questions that your request answers.

Answers you have picked or typed but not recorded are kept, along with their brief, if you
select another issue or quit. If a new brief no longer asks a question you had answered, or
no longer offers the option you picked, your answer is moved to an open [reply](#reply-in-notes) on the card, naming the question: add it to
Notes or cancel it. (A change that was ticked under the option isn't carried over.)

A brief is made once per issue. If the issue changes some other way, the brief says it is out
of date; click ↺ or **Refresh** to make a new one.

Two things help when a brief surprises you:

- **Request & response** shows the brief's saved request and Claude's raw answer in the Finder
  (a JSON file in `~/Library/Logs/BeadsTracker/briefs/`).
- A stopwatch line under the brief shows how long it took; hover over it to see where the time
  went (connecting, waiting for Claude, the app) and how many tokens were used.

Using Claude sends the issue's content to the Anthropic API, and is billed to your API key.

## Settings

The gear on the review bar holds the review settings:

- **Sign replies as**: your initials. By default, the initials of your macOS account name.
- **Find questions and decisions with**: the **built-in rules** or **Claude**.
- **Anthropic API key**: needed for Claude, here, in the create sheet's **Describe** mode and
  in **Ask Claude** and **Describe changes** on a card (see
  [Creating and editing issues](creating-and-editing.md#describing-an-issue-in-your-own-words)).
  It is kept in your Keychain; **Remove** deletes it. Model, Effort and Output limit apply to
  all of them.
- **Model**: Claude Haiku (`claude-haiku-5-5`) by default. The menu lists the models your key
  can use, so a newer model needs no app update.
- **Effort**: how much Claude thinks before writing; `low` by default. Lower is faster and
  cheaper; higher may judge tangled issues better.
- **Output limit**: the most Claude may write for one brief, its thinking included (32K tokens
  by default, up to 128K). A brief on an issue with many decisions can need more; if one is cut
  off, raise the limit or lower the effort. You pay only for what is written.

## See also

- [How the Claude brief works](../dev-docs/claude-brief.md), for developers
