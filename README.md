# AI Watcher

A macOS menu bar app that shows all your open AI agent sessions in one place: which are working, which have finished and need a look, and which are waiting for your input. It watches [Claude Code](https://claude.com/claude-code), [pi](https://github.com/badlogic/pi-mono) and Hermes sessions, on your own Mac and on other Macs you reach over SSH.

The menu bar icon shows how many sessions need your attention. Click it to see the full list.

## Features

**Sessions**

- **One list, grouped by repository.** Sessions in subfolders of the same git repo are grouped together. Sessions on remote machines carry a host label.
- **Status at a glance:**
  - red spinner: working
  - yellow: finished since you last looked, or waiting for your input (a permission prompt or a question)
  - grey: idle
- **Model and context fill** for each session, e.g. `opus-5-5` with `421k · 42%` of its context window used.
- **Preview** of the agent's last message, or the question it is asking, for sessions that need you. For all other sessions it is in the hover tooltip.
- **Click to open:** opens the session's folder in VS Code, over Remote-SSH for remote sessions.
- **Notifications** when a session finishes or gets blocked on you, with a different sound for "needs your input". Clicking a notification opens that session.
- **Stale-session cleanup:** sessions idle for more than 12 hours fold away behind a bar that shows how many there are and how much memory they hold. You can end idle Claude Code sessions from there; the chat stays in history and can be resumed.
- **Token usage:** Claude Code tokens used on this Mac over the last 5 hours, today and the last 7 days.

**Machines**

One page per machine (this Mac and each SSH host) with:

- **Live graphs:** CPU, GPU, temperature and memory over the last 15 minutes.
- **Local models:** model servers (Ollama and MLX) with the model each has loaded and how much memory it holds.

## Requirements

- macOS 14 (Sonoma) or later, on Apple Silicon. Temperature and GPU readings rely on Apple Silicon sensors.
- Xcode or the Xcode Command Line Tools, to build.
- `python3` on every machine you watch. The one that ships with macOS is enough.
- VS Code, if you want rows to open sessions with a click.

## Build and run

```sh
./build.sh
open "build/AI Watcher.app"
```

`build.sh` compiles a release build and packages it as `build/AI Watcher.app`, signed ad hoc for local use. The app has no Dock icon; it lives only in the menu bar.

To keep it, move `AI Watcher.app` to `/Applications` and turn on **Launch at login** in its settings (the gear icon).

**Can't see the icon?** On a MacBook with a notch, macOS hides menu bar icons that don't fit, without telling you. Hold ⌘ and drag other icons out of the menu bar or rearrange them, or use a menu bar manager such as [Ice](https://github.com/jordanbaird/Ice).

## Watching other machines

AI Watcher can watch other Macs over SSH, for example a Mac Studio that runs local models. It installs nothing on them: each poll pipes a small, read-only Python script over SSH and reads the result.

1. Set up key-based SSH login, so that `ssh <host>` connects without a password prompt. The host can be a name from `~/.ssh/config`.
2. In AI Watcher, open settings (the gear icon) and enter the host under **SSH hosts**. Separate several hosts with commas.

The default host list is `studio`; replace it with your own. A host that can't be reached shows an error in the footer instead of breaking the list.

## How it works

AI Watcher only reads files and process information that the agents already keep. It changes nothing, with one exception: ending a session when you ask it to.

| Agent | Where the data comes from |
|---|---|
| Claude Code | Claude Code's session registry (`~/.claude/sessions/`), with busy/idle status per running process. Title, model, context fill and preview come from the end of each session's transcript in `~/.claude/projects/`; context window sizes come from Claude Code's cached model catalog. |
| pi | Running `pi` processes, matched to their session files in `~/.pi/agent/sessions/`. pi writes nothing to its session file until a reply is complete, so the app treats a pi process that is using CPU as working. |
| Hermes | Running Hermes processes only (see Limitations). |

Machine metrics come from macOS itself (`host_statistics`, `ioreg`, `vm_stat` and the Apple Silicon thermal sensors). None of them need administrator rights.

Polling intervals:

- every 2 seconds: local Claude Code sessions
- every 6 seconds: other local agents
- every 10 seconds: SSH hosts
- every 60 seconds: token usage

The machine page you have open refreshes every 2 seconds. With the panel closed, the app uses about 1–2% CPU and around 50 MB of memory.

## Privacy

Everything stays on your machines. AI Watcher makes no network requests other than the SSH connections to hosts you list. It sends nothing to Anthropic or anyone else, and it does not touch your credentials.

Notifications include the session's title and a line of the agent's last message. If that matters to you, turn notifications off in settings or hide their previews in System Settings → Notifications.

## Limitations

- **Claude limits:** AI Watcher shows token counts, not how close you are to your Claude plan's 5-hour or weekly limits. Claude Code doesn't store those on disk.
- **Token counts:** these cover Claude Code on the Mac running the app only, not your SSH hosts.
- **Hermes:** shown as "running" only, without busy/idle status, title or model. Hermes keeps its state in its own home directory, which a sandboxed setup typically makes unreadable to other users.
- **pi status:** pi can briefly show as working while you type in it, because its terminal interface uses CPU. This does not trigger a "finished" notification.
- **Waiting for input:** detection relies on a field Claude Code writes to its session registry (`waitingFor`). The app has not yet been seen to catch a real permission prompt with it.
- **Ending sessions:** this works for idle Claude Code sessions on the local Mac only.
- **File formats:** Claude Code's and pi's session files are internal and can change between versions without notice. If sessions stop appearing after an update, those formats are the first thing to check.

## Debugging

Two command-line flags help when something looks wrong:

```sh
# Print every detected session, model servers and token totals, then exit
"build/AI Watcher.app/Contents/MacOS/AIWatcher" --dump

# Render the panel to a PNG without opening it.
# Add a host name ("local" or an SSH host) for that machine's page, or --older to expand stale sessions.
"build/AI Watcher.app/Contents/MacOS/AIWatcher" --snapshot panel.png
```

## Project layout

| File | Purpose |
|---|---|
| `Sources/AIWatcher/ClaudeLocalScanner.swift` | Reads local Claude Code sessions and transcripts |
| `Sources/AIWatcher/Probe.swift` | Runs the session probe locally or over SSH; contains its Python script |
| `Sources/AIWatcher/Metrics.swift` | CPU, GPU, memory, temperature and model server readings |
| `Sources/AIWatcher/Usage.swift` | Token totals from Claude Code transcripts |
| `Sources/AIWatcher/Store.swift` | Polling, state, "seen" tracking, grouping and notifications |
| `Sources/AIWatcher/Notifier.swift` | macOS notifications |
| `Sources/AIWatcher/Views.swift` | The interface |
| `Sources/AIWatcher/main.swift` | App entry point and debug flags |

## License

Copyright © 2026 Philipp Masur.

Licensed under the [Creative Commons Attribution 4.0 International License](https://creativecommons.org/licenses/by/4.0/) (CC BY 4.0). You may share and adapt this work for any purpose, including commercially, as long as you give appropriate credit, link to the license and indicate if changes were made. See [LICENSE](LICENSE) for the full legal text.

AI Watcher is an independent project and is not affiliated with Anthropic, the pi project or Hermes.
