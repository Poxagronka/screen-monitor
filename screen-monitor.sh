#!/bin/bash
# Screen Recording Monitor & Blocker Daemon
# Detects screen capture activity, auto-revokes unauthorized permissions, sends macOS notifications
# Monitors: screencapture processes, ARD agent, TCC permission changes, log stream events

LOG="$HOME/.local/log/screen-monitor.log"
KNOWN_PROCS_FILE="$HOME/.local/log/screen-monitor-known.txt"
ALLOWED_APPS_FILE="$HOME/.local/log/screen-monitor-allowed.txt"
CHECK_INTERVAL=5

# Apps you trust with screen recording — add bundle IDs here
# These will NOT be auto-revoked
ALLOWED_APPS=(
    "com.wanem.LightShot"
    "us.zoom.xos"
    "com.google.Chrome"
    "com.apple.screencaptureui"
)

log_msg() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG"
}

notify() {
    local title="$1"
    local message="$2"
    /opt/homebrew/bin/terminal-notifier \
        -title "$title" \
        -message "$message" \
        -sound Sosumi \
        -execute "open -a Console '$LOG'" \
        -group "screen-monitor" \
        2>/dev/null
    log_msg "ALERT: $title — $message"
}

is_allowed() {
    local app="$1"
    for allowed in "${ALLOWED_APPS[@]}"; do
        [[ "$app" == *"$allowed"* ]] && return 0
    done
    # Also check user-added allowlist file
    if [[ -f "$ALLOWED_APPS_FILE" ]]; then
        grep -qF "$app" "$ALLOWED_APPS_FILE" && return 0
    fi
    return 1
}

# Auto-revoke screen recording for a specific app
revoke_screen_recording() {
    local bundle_id="$1"
    if is_allowed "$bundle_id"; then
        log_msg "SKIP_REVOKE: $bundle_id is in allowlist"
        return
    fi
    log_msg "AUTO_REVOKE: Revoking screen recording for $bundle_id"
    tccutil reset ScreenCapture "$bundle_id" 2>> "$LOG"
    if [[ $? -eq 0 ]]; then
        notify "Screen Recording BLOCKED" "Auto-revoked screen capture for: $bundle_id"
    else
        notify "Revoke FAILED" "Could not revoke screen capture for $bundle_id — may need sudo"
    fi
}

# Initialize
log_msg "Screen monitor started (PID $$)"
touch "$KNOWN_PROCS_FILE"

# Write default allowed apps file if it doesn't exist
if [[ ! -f "$ALLOWED_APPS_FILE" ]]; then
    cat > "$ALLOWED_APPS_FILE" << 'ALLOWEOF'
# Apps allowed to have Screen Recording permission
# Add one bundle ID per line. Lines starting with # are ignored.
# Find bundle ID: mdls -name kMDItemCFBundleIdentifier /Applications/AppName.app
# Example: com.example.app
ALLOWEOF
    log_msg "Created allowlist file at $ALLOWED_APPS_FILE"
fi

# Start log stream monitor in background — watches for TCC screen recording events
monitor_tcc_log() {
    log stream --predicate '
        (subsystem == "com.apple.TCC" AND eventMessage CONTAINS "kTCCServiceScreenCapture")
    ' --style compact 2>/dev/null | while IFS= read -r line; do
        # Skip noise: preamble, headers, preflight checks, and "no records" confirmations
        [[ "$line" == *"Filtering the log data"* ]] && continue
        [[ "$line" == *"preflight=yes"* ]] && continue
        [[ "$line" == "Timestamp"* ]] && continue
        [[ -z "$line" ]] && continue
        # "has no MDM records" = MDM has NOT granted screen capture — this is GOOD, just log quietly
        if [[ "$line" == *"has no MDM records"* ]]; then
            log_msg "TCC_OK: No MDM screen capture grant detected (safe)"
            continue
        fi

        log_msg "TCC_EVENT: $line"

        # Extract bundle ID from the TCC event if present
        # TCC log format includes client identifiers
        bundle_id=$(echo "$line" | grep -oE '[a-zA-Z0-9_-]+\.[a-zA-Z0-9_.-]+\.[a-zA-Z0-9_.-]+' | grep -v 'com\.apple\.TCC' | head -1)

        if [[ -n "$bundle_id" ]]; then
            if is_allowed "$bundle_id"; then
                log_msg "TCC_ALLOWED: $bundle_id is in allowlist, no action"
            else
                notify "Screen Permission Change" "New screen capture access for $bundle_id — auto-revoking..."
                revoke_screen_recording "$bundle_id"
            fi
        else
            # Bundle ID hidden (<private>) — check running screen-capable processes
            # If all currently running screen capture consumers are allowed, suppress alert
            unknown_found=false
            while IFS= read -r running_bundle; do
                [[ -z "$running_bundle" ]] && continue
                if ! is_allowed "$running_bundle"; then
                    unknown_found=true
                    break
                fi
            done < <(lsappinfo list | grep -oE 'bundleID="[^"]+"' | cut -d'"' -f2 | sort -u)

            if $unknown_found; then
                notify "Screen Permission Change" "TCC screen capture event detected (client hidden). Check log for details."
            else
                log_msg "TCC_SUPPRESSED: client hidden but all running apps are in allowlist"
            fi
        fi
    done
}
monitor_tcc_log &
TCC_PID=$!

# Cleanup on exit
trap "kill $TCC_PID 2>/dev/null; log_msg 'Screen monitor stopped'; exit 0" SIGTERM SIGINT

# Main polling loop
while true; do
    # 1. Check for screencapture process (macOS built-in screenshot/recording tool)
    screencap_procs=$(ps -eo pid,ppid,user,comm 2>/dev/null | grep -i 'screencapture' | grep -v grep | grep -v "$$")
    if [[ -n "$screencap_procs" ]]; then
        while IFS= read -r proc; do
            pid=$(echo "$proc" | awk '{print $1}')
            user=$(echo "$proc" | awk '{print $3}')
            if ! grep -q "screencapture:$pid" "$KNOWN_PROCS_FILE" 2>/dev/null; then
                echo "screencapture:$pid" >> "$KNOWN_PROCS_FILE"
                if [[ "$user" != "$(whoami)" ]]; then
                    notify "Screen Capture Detected" "screencapture running as $user (PID $pid) — NOT your user!"
                else
                    log_msg "INFO: screencapture by current user (PID $pid) — likely your own screenshot"
                fi
            fi
        done <<< "$screencap_procs"
    fi

    # 2. Check if ARD Agent became active — kill it
    ard_status=$(launchctl list 2>/dev/null | grep 'com.apple.RemoteManagementAgent' | awk '{print $1}')
    if [[ "$ard_status" != "-" && "$ard_status" != "" && "$ard_status" != "-9" ]]; then
        if ! grep -q "ard_active" "$KNOWN_PROCS_FILE" 2>/dev/null; then
            echo "ard_active" >> "$KNOWN_PROCS_FILE"
            notify "Remote Desktop ACTIVE — BLOCKING" "Apple Remote Desktop agent detected! Attempting to disable..."
            # Try to stop ARD agent
            launchctl disable gui/$(id -u)/com.apple.RemoteManagementAgent 2>> "$LOG"
            log_msg "AUTO_BLOCK: Attempted to disable ARD agent"
        fi
    else
        sed -i '' '/ard_active/d' "$KNOWN_PROCS_FILE" 2>/dev/null
    fi

    # 3. Check for screen sharing processes
    sharing_procs=$(ps -eo pid,user,comm 2>/dev/null | grep -iE 'ScreensharingAgent|screensharingd' | grep -v grep)
    if [[ -n "$sharing_procs" ]]; then
        while IFS= read -r proc; do
            pid=$(echo "$proc" | awk '{print $1}')
            if ! grep -q "screensharing:$pid" "$KNOWN_PROCS_FILE" 2>/dev/null; then
                echo "screensharing:$pid" >> "$KNOWN_PROCS_FILE"
                notify "Screen Sharing BLOCKED" "Screen sharing process detected (PID $pid) — killing..."
                kill "$pid" 2>> "$LOG"
                log_msg "AUTO_BLOCK: Killed screen sharing process $pid"
            fi
        done <<< "$sharing_procs"
    fi

    # 4. Check for Rippling/Vanta processes doing suspicious things
    suspicious=$(ps -eo pid,user,comm 2>/dev/null | grep -iE 'rippling|vanta' | grep -iE 'capture|screen|record|observe|mirror' | grep -v grep)
    if [[ -n "$suspicious" ]]; then
        sus_pid=$(echo "$suspicious" | awk '{print $1}')
        notify "Suspicious Corporate Process — BLOCKING" "Rippling/Vanta screen process detected — killing PID $sus_pid"
        kill "$sus_pid" 2>> "$LOG"
        log_msg "AUTO_BLOCK: Killed suspicious corporate process $sus_pid"
    fi

    # 5. Check for new screen recording related processes
    new_screen_procs=$(ps -eo pid,comm 2>/dev/null | grep -iE 'screenrecord|obs |amethyst.*capture|vnc' | grep -v grep)
    if [[ -n "$new_screen_procs" ]]; then
        while IFS= read -r proc; do
            pid=$(echo "$proc" | awk '{print $1}')
            comm=$(echo "$proc" | awk '{print $2}')
            if ! grep -q "screenproc:$pid" "$KNOWN_PROCS_FILE" 2>/dev/null; then
                echo "screenproc:$pid" >> "$KNOWN_PROCS_FILE"
                notify "Screen Recording Process" "Detected: $comm (PID $pid)"
            fi
        done <<< "$new_screen_procs"
    fi

    # Cleanup stale PIDs from known file (keep it small)
    if [[ -f "$KNOWN_PROCS_FILE" ]]; then
        tmp=$(mktemp)
        while IFS= read -r entry; do
            pid=$(echo "$entry" | cut -d: -f2)
            if [[ "$entry" == "ard_active" ]] || kill -0 "$pid" 2>/dev/null; then
                echo "$entry"
            fi
        done < "$KNOWN_PROCS_FILE" > "$tmp"
        mv "$tmp" "$KNOWN_PROCS_FILE"
    fi

    sleep "$CHECK_INTERVAL"
done
