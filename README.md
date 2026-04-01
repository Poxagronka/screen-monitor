# Screen Monitor

macOS daemon that detects and blocks unauthorized screen recording on your Mac.

## What it does

- **TCC Monitor** — watches `log stream` for `kTCCServiceScreenCapture` events and auto-revokes permissions for apps not in your allowlist
- **Process Scanner** — polls every 5s for `screencapture`, screen sharing, VNC, OBS, and other recording processes
- **ARD Blocker** — detects Apple Remote Desktop agent and disables it
- **Corporate Spy Blocker** — kills Rippling/Vanta processes that attempt screen capture/mirroring
- **Notifications** — alerts via `terminal-notifier` with sound, clickable to open log in Console

## APP_CANDIDATE

> The following features are good candidates for a native macOS app (Swift/SwiftUI):

- **Menu bar app** with status icon (green = all clear, red = blocked something)
- **Allowlist management UI** — add/remove apps via drag-and-drop or picker instead of editing text files
- **Log viewer** — built-in log viewer with filtering instead of relying on Console.app
- **Notification center integration** — native `UserNotifications` instead of `terminal-notifier` dependency
- **TCC database reader** — read `/Library/Application Support/com.apple.TCC/TCC.db` directly for real-time permission status (requires Full Disk Access)
- **Login item** — register as a proper login item via `SMAppService` instead of LaunchAgent plist
- **Auto-update** — Sparkle framework for self-updates
- **System Extension** — use Endpoint Security framework for real-time process monitoring instead of polling `ps` every 5s

## Install (shell daemon)

```bash
# 1. Install dependency
brew install terminal-notifier

# 2. Copy script
cp screen-monitor.sh ~/.local/bin/screen-monitor.sh
chmod +x ~/.local/bin/screen-monitor.sh

# 3. Install LaunchAgent (edit paths in plist if needed)
cp com.user.screenmonitor.plist ~/Library/LaunchAgents/

# 4. Load
launchctl load ~/Library/LaunchAgents/com.user.screenmonitor.plist
```

## Configure

Edit the `ALLOWED_APPS` array in `screen-monitor.sh`:

```bash
ALLOWED_APPS=(
    "com.wanem.LightShot"
    "us.zoom.xos"
    "com.google.Chrome"
    "com.apple.screencaptureui"
)
```

Find an app's bundle ID:
```bash
mdls -name kMDItemCFBundleIdentifier /Applications/AppName.app
```

You can also add bundle IDs to `~/.local/log/screen-monitor-allowed.txt` (one per line) without restarting the daemon.

## Logs

```bash
# Live log
tail -f ~/.local/log/screen-monitor.log

# Daemon stdout/stderr
tail -f ~/.local/log/screen-monitor-stdout.log
tail -f ~/.local/log/screen-monitor-stderr.log
```

## Uninstall

```bash
launchctl unload ~/Library/LaunchAgents/com.user.screenmonitor.plist
rm ~/Library/LaunchAgents/com.user.screenmonitor.plist
rm ~/.local/bin/screen-monitor.sh
```
