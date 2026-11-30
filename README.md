# Active Work

A native Mac app for my Claude Code agent flow. It shows what needs you, the agents that run, your ClickUp tasks by lane, the results to review, and the executor's queue. The skills behind it are in [claude-skills](https://github.com/smkartch/claude-skills).

## Build and install

You need the Xcode command line tools (`xcode-select --install`). Full Xcode is not needed.

```sh
scripts/build-app.sh --install
```

This builds `build/Active Work.app` and copies it to `~/Applications`. Open it from there, and keep it in your Dock. Run the same command again after each change.

To check the data without opening a window:

```sh
"$HOME/Applications/Active Work.app/Contents/MacOS/ActiveWork" --check
```

## Personal settings

Personal details stay out of the repo:

- **Refine folder:** the line `- refine folder: ~/code` in the "Active Work app" section of `~/.claude/overnight/config.md`. "Refine in Claude" opens its session there. Without the line, the app uses your home folder.
- **Bundle ID:** copy `local.env.example` to `local.env` and set `BUNDLE_ID`. Git ignores `local.env`. The build script writes the value into the app.

## Where the data comes from

The app reads local files every 5 seconds. Nothing goes over the network.

- `~/.claude/overnight/board/work/` — one file for each ClickUp task. The status sync and pickup jobs write them.
- `~/.claude/overnight/board/items/` — one file for each executor result. The executor and the shipper write them.
- `~/.claude/overnight/board/decisions/` — your decisions. **Only this app writes them.** "Approve" is the shipper's permission to push the branch and open a draft pull request.
- `~/.claude/overnight/queue.md` and `ready/*.md` — the queue and the briefs.

The full format is in "Board data" in `~/.claude/overnight/README.md`.

## Views

- **Now:** what needs you, the agents that run, and your tasks by lane. Click a heading to fold its section. "Refine in Claude" opens a new Claude Code session in your refine folder, with "Refine task <task id> for the agent flow." typed in.
- **To review:** results from the executor. Approve, Needs work, On hold or Reject, with a note.
- **Queue:** the private priority list for the executor.

## Layout

- `Package.swift`, `Sources/ActiveWork/` — the SwiftUI app.
- `Resources/Info.plist` — the app bundle settings.
- `scripts/build-app.sh` — builds, signs (ad hoc), and installs the app.
- `web/index.html` — the old claude.ai page. It is retired and no longer updates.

The command line tools have no SwiftUI `@State` macro plugin, so the views keep their state in small `ObservableObject` classes and `@AppStorage`.
