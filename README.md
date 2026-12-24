# Agent Watcher

A macOS menu bar app that shows all your open AI agent sessions in one place: which are working, which have finished, and which are waiting for you. It watches [Claude Code](https://claude.com/claude-code), [pi](https://github.com/badlogic/pi-mono) and Hermes, on your own Mac and on other Macs you reach over SSH.

<p align="center">
  <img src="docs/panel.jpg" width="280" alt="The menu bar panel: a list of agent sessions grouped by project">
</p>

- **See who needs you.** The menu bar icon counts the sessions that need your attention, and a notification tells you when one finishes or asks a question.
- **Jump to it.** Press ⌃⌥A to open the panel or ⌃⌥D for the dashboard, and click a session to open its folder in VS Code.
- **Stay within your limits.** Claude plan limits, token use and how full each session's context is.
- **Watch the machines.** CPU, GPU, temperature, memory, power and loaded local models, per Mac.
- **Look back.** A dashboard with tokens, models, projects, energy and cost over time.

Everything stays on your machines: no account, no telemetry (see [Privacy](#privacy)).

![The dashboard's live page: sessions on the left, a column per machine on the right](docs/live.jpg)

![The dashboard's usage page: tokens per day by model, with the most used models and projects](docs/usage.jpg)

<p align="center"><em>All sessions, machines and numbers in these pictures are invented.</em></p>

> **Provided as is, without warranty.** I build Agent Watcher for myself and share it in case others find it interesting. I don't actively maintain it for anyone else: there is no support, issues and pull requests may go unanswered, and I may change anything in this repo at any time, without notice. If you want to rely on it, fork it. It also depends on details that the agents and macOS don't promise to keep stable, such as Claude Code's cached usage figures and SwiftUI's menu bar window, so an update to either can break it.

## Requirements

- macOS 14 (Sonoma) or later, on Apple Silicon. Temperature and GPU readings rely on Apple Silicon sensors.
- Xcode or the Xcode Command Line Tools, to build.
- `python3` on every machine you watch. The one that ships with macOS is enough.
- VS Code, if you want rows to open sessions with a click.

## Build and run

```sh
git clone https://github.com/masurp/agent-watcher.git
cd agent-watcher
./build.sh
open "build/Agent Watcher.app"
```

`build.sh` compiles a release build and packages it as `build/Agent Watcher.app`, signed ad hoc for local use. The app draws its own icon during the build (`--make-iconset`), from the same mark as the menu bar glyph and the panel header: three session rows, each a status dot and a context bar, red for working, yellow for needs a look, grey for idle. The app has no Dock icon; it lives only in the menu bar.

To keep it, move `Agent Watcher.app` to `/Applications` and turn on **Launch at login** in its settings (the gear icon).

**Can't see the icon?** On a Mac with a notch, macOS hides menu bar icons that don't fit, without telling you. Hold ⌘ and drag other icons out of the menu bar or rearrange them, or use a menu bar manager such as [Ice](https://github.com/jordanbaird/Ice).

## Features in detail

### Sessions

- **One list, grouped by repository.** Sessions in subfolders of the same git repo are grouped together. Sessions on remote machines carry a host label.
- **Status at a glance:**
  - red spinner: working
  - yellow: finished since you last looked, or waiting for your input (a permission prompt or a question)
  - grey: idle
- **Model and context fill** for each session, e.g. `opus-5-5` with `421k · 42%` of its context window used.
- **Preview** of the agent's last message, or the question it is asking, for sessions that need you. For all other sessions it is in the hover tooltip.
- **Click to open:** opens the session's folder in VS Code, over Remote-SSH for remote sessions.
- **Notifications** when a session finishes or gets blocked on you, with a different sound for "needs your input". Clicking a notification opens that session.
- **Several agents in one repo:** a yellow note when two or more agents are active in the same repository on the same machine, since they can overwrite each other's changes. Git worktrees count as separate repositories.
- **Keyboard shortcuts:** from any app, ⌃⌥A opens and closes the panel and ⌃⌥D the dashboard. Settings offers other combinations, or none.
- **Stale-session cleanup:** sessions idle for more than 12 hours fold away behind a bar that shows how many there are and how much memory they hold. You can end idle Claude Code sessions from there; the chat stays in history and can be resumed.
- **Claude plan limits:** how much of your plan's current session (5 hours) and weekly limits is used, with the time each resets: the same figures as Claude Code's Account & usage screen. Agent Watcher reads them from the copy Claude Code keeps in `~/.claude.json`. It needs no login or network, and it is as fresh as Claude Code's last check, shown as "as of". A notification tells you when a limit passes 80%, and again at 95%.
- **Token usage:** Claude Code tokens used on this Mac over the last 5 hours, today and the last 7 days.

### Machines

One page per machine (this Mac and each SSH host) with:

- **Live graphs:** CPU, GPU and temperature over the last 15 minutes.
- **Memory:** one bar split into app memory, wired, compressed, cached and free, as Activity Monitor splits it, with macOS memory pressure and swap use.
- **Top memory:** the ten apps holding the most memory, with each app's helper processes counted together (all of VS Code's helpers count as "Visual Studio Code"). AI agents and model servers are drawn in red.
- **Storage:** free space on the main disk, turning yellow below 15% free and red below 5%.
- **Power:** watts drawn by the whole machine, with a graph and the CPU, GPU and memory share. Read without admin rights where the Mac allows it (typically laptops); a desktop Mac may need a one-time sudo rule, see [Power on a desktop Mac](#power-on-a-desktop-mac).
- **Battery and uptime:** battery level on laptops, yellow below 20% and red below 10% when unplugged; time since the last restart.
- **Local models:** model servers (Ollama and MLX) with the model each has loaded and how much memory it holds.

### Dashboard

The expand button in the panel's header, or ⌃⌥D, opens the dashboard in its own window (the green button makes it full screen). It has four pages, each showing only the choices that apply to it (machine, agent, time span: 24 hours, 7, 30 or 90 days, a year, or everything recorded). Where charts are coloured by agent or machine, those choices double as the legend.

- **Live:** sessions that are working or need you in full, the others on one line each, with the Claude plan limits below; next to them a column per machine.
- **Usage:** what the agents did.
  - **Tokens** per hour, day or week, split by agent, by type (input, cache writes, output, cache reads) or by model, with totals, the number of model replies and the number of sessions. Split by model, the chart names up to four models of each agent (the largest, with a place kept for the newest), so local pi models appear beside Claude's much larger counts.
  - **How often each agent was used:** replies and sessions for Claude Code and pi, and hours open for all three. Hours open is the only measure for Hermes, whose files can't be read.
  - **Models and projects:** every model used, with its agent and number of replies, and the largest projects.
- **Energy:** kWh and cost at the electricity price set in settings (default €0.30 per kWh), average draw, a year at the current pace, watts and energy over time, kWh per week over the last 12 weeks, and a table per machine for fixed spans that also says how much of each was measured.
- **Machines:** CPU, GPU, temperature and memory over time.

Pointing at a chart shows the values at that time. Pointing at the ⓘ next to a figure explains how it is worked out.

History starts when you first run this version: machine measurements are recorded from then on. Token history also reaches back over every Claude Code and pi session file that still exists.

## Watching other machines

Agent Watcher can watch other Macs over SSH, for example a desktop Mac that runs local models. Those have to be Macs too: the scripts read macOS tools and sensors, so Linux and Windows machines are not supported. By itself it installs nothing on them: each poll pipes a small, read-only Python script over SSH and reads the result. The optional recorder is the one thing you can install there (see [Recording on another Mac around the clock](#recording-on-another-mac-around-the-clock)).

1. Set up key-based SSH login, so that `ssh <host>` connects without a password prompt. The host can be a name from `~/.ssh/config`.
2. In Agent Watcher, open settings (the gear icon) and enter the host under **SSH hosts**. Separate several hosts with commas.

The list is empty at first, so only this Mac is watched. A host that can't be reached shows an error in the footer instead of breaking the list.

### Power on a desktop Mac

On laptops, power is read without admin rights: the whole-system figure from the SMC sensor `PSTR`, the CPU, GPU and memory share from IOReport energy counters. On some desktop Macs these read 0 or never change unless read as root, so the card says "needs admin". To fix that, allow your user to run one exact `powermetrics` command without a password. On that Mac, in a terminal:

```sh
echo "$(whoami) ALL=(root) NOPASSWD: /usr/bin/powermetrics -n 1 -i 500 --samplers cpu_power\\,gpu_power\\,ane_power -f plist" \
  | sudo tee /etc/sudoers.d/aiwatcher-powermetrics >/dev/null
sudo chmod 440 /etc/sudoers.d/aiwatcher-powermetrics
sudo visudo -cf /etc/sudoers.d/aiwatcher-powermetrics     # must print "parsed OK"
```

The rule covers only that command with those arguments, not `powermetrics` in general (which could write files). The card then shows **POWER · CHIP**: CPU + GPU + Neural Engine, which powermetrics measures, rather than the whole machine. To undo: `sudo rm /etc/sudoers.d/aiwatcher-powermetrics`.

## How it works

Agent Watcher only reads files and process information that the agents already keep. It changes nothing of theirs, with one exception: ending a session when you ask it to. Its own history goes into its own folder (see [History](#history)).

| Agent | Where the data comes from |
|---|---|
| Claude Code | Claude Code's session registry (`~/.claude/sessions/`), with busy/idle status per running process. Title, model, context fill and preview come from the end of each session's transcript in `~/.claude/projects/`; context window sizes come from Claude Code's cached model catalog. |
| pi | Running `pi` processes, matched to their session files in `~/.pi/agent/sessions/`. pi writes nothing to its session file until a reply is complete, so the app treats a pi process that is using CPU as working. |
| Hermes | Running Hermes processes only (see Limitations). |

Machine metrics come from macOS itself (`host_statistics`, `ioreg`, `vm_stat`, `sysctl`, `top`, `pmset`, `statvfs` and the Apple Silicon thermal sensors). None of them need administrator rights. Reading every process's memory costs about a second of CPU, so the top-memory list is only read for the machine page you have open, at most every 6 seconds.

Polling intervals:

- every 2 seconds: local Claude Code sessions
- every 6 seconds: other local agents
- every 10 seconds: SSH hosts
- every 60 seconds: token usage

The machine page you have open refreshes every 2 seconds. With the panel closed, the app uses about 1–2% CPU and around 50 MB of memory.

### History

The dashboard's history is kept in `~/Library/Application Support/AI Watcher/history/` (the folder keeps the app's old name, so existing history carries over):

- **Machine measurements:** one line per machine per minute (CPU, GPU, temperature, memory, watts, and how many Claude, pi and Hermes processes ran), about 20 MB per machine per year. The app writes the lines for the Mac it runs on, averaged from its own readings.
- **Other machines:** without a recorder (see below), the app records them the same way, so their history has gaps whenever the app isn't running or can't reach them. With a recorder, the app copies the recorder's file every five minutes.
- **Token use:** every half hour the app scans the Claude Code and pi session files that changed, on this Mac and on each SSH host, and stores token counts per session, hour and model. Claude Code deletes old transcripts; the stored counts stay.

Energy is the sum of the measured minutes. Minutes nobody measured count as nothing, so with gaps the kWh figure is a lower bound.

### Recording on another Mac around the clock

To have a machine record itself, for example a desktop Mac that works overnight while your laptop sleeps, install the recorder on it:

```sh
recorder/install.sh <host>            # install or update
recorder/install.sh <host> remove     # uninstall; the history file stays
```

This copies the app's status script to `~/.aiwatcher/recorder.py` on that Mac and adds a launchd job that runs it once a minute. Each run takes about a second and appends one line to `~/.aiwatcher/history.csv`. The job belongs to your login session on that Mac, so after a restart it starts once you are logged in there (automatic login is enough). Update it by running the install again after you change the script.

## Privacy

Everything stays on your machines, including the history. Agent Watcher makes no network requests other than the SSH connections to hosts you list. It sends nothing to Anthropic or anyone else, and it does not touch your credentials.

Notifications include the session's title and a line of the agent's last message. If that matters to you, turn notifications off in settings or hide their previews in System Settings → Notifications.

## Limitations

- **Claude limits:** the plan limits are Claude Code's last reading. When Claude Code hasn't run for a while they can be out of date; a window whose reset time has passed shows 0%.
- **Token counts:** the line at the top of the session list covers Claude Code on the Mac running the app only. The dashboard's history covers Claude Code and pi on every watched machine.
- **Hours running:** an agent counts as running while one of its processes is open, whether or not it is doing anything. Claude Code uses almost no CPU while it works, so process activity can't tell the two apart; replies per day is the better measure of use.
- **Dashboard and the Dock:** while the dashboard window is open, the app shows a Dock icon.
- **Hermes:** shown as "running" only, without busy/idle status, title or model. Hermes keeps its state in its own home directory, which a sandboxed setup typically makes unreadable to other users.
- **pi status:** pi can briefly show as working while you type in it, because its terminal interface uses CPU. This does not trigger a "finished" notification.
- **Waiting for input:** detection relies on a field Claude Code writes to its session registry (`waitingFor`). The app has not yet been seen to catch a real permission prompt with it.
- **Ending sessions:** this works for idle Claude Code sessions on the local Mac only.
- **File formats:** Claude Code's and pi's session files are internal and can change between versions without notice. If sessions stop appearing after an update, those formats are the first thing to check.

## Tests

<details>
<summary>Show</summary>

```sh
python3 -m unittest discover -s Tests -p '*_test.py'   # the status script, recorder and token scanner (58 tests)
swift test                                            # thresholds, power, history, dashboard sums, window pinning, alerts, shortcuts (42 tests)
```

The Python tests load the scripts straight out of `Metrics.swift` and `UsageHistory.swift`, so they always test the scripts the app ships. Expected values are worked out by hand or taken from real command output. The tests for the machine pages and power were each checked by a mutation audit: a one-line change to the code it covers was applied and the test was seen to fail. The history and dashboard tests were spot-checked the same way with eight changes. The end-to-end tests run the real script on the machine running the tests and check relationships that must hold anywhere, for example that the memory segments add up to the installed RAM and that free disk space matches `df`.

</details>

## Debugging

<details>
<summary>Show</summary>

A few command-line flags help when something looks wrong:

```sh
# Print every detected session, model servers and token totals, then exit
"build/Agent Watcher.app/Contents/MacOS/AIWatcher" --dump

# Render the panel to a PNG without opening it.
# Add a host name ("local" or an SSH host) for that machine's page, or --older to expand stale sessions.
"build/Agent Watcher.app/Contents/MacOS/AIWatcher" --snapshot panel.png

# Render a dashboard page to a PNG: "live", "usage", "energy" or "machines", with a span
# (24h 7d 30d 90d 1y All) and a token split (agent type model)
"build/Agent Watcher.app/Contents/MacOS/AIWatcher" --snapshot-dashboard dash.png usage 30d type

# Draw the pictures in this README, from invented data (Sources/AIWatcher/Demo.swift)
"build/Agent Watcher.app/Contents/MacOS/AIWatcher" --demo-screenshots docs

# Fetch recorder history and scan token use once, and say what was found
"build/Agent Watcher.app/Contents/MacOS/AIWatcher" --sync

# Show that a pinned panel keeps its top-right corner through resizes and moves
"build/Agent Watcher.app/Contents/MacOS/AIWatcher" --pin-check
```

Set `AIWATCHER_DATA` to a folder to make the app read and write its history there instead of Application Support.

Window behaviour can't be seen from a terminal, so the app can be driven and observed from one. Start it with `AIWATCHER_DEBUG_LOG=<file>`; it then logs every position its panel is asked to take, and accepts commands as the object of the distributed notification `nl.masur.aiwatcher.debug`: `panel` (click the menu bar icon), `page:sessions`, `page:local` or `page:<host>`, `dashboard`, `shortcut:panel` or `shortcut:dashboard` (as if the keys were pressed), and `frames` (log every window's frame). `Sources/AIWatcher/DebugHook.swift` has the details.

**How the panel is pinned.** SwiftUI's menu bar panel overrides its frame setters to snap itself back under its icon, and undoes a frame set from inside a move or resize notification. `WindowPin.swift` therefore replaces those setters on the panel's class: each requested frame is rewritten to the top-right corner and applied with `NSWindow`'s own implementation. The panel also has one fixed height on every page, so it never resizes.

</details>

## Project layout

<details>
<summary>Show</summary>

| File | Purpose |
|---|---|
| `Sources/AIWatcher/ClaudeLocalScanner.swift` | Reads local Claude Code sessions and transcripts |
| `Sources/AIWatcher/Probe.swift` | Runs the session probe locally or over SSH; contains its Python script |
| `Sources/AIWatcher/Metrics.swift` | Machine status (CPU, GPU, temperature, power, memory, processes, storage, battery) and model servers; contains its Python script |
| `Sources/AIWatcher/Brand.swift` | The session-rows mark, drawn once for the app icon, the menu bar glyph and the panel header |
| `Sources/AIWatcher/DashboardLive.swift` | The dashboard's live page |
| `Sources/AIWatcher/Glass.swift` | The smoked-glass background of the panel and dashboard, and the title and segmented controls they share |
| `Sources/AIWatcher/WindowPin.swift` | Keeps the panel in the top-right corner, under the menu bar, instead of under its icon |
| `Sources/AIWatcher/DebugHook.swift` | Remote control and logging for debugging window behaviour |
| `Sources/AIWatcher/Usage.swift` | Token totals from Claude Code transcripts |
| `Sources/AIWatcher/UsageHistory.swift` | Token history per session, hour and model; contains its Python scanner |
| `Sources/AIWatcher/History.swift` | Machine history: the file format, minute averages, the store and its sums |
| `Sources/AIWatcher/DashboardData.swift` | Works out everything the history page shows |
| `Sources/AIWatcher/Dashboard.swift` | The dashboard window and its charts |
| `recorder/install.sh` | Installs the once-a-minute recorder on another Mac |
| `Sources/AIWatcher/Store.swift` | Polling, state, "seen" tracking, grouping and notifications |
| `Sources/AIWatcher/Notifier.swift` | macOS notifications |
| `Sources/AIWatcher/PlanAlerts.swift` | Decides when a Claude plan limit is worth a notification |
| `Sources/AIWatcher/HotKey.swift` | The keyboard shortcuts for the panel and the dashboard |
| `Sources/AIWatcher/Demo.swift` | Invented data for the pictures in this README |
| `Sources/AIWatcher/Views.swift` | The interface |
| `Sources/AIWatcher/main.swift` | App entry point and debug flags |
| `Tests/` | Python tests for the embedded scripts; Swift tests in `Tests/AIWatcherTests` |

</details>

## License

Copyright © 2026 Philipp Masur.

Licensed under the [MIT License](LICENSE). You may use, copy, change and share the code for any purpose, including commercially, as long as copies keep the copyright notice and license text. It comes without warranty.

Agent Watcher is an independent project and is not affiliated with Anthropic, the pi project or Hermes.
