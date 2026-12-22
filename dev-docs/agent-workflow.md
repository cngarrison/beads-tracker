# Working beads with agents

For CNG, and for Claude sessions acting as coordinator, triager, worker or reviewer. The agents are
defined in `.claude/agents/`. Adapted from the bb-saas workflow of the same name, without the parts
that only a monorepo with deployments needs.

One Claude session (the **coordinator**) drives the work. It hands beads to subagents with narrow
roles and never merges anything a reviewer hasn't passed. Everything stays local: only CNG pushes.

| Role        | Agent             | Does                                                                                  | Never                                           |
| ----------- | ----------------- | ------------------------------------------------------------------------------------- | ----------------------------------------------- |
| Coordinator | your main session | picks and claims beads, dispatches, relays CNG's decisions, merges when CNG asks      | merges without PASS or CNG's override; pushes   |
| Triager     | `bead-triager`    | ranks open beads, groups them into batches, proposes splits, writes questions for CNG | edits code; claims or closes beads              |
| Worker      | `bead-worker`     | implements one bead in its own worktree, tests, builds, updates the docs, commits     | pushes; touches `main`; guesses CNG's decisions |
| Reviewer    | `bead-reviewer`   | reads, tests and builds a branch afresh; returns `VERDICT: PASS / FIX / ESCALATE`     | edits code                                      |

For one obvious bead, just work it directly: a triage, three workers and three reviews cost several
times one session.

## The loop

1. **Triage.** The coordinator runs `bead-triager` and gets a ranked list, batches of beads that
   don't touch the same code, and questions for CNG.
2. **Decide.** The coordinator puts the questions to CNG with the triager's recommendations, and
   records each answer on the bead: `Decision (CNG <YYYY-MM-DD>): ...`. CNG may instead answer in
   the app, which adds signed `CNG <date> (re: ...)` lines to the notes; read the notes again
   before asking. A bead with unanswered questions is not dispatched.
3. **Work.** The coordinator claims each bead with the worker's branch name (below), then starts up
   to 3 `bead-worker` agents in the background with `isolation: "worktree"`, one bead each. It
   passes the bead id, branch name, claim actor and CNG's decisions. A worker that hits a decision
   stops and reports; the coordinator asks CNG and resumes the same worker.
4. **Review.** When a worker finishes, a fresh `bead-reviewer` gets the bead id, branch and
   worktree path.
   - `PASS`: "fix before merge" items go to the same worker, and a reviewer checks the new commits.
     Then the branch is ready for CNG to try.
   - `FIX`: the findings go back to the same worker, then review again. A second `FIX` on the same
     bead goes to CNG instead of looping.
   - `ESCALATE`: goes to CNG.
5. **Try it.** The agents can't use the app, so CNG gets the `To check in the app:` list and the
   command to open the worker's build: `make -C <worktree path> run`.
6. **Merge**, only when CNG asks, one branch at a time, following "Bringing a branch into main" in
   `CLAUDE.md`. If CNG overrides a verdict, note that on the bead.
7. **Wrap up.** Close beads whose branch passed review, noting anything CNG hasn't checked in the
   app yet. File beads for follow-ups worth scheduling, after a `bd search` for duplicates, linked
   with `--deps discovered-from:<id>`; drop the rest. Tell CNG what is ready, what is blocked and
   what was filed.

## Running `bd`

`bd` can't reach its database from inside the Bash sandbox. The project settings let it run outside,
but only when the whole Bash command is one `bd` command: no pipes, chaining, loops or `$(...)`.
Narrow the output with `bd`'s own options (`--status`, `--json`, `-n`).

**In a worktree**, `bd` reads the `.beads` settings committed on the branch, not the main checkout's,
and can fail with `Dolt server unreachable`. The `post-checkout` git hook prevents that by writing
the git-ignored `.beads/redirect` in new worktrees. If the file is missing (say, the worktree was
cut from a commit without the hook), write it once from the worktree's root:

```bash
echo "$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")/.beads" > .beads/redirect
```

## Testing

Keep it basic: a few simple tests of the logic a change touches, not full coverage.

- **Worth a test:** logic with a checkable answer and no window, such as parsing, matching,
  filtering and sorting, and a bug that is easy to reproduce that way. Everything seen in the window
  goes on the `To check in the app:` list. Don't restructure code only to make it testable.
- **With `make test`** (once bt-t27 adds it; check the `Makefile` for a `test` target): add the
  tests in the same branch and run them all.
- **Until then,** tests are optional. For risky logic, a small scratch program in `$TMPDIR` is
  enough: compile copies of the sources, with `@main` removed from `ContentView.swift`, together
  with a file that has its own `@main` and prints the checks.
- Never use real beads or live Claude requests in a test, and report what actually ran.

## Claiming

Every session runs as the same user, so a plain `--claim` succeeds even on a bead another session
holds. Claim with an actor that names the machine, the branch and a random token. Get `hostname -s`
and `openssl rand -hex 3` first, then write them out:

```bash
bd update <id> --claim --actor "claude@<machine>:claude/<bead-id>-<slug>#<token>"
```

If the claim is refused, someone else has it: don't use `--force`, tell CNG. Closing or releasing
the bead needs the same actor, which `bd show <id>` lists as the assignee.

## Questions for CNG

Questions go in the bead's notes (`--append-notes`), in this form:

```
Questions for CNG (triage <YYYY-MM-DD>):
- Q1. <question>? Recommended: <answer and why>.
```

"Needs you" in the app recognises the heading and lists each item, so CNG can answer there.

## Driving it (CNG)

Plain requests are enough:

- "Triage the open beads."
- "Run workers on batch 1, then review."
- "Review claude/bt-abc-foo."
- "Bring bt-abc into main." / "Override the reviewer on bt-abc and merge it."
