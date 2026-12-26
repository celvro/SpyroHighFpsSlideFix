# The Mod bug board

How tasks are started, followed and answered on the Mod bug board, and the loop that improves this.

## The board (on this PC since 2026-12-25)

`tools\Open-Board.ps1` opens the Mod bug board at http://localhost:8766 and starts its server when none runs. Only this PC can open it, and your phone
once that is set up (below). It replaces the claude.ai page, whose database only Claude could write and which needed the mod-bench extension to start anything.
The sections below this one that mention a phone or the dispatch chat describe that older setup.

- `tools/board/server.js`: serves the page and does what needs doing without Claude: starts jobs, passes answers on, runs the approved scripts
  (`tools/mod-bench/server/index.js`, the extension's code). It takes over new code by itself after a merge, once no script runs.
- `tools/board/index.html`, `client.js`: the page. Edit the file and reload. Its tabs: **Jobs**, **Task list**, **Progress**, **Pages**.
- `tools/board/store.js`: the command sessions use to read and write the board (its first lines list the commands). The documents are in
  `build\tasks.db`, beside the task list.

A job, from press to result:

1. A button puts the job in the queue: its card gets `state: "go"` and its `prompt`. "Start all jobs" or "Start now" adds `start`.
2. The server claims the card, so nothing starts twice, and starts a background session (`claude --bg`, Auto mode) on the model and effort the
   button showed. Three work at once; the rest wait their turn. A job that uses the game still goes through the coordinator.
3. The session writes its steps, its question (`needs`) or its result (`review`) to the card, and the page shows it within a second.
4. An answer or a note goes into that same session as the player's next message: the server waits for the end of its turn, and of any background
   run of its own, then stops it and resumes it with the message. A session that is gone is replaced by a new one with the job, the last report
   and the message. One that is open in the Claude app gets it from the watcher (below); without a watcher the card says so and keeps the text.
5. `done` is the player's. When a session ends without reporting, the server puts its card back to `needs`.

**The watcher** is a Claude session that sleeps until a message is there: `store.js mail wait`, running in its background, ends with the message and so wakes it. It gets
what the server can't pass on by itself: "Just tell Claude" under Add a task, feedback on a section, and answers to a session that is open in the Claude app. It runs an
approved script, starts a worker with a card of its own, or writes to the running session, and its outcome shows under the message.
Its rules are in `tools/board/watcher.md`. It ends with its session: ask Claude to start the watcher again. About 6 minutes after
one stopped the board says so, and feedback starts a session as before.

**From the phone:** `tools\Open-Board.ps1 -Phone`, once, with Tailscale installed and signed in on the PC and the phone. It has Tailscale pass
`https://<this PC>.<network>.ts.net` on to the board and prints that address. The server still listens on this PC only, and takes forwarded calls just for
that address and your own Tailscale login (`build\board-phone.json`). The PC must be on and awake. Never use Tailscale Funnel or ngrok for it: those are public.
Undo: `tailscale serve reset`, and delete that file.

A press on the board counts as the player's word to that session, also for a merge (`approve`). Only a Nexus change still needs a yes in the
session itself. Other web pages can't press anything: the server takes calls only from its own page.

Each job names the cheapest model and effort that suits it (`PICKS` and `LIGHT` in the page; a choice by kind of work,
not measured): Sonnet low runs a script and reports, Sonnet medium follows a written method or drafts, Opus medium finds
causes and fixes; anything not listed gets Opus medium. Fable high is only for what Opus has failed on: a job that has
failed twice on the same problem stops and offers the same job one model up as its first recommended step, with what was tried.
Spyro jobs can run as a role from `.claude/agents/` (`ROLES` in the page, or `a` on a task or a `next` step): `nexus` or `screenshots`.

| Document | Holds | Written by |
|---|---|---|
| `tasks/<id>` | tasks not built into the page: `g` (s Spyro, n Subnautica), `k` (bug, tool, page), `t` title, `w` why, `p` prompt, `src`, `pc` (true: waits on a hand-played recording) | the page, sessions |
| `cards/<id>` | the player's: `note`, `act` (the job), `prompt`, `sent`, `start`, `done`, `last`, `pc`. The server's: `run` (repo, name, model, effort, agent), `session`, `inbox` (messages not passed on yet), `fail`. The session's: `state`, `ask`, `reply`, `step`, `steps`, `options`, `approve`, `next` (up to three `{t, w, p, m, a, pc}`, or `script` in place of `p`), `script` (`{action, argument, t}`, started from the card with one press). `upd` and `first` fill themselves in | as listed |
| `parts/<section>` | feedback on a section: `vote`, `note`, `last`, `told`, `sent`, `reply` | the page; a session writes `reply` |
| `board/queue`, `board/order`, `board/news` | messages not sent yet, the order of the tasks, the notice at the top | the page |
| `runs/<id>` | a script started from the page: `action`, `argument`, `card`, `state`, `tail` | the page |
| `mail/<id>` | a message for the watcher: `kind` (message, feedback, session), `text`, `card`, `state` (new, taken, done, failed), `reply` | the page; the watcher closes it |
| `joblog/<session>` | one finished job: `job`, `model`, `effort`, `steps`, `cost`, `price` (from `tools\Get-JobCost.ps1`), `result` (solved, partly, not solved, or matches 30 FPS when the suspected bug is not one), `found` (jobs about a bug only, below), `tries`, `back` (times the player sent it back), `at` | the job's session when it finishes |
| `measures/<key>` | a measurement of the skills, tests or sessions: `value`, `detail`, `at`, `past`, `fix` or `ok` | sessions started by its Measure button |
| `measures/coverage`, `measures/level-fps` | the coverage numbers and the framerate graph: `build\coverage\board.json` and `level-fps.json`, stored whole with `set` | `Get-CoverageBoard.ps1 -Store` (the page's "Refresh the coverage report", and the end of a mirror session); a session, after high-cap tests |

`found` in the job log is how the job's bug was first noticed, not how it was fixed, so a bug a player reported and the
test room confirmed is `report`. `Get-JobCost.ps1 -Found <word>` checks the word and prints it with the cost:

| `found` | The bug was first noticed by | Letter in docs/process-review.md |
|---|---|---|
| `user` | the player, while playing | U |
| `report` | someone else's report: Nexus, or passed on by the player | R |
| `probe` | a probe measurement during other work | P |
| `replay` | a level replay | LR |
| `test room` | a character or animation test room | CT |
| `scanner` | an offline scanner (steps, events, native timers) | SS |
| `predictor` | the stall predictor | SP |
| `tour` | a world tour | T |

A job about a bug writes it whatever the result, because the cost of a method includes its dead ends: a report that
matches 30 FPS is `report` with that result, and a search that turned up nothing names the method it searched with.
Follow-up jobs on the same bug keep its word. Other jobs (docs, tools, coverage, pages) leave `found` out.

### The task list (2026-12-25)

One row for each piece of work a session does, with an id (T-12): status, next action, model and effort, merged or not, expected
end of a long run, PC only. `tools/tasks.js` keeps it in `build\tasks.db` (SQLite) in the main checkout; its first lines list the commands.

- **What fills itself in** (hooks in `.claude/settings.json`): the first message of a session makes the row, and each end of a turn
  writes status, model, effort and branch. A row stays `working` after a turn while a background task runs or its `eta` lies ahead.
  A row no session named leaves the list after a day.
- **What the session writes**: the title, `--eta` before a long run, `--action` when the player must do something, and `done`.
- **Merged** is worked out from git when the list is read: the branch's tip is in `main` but not on its first-parent line, so a
  fast-forward merge shows nothing. A branch without commits of its own shows nothing either.
- **On the board**, the Task list tab: **Needs you** (waiting for the player, or ready to check), **In progress**, **Not merged** and **Finished**.
  A finished task has a checkmark: pressed is read (`read` in the table), and a task a session finished by itself stays new until then. One
  that needs the player shows its card's question or recommended steps with their buttons, and one without a card has **Reply**, which
  writes to its session through a `reply-t-12` card. Any unfinished task has Close, for one that isn't needed any more (a session can start it again, the page can't).
- **Result** opens the last report of a task's card in its row, with a link to the card while that is under Jobs.
- **Review and merge** shows on an unmerged branch nobody works on that has no review stamp: its session runs both reviews first, and asks
  before the merge if they change what the branch does. **Merge** takes its place once its tip has the review stamp, or its session asks for the merge on its card, and nobody works on
  it. Either press only sends a message to the session with the branch, through its card (`merging` holds the commit) or a `merge-t-12` card
  made for it. The session does the merge, without a push. If the branch has moved since the page showed it, the press is refused.
- **Unreleased** lists, for each game, what `main` has that the last release tag doesn't (`tools/board/releases.js`): the changelog's
  Unreleased section, or without a changelog the commits in the folders `ships` names in the repo's `.claude/nexus.json`. **Start release**
  queues a job that prepares it with the deploy-nexus skill. It asks before the merge on the card, and before publishing in its own chat.

Why SQLite: a hook writes it without Claude, in about 0.13 s and with no tokens (its one-time instructions to the session are about 200), and
the board, the sessions and the scripts share one file. A JSON file would lose rows when several sessions write at once; the test has 12 do so.

## Gaps

| # | Gap | Evidence | Fix | State |
|---|---|---|---|---|
| 1 | A run started on the phone was a link: pick the PC and repo, check the text, send | the board's own instructions for phones | the send button, one per card | built; the phone link opens Claude Code with the job written in, untested on the phone |
| 2 | A `mod-bench` task that asks a question can only be answered on the PC (`claude agents`) | text on the board | app sessions, their questions shown on the card with an answer box | built, untested with a real task |
| 3 | Hand takes need the player at the PC | 4 regression takes, and the chases, fights and flights in `build\coverage\hand-takes.md` | stream the game to the phone (below) | needs a trial |
| 4 | `Record-RegressionTakes.ps1` prints its instructions in a terminal and waits for the Home key | the script | `replay-record start` / `stop` through `Invoke-Probe.ps1`, instructions in the chat | solved 2026-12-23: the board's Record button, instructions on the card (untested in the game) |
| 5 | The standard-input filter reads a DualSense on USB only | `tools/PadPipe/StandardPad.cs` | an XInput source for it, only if raw takes prove too loose | later |
| 6 | Clips and contact sheets stay in `build\` | `docs/video.md` | sessions send the contact sheet to the chat | a habit, no code |
| 7 | A task thought of on the phone had nowhere to go | tasks were fixed in the page's code | "Add a task" | built |
| 8 | The level map and its counts are typed into the page (16 December) | the page's own caption | keep them in the database, written by a coverage refresh | built 2026-12-25: `measures/coverage`; the jobs that capture coverage are told to refresh it |
| 9 | Nothing records what a phone task cost the player | no log | the log below | started |

If the PC restarts or the Claude app closes there, everything above stops, and nothing on the phone can bring it back.

## Remote takes with a Bluetooth controller

The controller (a PS5 pad, with an Android phone) pairs with the **phone**, not the PC. Parked until the board works well. A streaming app sends the picture out and the pad back in:

    controller -> phone (Moonlight) -> internet (Tailscale) -> PC (Sunshine) -> virtual Xbox pad -> game

Found on this PC: ViGEmBus 1.22 (Sunshine's docs ask for 1.17 or newer) and an RTX 5080. Not installed: Sunshine, Tailscale.

- **Latency does not spoil a take.** The recording holds the input the game received, frame by frame, so a delay in the
  stream only makes the playing harder. A dropped connection does spoil it.
- **Moonlight over Steam Link** as the first try: takes are recorded with the game started outside Steam's overlay
  (`docs/pad-standard.md`), and players report Steam Link pads failing when the overlay is off.
- **Two pads:** a replay's own virtual pad and the streamed one are both visible to the game. Disconnect the stream before replaying.
- **Y (talk) is not recorded** by level takes (`docs/probe.md`), so start a take after a conversation, not before it.

Easiest first, by what they ask of the player:

| Take | Level | Why it suits the phone |
|---|---|---|
| `wall-slide` | LS204 | a few seconds of charging along a wall, no timing |
| `fire-dragon` | LS322 | start the fight, then watch for 15 s |
| `lava-lizard` | LS212 | stand still for 15 s, but it starts from a conversation: check the Y rule first |
| egg thief chases | several | steering at speed; try once the first two work |
| `buzz`, bosses, flights | several | need quick reactions: leave for the PC |

Trial: at home on Wi-Fi first (Moonlight pairs on the home network), record `wall-slide` twice, replay both at 30, and
compare each with its own recording. It works if they repeat as well as takes made at the PC. Then once over mobile data.

## The loop

After each dispatched task the dispatch chat adds a row to the log, its Task written as `<act> (<card id>)` so that
`tools\Get-PhoneLog.ps1`, which adds the finished cards that are missing, knows it.
After five rows, or a week, it reviews them:

1. Which step cost the player the most: trips to the PC, waits on an answer, or work that had to be redone.
2. Pick **one** change that removes it, make it (or propose it, if it needs an install or an account), note it below.
3. At the next review, compare the same numbers. No better: take the change out again.

| Date | Task | Started from | Messages needed from the player | Trips to the PC | Longest wait on the player | Result, and was anything redone |
|---|---|---|---|---|---|---|
| 2026-12-22 | Measure (m-skill-clean) | board | press + go-ahead in the chat | 0 | over 6 h, press to go-ahead | "Finished without correction", the first job in its own session: 1 of 9 skill runs clean. The dispatch chat recounted the 9 runs in the logs, not the verdict on each; nothing redone |
| 2026-12-22 | Review the phone workflow | board | press + "Go" | 0 | 27 s from press to go-ahead | the review below; nothing redone |
| 2026-12-22 | Measure (m-skill-missed) | board | - | - | not recorded | done; from the card timestamps, not checked |
| 2026-12-22 | Capture 320 FPS enemy kills (high-kills) | board | - | - | 11.2 h, press to latest upd | review; from the card timestamps, not checked |
| 2026-12-22 | Measure (m-game-min) | board | - | - | not recorded | done; from the card timestamps, not checked |
| 2026-12-22 | Triage without the game (cov-LS105) | board | - | - | not recorded | done; from the card timestamps, not checked |
| 2026-12-23 | Review how the phone workflow is going (do-phone) | board | - | - | 64 s, press to latest upd | review; from the card timestamps, not checked |

"Result" is what was checked, not what the session claimed.

### Changes made by a review

First review, 2026-12-22 (two tasks, so early): the costliest step is the second go-ahead. Both presses stopped there, and one
has waited over 6 hours. Changed the same day: first the job button opened the comment box, then (typing "go" was still a nuisance) it opened
Claude Code with the job written in, so press, pick the PC, send is
the whole start, with no question in between. Compare: messages from the player per start, and the wait before work begins.

Starting point, from the usage report of 2026-12-20 (109 sessions): the most common trouble was Claude's own script bugs
wasting queued game runs, then a paused or busy coordinator. Median time before the player's next message: 3 minutes.
