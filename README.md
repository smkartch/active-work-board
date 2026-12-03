# Active Work

A native Mac app for my Claude Code agent flow. It shows what needs you, the agents that run, your ClickUp tasks by lane, the results to review, and the executor's queue. You can also do the work from it: refine a task in a chat, run an agent, review the result, and deploy, without leaving the app. The skills behind it are in [claude-skills](https://github.com/smkartch/claude-skills).

## Build and install

You need the Xcode command line tools (`xcode-select --install`). Full Xcode is not needed.

```sh
scripts/build-app.sh --install
```

This builds `build/Active Work.app` and copies it to `~/Applications`. Open it from there, and keep it in your Dock. Run the same command again after each change.

Checks that open no window and change nothing:

```sh
APP="$HOME/Applications/Active Work.app/Contents/MacOS/ActiveWork"
"$APP" --check                     # the projects, each task's status, and the Decide order
"$APP" --check-claude              # can the app find claude and your shell environment?
"$APP" --check-deploy my-service   # the deploy tools, the targets, and a dry run of the commands
"$APP" --print-daily-prompt        # the prompt that Run daily sends
"$APP" --render-daily 2026-12-01.md > page.html   # the newspaper page for an edition
```

## Pages

- **Projects** (⌘1): your work grouped by project, from the ClickUp tree (project → phase → task). Each project shows a progress bar, and each phase shows its tasks with one status each. Tasks with no project are in "Other work". At the top, a "Needs you" strip lists what waits on you.
- **Decide** (⌘2): one decision at a time, in the middle of the window. Return takes the main action, the other keys are on the buttons, → skips, and Esc goes back. The cards come in a fixed order: work that exists only on this Mac, failed ships, failed runs, results to review, pull requests to create, brief questions, then other messages.

- **Daily** (⌘3): your daily rundown as a newspaper page. **Run daily** runs the `daily` skill in the background, with a log. The run asks no questions and skips the hand-off to the daily review. The first section is the lead story, and the other sections flow in columns. Links open in the browser.

**One click rule:** a click on a task always opens its detail panel. Only the ↗ icon opens ClickUp.

The **detail panel** joins everything about one task: the stage row (Brief → Run → Review → Ship → Live), the next step, the actions, the agent's result, and the note thread.

**Undo:** each decision waits 10 seconds before the app writes it, with an Undo bar (⌘Z). Nothing leaves the app until then. If the app quits first, it writes the waiting decisions.

**Pull requests or merge:** each project has a ship setting (the menu on the project card). "Pull requests" means Approve pushes the branch and opens a draft pull request. "No PR · merge" means Approve merges the branch into the base branch and pushes it. A brief's `ship: pr` or `ship: merge` line overrides the project for one task. The Approve button names what will happen, and the decision file records the choice at the click.

**Notes:** each task has a note thread. Your notes, the agents' replies, and "Read by …" marks show there, and the box clears after you send. Tick "standing decision" for a rule that agents must keep to. A standing decision on a project applies to all its tasks.

## Do the work from the app

| Button | What happens |
|---|---|
| **Brief** | Shows the task's brief, with Open in editor and Show in Finder. |
| **Work on it** | Opens a new Claude Code session for the task, in its worktree when there is one. The session reads the brief and the notes, asks before it pushes, and reports back in the note thread. |
| **Refine** | Opens a chat with the refiner, next to the brief. The app runs `claude -p` with stream-json in the background. You answer in the app, and the brief updates as the refiner writes it. |
| **Run now** | Runs the executor for one ready task in the background, with a live log. The result comes to Decide. |
| **Deploy** | Tags the base branch and deploys to a test target, with live progress on the card. See below. |
| **Go live** | After a deploy of a release tag (not a dev tag) to a test target: asks the operations team for the live deployment, through your request tool. See below. |
| **Claude** (⌘J) | A chat in a panel at the side of the window, with the `active-work` agent from [claude-skills](https://github.com/smkartch/claude-skills). The agent knows the app and the flow's files. The app tells it what you look at: each message carries a line with the tab, the last item you opened, and its stage, and the app writes the same to `~/.claude/overnight/board/app-state.json`. So "this task" and "why did that fail?" work. |
| **Sync now** | Runs the ClickUp status sync now, with a log. |

Claude runs with `--permission-mode auto` and `--permission-prompts none`: anything that would need a prompt is refused. The skills keep their own guards.

## Deploy

The deploy pipeline is configurable, and its settings are private. The app reads `~/.claude/overnight/deploy.json`. Without that file, the app shows no Deploy button. Start from [`deploy.example.json`](deploy.example.json).

| Setting | Meaning |
|---|---|
| `shellInit` | Shell lines that run before each command, for PATH, credentials and shell functions. A Mac app does not get your shell's environment. |
| `repoRoots`, `baseBranch` | Where your repos are, and the branch to tag. |
| `targets`, `staticTargets` | A command that prints the targets as JSON (`jsonKey` picks the map), or a fixed list. |
| `targetPattern` | Only matching targets can be picked, for example `^staging`. Use it to keep the button on test targets. |
| `defaultTargets` | The target to preselect for each repo. |
| `versionMenu`, `tagCommand` | How to create the tag. `{menu}` is the number for major, minor or patch. `{tag}` is the tag the sheet showed. |
| `pushTagCommand` | How to push the tag. Default: `git push origin {tag}`. |
| `beforeTag`, `afterTag` | The other steps. A step with `"noCancel": true` cannot be stopped once it starts. |

Placeholders: `{repo}`, `{repoPath}`, `{base}`, `{menu}`, `{tag}`, `{lastTag}` (the release tag that the sheet bumps), `{target}`.

The app keeps these rules, whatever the config says:

- The sheet checks first: no uncommitted changes, no local commits that are not on origin, a release tag to bump, and a target that matches `targetPattern`. The app never guesses a target.
- Your click on **Deploy** is the confirmation. A new try goes back through the sheet and its checks.
- The order is fixed: update the base branch, the `beforeTag` steps, create the tag, check that HEAD carries exactly the tag the sheet showed (else remove it and stop), push only that tag, the `afterTag` steps, then switch back to your branch.
- One deploy for each repo at a time. The app asks before it quits while a deploy or an agent runs.
- Each deploy's steps and log are saved in `~/.claude/overnight/board/deploys/`.

## Go live

Go live needs a `goLive` section in the private deploy config (see `deploy.example.json`). The button shows only on a result whose task was deployed by the app with a release tag. The app runs your request tool, which asks its questions on stdin, and answers them from the `answers` template.

- **The request is reviewed before it is sent.** The app writes every answer except `finalAnswer`. It reads the request that the tool prints after `reviewMarker` as JSON, checks each field in `check`, and shows `previewField` (for example, the predicted deployments). Only your **Send request** click writes `finalAnswer`.
- **A guard stops the tool on end-of-file.** Many prompt tools read end-of-file as "yes". The app runs the tool behind a FIFO, and if the app's input closes first (Cancel, a crash, a quit), the guard stops the tool before it can read end-of-file. `--print-golive-guard` prints the script.
- **The tool version is pinned** with `versionCommand` and `expectedVersion`, because a new version can ask its questions in another order.
- **Count the answers exactly.** An extra blank line can answer the final yes/no question with its default. Test a new template with a stub in place of the command that sends, before you use it for real.
- Live targets come from the same targets command, filtered by `goLive.targetPattern`. `targetMap` preselects the live target for a test target.
- After a request is sent, the result shows **Live requested**. Ops does the deployment.

## Personal settings

Personal details stay out of the repo:

- **Refine folder:** the line `- refine folder: ~/code` in the "Active Work app" section of `~/.claude/overnight/config.md`. Refine and Run now start Claude there. Without the line, the app uses your home folder.
- **Deploy:** `~/.claude/overnight/deploy.json`, described above.
- **Bundle ID:** copy `local.env.example` to `local.env` and set `BUNDLE_ID`. Git ignores `local.env`. The build script writes the value into the app.

## Where the data comes from

The app reads local files every 5 seconds.

- `~/.claude/overnight/board/work/` — one file for each ClickUp task. The status sync writes them, with the project tree (`projectId`, `phaseId`, `parentId`) and the done tasks of each project.
- `~/.claude/overnight/board/items/` — one file for each executor result. The executor and the shipper write them.
- `~/.claude/overnight/board/decisions/` — your decisions. **Only this app writes them.** "Approve" is the shipper's permission to ship the branch, in the way that the file's `ship` field says.
- `~/.claude/overnight/board/notes/<task id>/` — the note threads, one file for each note. The app writes your notes; each agent writes its own replies.
- `~/.claude/overnight/board/app-settings.json` — the ship setting of each project, and the Decide cards on hold. Only this app writes it.
- `~/.claude/overnight/queue.md` and `ready/*.md` — the queue and the briefs.
- `~/.claude/overnight/board/daily/<date>.md` — one daily edition for each day. Claude writes Markdown with front matter (`headline`, `lede`, `since`, `codeToReview`). The app escapes all of it before it shows the page.

The full format is in "Board data" in `~/.claude/overnight/README.md`.

## Test without the real board

A decision file on the real board is permission to push, so test with the fixture in `fixtures/demo-board/`. Copy it first, because the app writes to it:

```sh
cp -R fixtures/demo-board /tmp/demo-board
ACTIVE_WORK_ROOT=/tmp/demo-board .build/debug/ActiveWork --check       # projects, statuses and the Decide order
ACTIVE_WORK_ROOT=/tmp/demo-board .build/debug/ActiveWork --self-test   # decide, Undo, notes, answers and holds
ACTIVE_WORK_ROOT=/tmp/demo-board ACTIVE_WORK_SNAPSHOT=/tmp/shot.png .build/debug/ActiveWork   # the app, with a window image every 2 seconds
```

`--self-test` refuses to run without `ACTIVE_WORK_ROOT`, and it never starts Claude.

## Layout

- `Package.swift`, `Sources/ActiveWork/` — the SwiftUI app:
  - `Project.swift` joins each task from its sources, derives its status, groups the projects, and builds the Decide cards.
  - `Views.swift` (Projects page), `Detail.swift` (detail panel and notes), `Decide.swift` (Decide page).
  - `Actions.swift` holds the decisions, Undo, notes, holds and sessions. `Notes.swift` reads and writes notes and the app settings.
  - `Deploy.swift` is the deploy pipeline, `Agents.swift` runs Claude in the background, `Daily.swift` is the daily run and the newspaper page, and `Runner.swift` runs shell commands.
- `fixtures/demo-board/` — a made-up board for tests.
- `Resources/` — the app bundle settings and the icon. `scripts/make-icon.swift` draws the icon.
- `scripts/build-app.sh` — builds, signs (ad hoc), and installs the app.
- `deploy.example.json`, `local.env.example` — templates for the private settings.
- `web/index.html` — the old claude.ai page. It is retired and no longer updates.

The command line tools have no SwiftUI `@State` macro plugin, so the views keep their state in small `ObservableObject` classes and `@AppStorage`.
