#!/bin/bash
# Stop the persistent machine once it has been idle for a while. Runs as root under
# aibox-dev-idle-stop.service. Off unless the user sets AIBOX_DEV_IDLE_STOP in aibox.conf:
# the launcher writes the minutes to /etc/aibox/idle-stop-minutes on every start, and 0
# (the default) keeps this service sleeping. The next aibox command boots the machine again.
#
# The machine counts as in use while any of these holds:
#   - a process injected by `container machine run` is running: an aibox shell, aibox exec,
#     aibox update. Inside the machine's PID namespace these have parent PID 0, whoever
#     they run as;
#   - the machine user (the host UID) has any process: an open shell, tmux, a nohup job, a
#     background daemon. Command lines matching a pattern in /etc/aibox/idle-ignore do not
#     count (AIBOX_DEV_IDLE_IGNORE), but their children still do;
#   - a launcher started a session less than the idle time ago (/run/aibox/last-activity),
#     which covers the moment between its sync step and the session it opens.
# So an open but idle terminal keeps the machine running: stopping must never kill the
# user's programs. Stopping releases the machine's memory and every host file handle its
# virtiofs cache pins.
#
# Written for bash 3.2 as well: the smoke tests run it on macOS against fixture files.
set -euo pipefail

etc="${AIBOX_IDLE_ETC:-/etc/aibox}"
proc="${AIBOX_IDLE_PROC:-/proc}"
activity_file="${AIBOX_IDLE_ACTIVITY:-/run/aibox/last-activity}"
lock_file="${AIBOX_IDLE_LOCK:-/run/lock/aibox-dev-sync.lock}"
interval="${AIBOX_IDLE_INTERVAL:-60}"
# Seconds per configured minute; tests shorten it.
unit="${AIBOX_IDLE_UNIT:-60}"
poweroff_cmd="${AIBOX_IDLE_POWEROFF:-systemctl poweroff}"

# Infrastructure of the user's own systemd instance (AIBOX_DEV_USER_SERVICES=on). It runs
# from boot and would otherwise keep the machine in use forever.
builtin_ignore=(
    '*/systemd --user'
    '(sd-pam)*'
    '*dbus-daemon*--session*'
    '*dbus-broker*'
)

now() {
    date +%s
}

read_minutes() {
    local value=""
    if [[ -r "$etc/idle-stop-minutes" ]]; then
        IFS= read -r value < "$etc/idle-stop-minutes" || true
    fi
    if [[ "$value" =~ ^[1-9][0-9]{0,5}$ ]]; then
        printf '%s\n' "$value"
    else
        printf '0\n'
    fi
}

user_uid() {
    local value=""
    if [[ -r "$etc/host-uid" ]]; then
        IFS= read -r value < "$etc/host-uid" || true
    fi
    [[ "$value" =~ ^[0-9]+$ ]] && printf '%s\n' "$value"
}

ignored() {
    local cmd="$1" pattern
    for pattern in "${builtin_ignore[@]}"; do
        # shellcheck disable=SC2053 # the pattern is a glob on purpose
        [[ "$cmd" == $pattern ]] && return 0
    done
    if [[ -r "$etc/idle-ignore" ]]; then
        while IFS= read -r pattern || [[ -n "$pattern" ]]; do
            [[ -n "$pattern" ]] || continue
            # shellcheck disable=SC2053
            [[ "$cmd" == $pattern ]] && return 0
        done < "$etc/idle-ignore"
    fi
    return 1
}

# Sets BUSY_REASON and returns 0 while the machine is in use. With "all" it prints every
# process that keeps the machine in use instead of stopping at the first, and skips the
# chain of processes it runs under (the session someone runs --check from).
busy_check() {
    local all="${1:-}" uid dir pid key value rest ppid owner arg cmd skip=" "
    BUSY_REASON=""
    uid="$(user_uid || true)"
    [[ -z "$all" ]] || skip=" $(ancestors) "
    for dir in "$proc"/[0-9]*; do
        pid="${dir##*/}"
        [[ "$pid" != 1 && "$pid" != "$$" && "$skip" != *" $pid "* ]] || continue
        ppid=""
        owner=""
        # The process may be gone by now; stderr is redirected first so that a failed
        # open stays quiet.
        while read -r key value rest; do
            case "$key" in
                PPid:) ppid="$value" ;;
                Uid:)  owner="$value" ;;
            esac
        done 2>/dev/null < "$dir/status" || continue
        [[ -n "$ppid" ]] || continue
        [[ "$ppid" == 0 || ( -n "$uid" && "$owner" == "$uid" ) ]] || continue
        cmd=""
        while IFS= read -r -d '' arg || [[ -n "$arg" ]]; do
            cmd="${cmd:+$cmd }$arg"
        done 2>/dev/null < "$dir/cmdline" || true
        # Kernel threads have no command line.
        [[ -n "$cmd" ]] || continue
        if [[ "$ppid" == 0 ]]; then
            BUSY_REASON="${BUSY_REASON:-session $pid: $cmd}"
            [[ -n "$all" ]] || return 0
            printf 'session %s: %s\n' "$pid" "$cmd"
        elif ! ignored "$cmd"; then
            BUSY_REASON="${BUSY_REASON:-user process $pid: $cmd}"
            [[ -n "$all" ]] || return 0
            printf 'user process %s: %s\n' "$pid" "$cmd"
        fi
    done
    [[ -n "$BUSY_REASON" ]]
}

# PIDs from this process up to (not including) PID 1, space separated.
ancestors() {
    local pid="$$" key value rest next out=""
    while [[ -n "$pid" && "$pid" != 0 && "$pid" != 1 ]]; do
        out="$out $pid"
        next=""
        while read -r key value rest; do
            [[ "$key" != PPid: ]] || next="$value"
        done 2>/dev/null < "$proc/$pid/status" || break
        pid="$next"
    done
    printf '%s' "$out"
}

last_activity() {
    local value=""
    if [[ -r "$activity_file" ]]; then
        IFS= read -r value < "$activity_file" || true
    fi
    [[ "$value" =~ ^[0-9]+$ ]] || value=0
    printf '%s\n' "$value"
}

# Leaves a line in ~/.aibox/machine/idle-stop.log on the host, where aibox status reads it.
host_log() {
    local state="" log uid
    if [[ -r "$etc/state-dir" ]]; then
        IFS= read -r state < "$etc/state-dir" || true
    fi
    [[ -n "$state" && -d "$state/machine" ]] || return 0
    log="$state/machine/idle-stop.log"
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" >> "$log" 2>/dev/null || return 0
    uid="$(user_uid || true)"
    [[ -z "$uid" ]] || chown "$uid" "$log" 2>/dev/null || true
}

# --check: list what keeps the machine in use right now (for troubleshooting; run it with
# sudo inside the machine). The session it runs from is left out.
if [[ "${1:-}" == "--check" ]]; then
    if ! busy_check all; then
        printf 'idle\n'
    fi
    exit 0
fi

idle_since="$(now)"
while true; do
    minutes="$(read_minutes)"
    t="$(now)"
    activity="$(last_activity)"
    (( activity <= idle_since )) || idle_since="$activity"
    if (( minutes == 0 )) || busy_check; then
        idle_since="$t"
    elif (( t - idle_since >= minutes * unit )); then
        # Take the launcher's sync lock first: a session starting right now either already
        # synced (and shows up as busy below), or waits until the machine is down and boots
        # it again.
        locked=1
        lock_open=0
        if command -v flock >/dev/null 2>&1 && { exec 8>"$lock_file"; } 2>/dev/null; then
            lock_open=1
            flock -n 8 || locked=0
        fi
        activity="$(last_activity)"
        if (( locked == 0 )) || (( activity > idle_since )) || busy_check; then
            idle_since="$(now)"
        else
            idle_minutes=$(( (t - idle_since) / unit ))
            echo "idle for ${idle_minutes} min (limit ${minutes}); stopping the machine"
            host_log "idle ${idle_minutes}m, stopped (limit ${minutes}m)"
            # shellcheck disable=SC2086 # the command is a word list on purpose
            if $poweroff_cmd; then
                exit 0
            fi
            echo "warning: '$poweroff_cmd' failed; trying again after the next idle period" >&2
            idle_since="$(now)"
        fi
        if (( lock_open )); then
            exec 8>&-
        fi
    fi
    sleep "$interval"
done
