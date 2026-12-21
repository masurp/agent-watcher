#!/bin/sh
# Installs (or with "remove" uninstalls) the Agent Watcher recorder on another Mac.
#
#   recorder/install.sh <ssh-host>           install or update
#   recorder/install.sh <ssh-host> remove    stop and delete it; the history file stays
#
# The recorder is the app's own status script, run once a minute by launchd. Each run
# appends one line to ~/.aiwatcher/history.csv on that Mac, so its power, CPU, GPU,
# temperature, memory and running agents are on record even while no Agent Watcher is
# watching. The app fetches the file over ssh.
set -eu

host="${1:?usage: recorder/install.sh <ssh-host> [remove]}"
action="${2:-install}"
label="nl.masur.aiwatcher.recorder"
here="$(cd "$(dirname "$0")/.." && pwd)"

if [ "$action" = "remove" ]; then
    ssh "$host" "launchctl bootout gui/\$(id -u)/$label 2>/dev/null || true
                 rm -f ~/Library/LaunchAgents/$label.plist ~/.aiwatcher/recorder.py
                 echo 'Recorder removed. History kept in ~/.aiwatcher/history.csv'"
    exit 0
fi

# The script lives inside Metrics.swift, so the recorder is always the script the app runs.
script="$(awk '/static let script = #"""/ {on=1; next} /^"""#/ {on=0} on' "$here/Sources/AIWatcher/Metrics.swift")"
[ -n "$script" ] || { echo "could not read the script from Metrics.swift" >&2; exit 1; }

ssh "$host" 'mkdir -p ~/.aiwatcher ~/Library/LaunchAgents && cat > ~/.aiwatcher/recorder.py' <<SCRIPT
$script
SCRIPT

ssh "$host" "cat > ~/Library/LaunchAgents/$label.plist <<PLIST
<?xml version=\"1.0\" encoding=\"UTF-8\"?>
<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">
<plist version=\"1.0\">
<dict>
    <key>Label</key><string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/python3</string>
        <string>\$HOME/.aiwatcher/recorder.py</string>
        <string>record</string>
        <string>\$HOME/.aiwatcher/history.csv</string>
    </array>
    <key>StartInterval</key><integer>60</integer>
    <key>RunAtLoad</key><true/>
    <key>ProcessType</key><string>Background</string>
    <key>StandardErrorPath</key><string>\$HOME/.aiwatcher/recorder.log</string>
</dict>
</plist>
PLIST
launchctl bootout gui/\$(id -u)/$label 2>/dev/null || true
launchctl bootstrap gui/\$(id -u) ~/Library/LaunchAgents/$label.plist
# The first run takes a few seconds; wait for its line.
n=0; until [ -s ~/.aiwatcher/history.csv ] || [ \$n -ge 20 ]; do sleep 1; n=\$((n+1)); done
if [ -s ~/.aiwatcher/history.csv ]; then
    echo 'Recorder installed. Latest line of the history:'
    tail -1 ~/.aiwatcher/history.csv
else
    echo 'Recorder installed, but it has written nothing yet. Its errors, if any:'
    cat ~/.aiwatcher/recorder.log
fi"
