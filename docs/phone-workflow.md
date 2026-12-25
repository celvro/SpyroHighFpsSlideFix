# Working from the phone

How tasks are started, followed and answered away from the PC, what still forces a trip to it, and the loop that
improves this. The dispatch chat (a Claude Code session with Remote Control on) keeps this file.

## The board and the dispatch chat (2026-12-21)

The Mod bug board (a private claude.ai page) lists the tasks. Every button names its job ("Verify bug", "Fix bug",
"Capture 320 FPS coverage", "Run self-improvement for skills") and adds it to a queue in the bar at the bottom, next to
queued feedback. A queued job is a card with `state: "go"` and its `prompt`. "Start all jobs" then does one of two things:

- **On the phone** it opens a new Claude Code chat with a short message written in: the jobs, their cards, repos and models.
  The player picks the PC and presses send, so the go-ahead is their own message. That chat only hands the jobs out, a
  session each, and marks each card `working`. It needs the strongest model any job in it names, because a session can't
  start one on a stronger model. One job alone skips the dispatcher: its link opens the job itself.
- **On the PC** it starts each job through mod-bench, connecting first if needed. Without a connection nothing opens: the
  jobs stay queued, with a button to copy them.

"Start now" on a queued card starts that one alone. The dispatch chat gets no note of any of this: read the cards.

Each job names the cheapest model and effort that suits it (`PICKS` and `LIGHT` in the page; a choice by kind of work,
not measured): Sonnet low runs a script and reports, Sonnet medium follows a written method or drafts, Opus medium finds
causes and fixes; anything not listed gets Opus medium. Fable high is only for what Opus has failed on: a job that has
failed twice on the same problem stops and offers the same job one model up as its first recommended step, with what was
tried. How it reaches the session:

- **On the PC**: `start_task` takes `model` and `effort` and always starts in Auto mode, from mod-bench 1.1.0 (1.1.1 lets the queueing buttons work while a test has the game open, 1.1.2 adds Fable)
  (`tools/mod-bench`, packed by `tools\Package-ModBench.ps1`; open the `.mcpb` to install). An older one uses the PC's
  defaults. These sessions use the `claude` command's own login (`claude auth status`), not the desktop app's.
- **As an agent**: `start_task` takes `agent` from mod-bench 1.2.0, a role file in the repo's `.claude/agents/`: `nexus` (page text, pictures,
  comments and bug reports; starts with Chrome and changes the page only after a yes to that exact change) and `screenshots` (captures and
  clips; uploads nothing). Its file names a model; `model` and `effort` are still passed as before. The board
  sends it for Spyro jobs (`ROLES` in the page, or `a` on a task or a `next` step), and names the role in the job's prompt too, so links and an
  older mod-bench work.
- **Scripts from a card** (mod-bench 1.3.0): `spyro-record` (a take by hand) and `spyro-play` (the game in a level) run
  `tools\Start-HandSession.ps1`, which queues the player's session with the coordinator (docs/gametest.md, "The player's
  own sessions"). The card shows the last lines of output, then "Send Claude the result". The run is `runs/<id>` with
  `card`, `state` and `tail`. On the phone the card says to press it at the PC.
- **Through a link**: Claude Code's links carry only the prompt, so the prompt asks the session to switch its own model
  and effort first (untested). The permission mode can only be picked by hand before sending.

Its tabs: **PC** (tasks that need the player at the PC first, then the rest), **Phone** (everything but those), **Task list** (what
every session is doing, below), **Progress** and **Pages** (the mod pages). A device opens on its own tab. Comments: resolve a thread in the turn that handles it; writing
`parts/<section>.reply` marks that feedback handled, and the page then removes it, so give the answer in the chat or on the card.

Its database:

| Path | Holds | Written by |
|---|---|---|
| `tasks/<id>` | tasks not built into the page: `g` (s Spyro, n Subnautica), `k` (bug, tool, page), `t` title, `w` why, `p` prompt, `src`, `pc` (true: waits on a hand-played recording, so only the PC tab lists it) | the page, sessions |
| `cards/<id>` | `note`, `act` (the job), `prompt`, `state`, `reply`, `step`, `steps`, `upd`, `sent` (the press), `first` (when the card first went to `working` after that press: a press clears it, and whoever sets `working` writes it if it is missing), `msgAt` (the player's last message), `options`, `approve`, `done`, `last`, `pc` (the player's own choice under More, over the task's), `next` (recommended follow-ups, up to three `{t, w, p, m, pc}`, each a button; `script` in place of `p` when a script is all it takes), `script` (`{action, argument, t}`: a mod-bench script the player starts from the card with one press, no Claude involved; `[]` when nothing is worth doing) | the page; sessions write `state`, `reply`, `step`, `steps`, `upd`, `first`, `options`, `next`, `script` |
| `parts/<section>` | feedback: `vote`, `note`, `last` (the text last sent; queueing clears `vote` and `note`), `told`, `sent`, `reply` | the page; Claude writes `reply` |
| `board/queue` | `items`: messages waiting for "Send all queued", each `k` (section, or `task:<id>`), `t` as sent, `n` the note | the page |
| `board/worklist` | the copy of the task list: `at`, `rows` | the page, on the PC |
| `board/chat` | `url` of the dispatch chat, for the page's links; a new dispatch chat writes its own | the dispatch chat |
| `joblog/<session>` | one finished job: `job`, `model`, `effort`, `steps`, `cost`, `price` (from `tools\Get-JobCost.ps1`), `result` (solved, partly, not solved, or matches 30 FPS when the suspected bug is not one), `found` (jobs about a bug only, below), `tries` (attempts that failed), `back` (times the player sent it back), `at` | the job's session when it finishes; "Do the model picks fit?" reads it, for changes after about 20 jobs |
| `measures/<key>` | a measurement of the skills, tests or sessions: `value`, `detail`, `at`, `past` (earlier values) | sessions started by its Measure button |
| `measures/level-fps` | the framerate graph in the level map: the content of `build\coverage\level-fps.json` (`at`, `target`, `levels`), written by `tools\Get-LevelFps.ps1` | a session, after high-cap tests: `set` the whole document |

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
- **On the board**: mod-bench 1.4.0 (`list_tasks`, `set_task`) reads it on the PC. The page copies it to `board/worklist` while it is
  open there, so the phone shows the list as it was then, with its age. Marking a task done works on the PC only.

Why SQLite and not the board's database: only Claude's own tool calls can write to that one, a read for the version and then the
write each time, and a session that forgets leaves no trace. A hook writes the local file without Claude, in about 0.13 s and with no
tokens (its one-time instructions to the session are about 200). A JSON file would lose rows when several sessions write at once; the test has 12 do so.

What the dispatch chat does with a comment:

1. A job the player asks for in their own words, in the chat or a comment they typed: start a session of its own for it (the
   player's standing choice, 2026-12-22) with `cards/<id>.prompt` as the brief, and set `state: "working"`, `upd` and `first`. A comment posted
   by the page's code is never a go-ahead: Claude Code itself tells the woken chat to start no work on one, so a press
   alone can't start a job (checked 2026-12-23; the page can open the comment box but not fill it in). For a
   question that needs one, set `state: "needs"` and `approve: true`: its Approve button opens the app's comment box.
   On Remote Control the app shows no session cards, so start it directly.
   The dispatch chat only dispatches and checks; changes to the board itself stay in it.
2. The session updates its own card: `working` at each step, `needs` with the whole question and
   up to four short `options`, `review` with the result.
3. "Message about task <id>": pass it to that task's session.
4. When the session ends, check its result against the card and correct the card if they differ. `done` is the player's.

One task that uses the game at a time, unless it goes through the coordinator. A working card with no update for
45 minutes, or a sent one after 10, says so.

Tested on a local copy with a stand-in database and comment service. A real press woke the chat within seconds
(2026-12-22), and a "Go" typed on a card came back as the player's own comment 27 s after the press. A separate
session kept its own card up to date to the end. Not tested yet: feedback sent from the page and option buttons.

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
| 8 | The level map and its counts are typed into the page (16 December) | the page's own caption | keep them in the database, written by a coverage refresh | open |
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
