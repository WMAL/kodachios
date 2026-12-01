#!/bin/bash

# conky-watchdog.sh
# ===========================================================
#
# SPDX-License-Identifier: LicenseRef-Kodachi-SAN-1.1
# Copyright (c) 2013-2026 Warith Al Maawali
#
# This file is part of Kodachi OS.
# For full license terms, see LICENSE.md or visit:
# https://kodachi.cloud/docs/license.html
#
# Commercial or organizational use requires a written license.
# Contact: warith@digi77.com
#
# Description:
# Health watchdog for Kodachi Conky panels.
# Verifies panel process count and requests a controlled launcher restart
# when panel count is outside configured bounds for consecutive checks.

set -euo pipefail

LOCK_FILE="${XDG_RUNTIME_DIR:-/tmp}/kodachi-conky-watchdog.lock"
LOG_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/kodachi"
LOG_FILE="$LOG_DIR/conky-watchdog.log"
CHECK_INTERVAL="${CONKY_WATCHDOG_INTERVAL:-5}"
EXPECTED_PANELS="${CONKY_EXPECTED_PANELS:-5}"
MIN_PANELS="${CONKY_MIN_PANELS:-3}"
MAX_PANELS="${CONKY_MAX_PANELS:-6}"
RESTART_AFTER_MISSES="${CONKY_RESTART_AFTER_MISSES:-2}"
RESTART_COOLDOWN="${CONKY_RESTART_COOLDOWN:-20}"
LOG_MAX_BYTES="${CONKY_WATCHDOG_LOG_MAX_BYTES:-1048576}"

# --- Panel PLACEMENT verification ---------------------------------------
# A panel can be born at the wrong position (observed on the live ISO: the
# SYSTEM panel at X=521 Y=0 instead of X=3131 Y=25, overprinting the
# focus-alert HUD, leaving ~12 lines of both illegible). The race that causes
# it is intermittent and its mechanism is still unknown, but the reason a USER
# ever sees it is separate and fully understood: NOTHING corrected it. This
# watchdog checked only the panel COUNT, and no other script repositions a
# panel after launch, so one bad placement persisted for the whole session.
#
# Y is the diagnostic number. Every panel config uses gap_y >= 10 (measured
# across all seven conkyrc files: 18, 30, 30, 30, 330, 10, 30) and none uses
# 0, so a mapped panel sitting at Y < MIN_PANEL_Y cannot be a legitimate
# placement for ANY panel. That is what makes this predicate safe to act on.
MIN_PANEL_Y="${CONKY_MIN_PANEL_Y:-5}"
# Ignore windows still being created: conky maps a tiny placeholder first
# (4x4 and 7x7 observed mid-launch) and those legitimately sit at odd spots.
MIN_PANEL_WIDTH="${CONKY_MIN_PANEL_WIDTH:-50}"
MISPLACED_AFTER_MISSES="${CONKY_MISPLACED_AFTER_MISSES:-2}"
# Escape hatch, also useful for checking this feature by hand.
PLACEMENT_CHECK="${CONKY_PLACEMENT_CHECK:-1}"

# --- What an idle tick costs (2026-11-22) -----------------------------------
# On a 2-vCPU live ISO every 5 s tick used to fork xdpyinfo, pgrep (~61 ms each,
# it walks all of /proc), xwininfo plus awk, and sleep: about six processes a
# tick for a loop that, on a healthy desktop, only confirms five panels are up.
# The checks below are the same checks at the same points of decision; only the
# work a healthy tick repeats for nothing is gone:
#   - the display: a builtin socket test each tick; xdpyinfo (the AUTHORITY check,
#     which is what catches the greeter's X server after a session ends) runs on
#     the first tick, whenever the socket or $XAUTHORITY was replaced since the
#     last good probe, in every tick of the "X up but not ours" wait, and always
#     right before a repair or a stop is acted on;
#   - the panels: the pids found by the last full /proc walk are re-checked with
#     builtin reads each tick, so a panel that dies is seen on the same tick as
#     before; the full walk (now builtins, no pgrep) runs every
#     PANEL_FULL_SCAN_SECS, on every tick of an unhealthy streak, and for
#     PLACEMENT_FAST_WINDOW seconds after any restart, so an EXTRA panel is seen
#     within PANEL_FULL_SCAN_SECS + CHECK_INTERVAL instead of CHECK_INTERVAL;
#   - the placement check (xwininfo): every tick for PLACEMENT_FAST_WINDOW
#     seconds after the watchdog starts, after any restart, after the set of
#     panel pids changes and after a DRM connector status changes (a monitor
#     plugged or unplugged, read from /sys with builtins), and every
#     PLACEMENT_SLOW_INTERVAL seconds otherwise. A misplacement is born with the
#     panel, which is inside the fast window; a RandR mode change that leaves
#     every connector status as it was is only seen at the slow cadence, which
#     is the price of not running an X client every 5 s;
#   - the wait: a builtin `read -t` on a FIFO this script holds open read-write
#     (nobody writes it, so it waits the full timeout), not a `sleep` fork;
#     `sleep` stays the fallback when the FIFO cannot be made.
PANEL_FULL_SCAN_SECS="${CONKY_WATCHDOG_FULL_SCAN_SECS:-30}"
PLACEMENT_FAST_WINDOW="${CONKY_PLACEMENT_FAST_WINDOW:-60}"
PLACEMENT_SLOW_INTERVAL="${CONKY_PLACEMENT_SLOW_INTERVAL:-30}"

mkdir -p "$LOG_DIR"

timestamp() {
    date '+%Y-%m-%d %H:%M:%S'
}

log() {
    local size=0
    if [[ -f "$LOG_FILE" ]]; then
        size=$(stat -c %s "$LOG_FILE" 2>/dev/null || echo 0)
        [[ "$size" =~ ^[0-9]+$ ]] || size=0
        [[ "$LOG_MAX_BYTES" =~ ^[0-9]+$ ]] || LOG_MAX_BYTES=1048576
        (( LOG_MAX_BYTES < 1024 )) && LOG_MAX_BYTES=1024
        if (( size >= LOG_MAX_BYTES )); then
            mv -f "$LOG_FILE" "${LOG_FILE}.1" 2>/dev/null || true
        fi
    fi
    echo "[$(timestamp)] $*" >> "$LOG_FILE"
}

# Prevent duplicate watchdog processes when autostart/systemd trigger together.
if command -v flock >/dev/null 2>&1; then
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        log "Another conky-watchdog instance is already running; exiting"
        exit 0
    fi
fi

launcher=""
for candidate in \
    "${XDG_CONFIG_HOME:-$HOME/.config}/kodachi/conky/scripts/conky-launcher.sh" \
    "$HOME/.config/kodachi/conky/scripts/conky-launcher.sh" \
    "$HOME/k900/livebuild-assets/conky/scripts/conky-launcher.sh"; do
    if [[ -x "$candidate" ]]; then
        launcher="$candidate"
        break
    fi
done

if [[ -z "$launcher" ]]; then
    log "ERROR: conky-launcher.sh not found"
    exit 1
fi

export DISPLAY="${DISPLAY:-:0}"
export XAUTHORITY="${XAUTHORITY:-$HOME/.Xauthority}"

# Flag to signal clean shutdown, prevents restart loop during logout/poweroff.
SHUTTING_DOWN=0
# Set while an X server is up that this session cannot draw on (see display_alive).
WAITING_FOR_DISPLAY=0

count_kodachi_conky() {
    # Count only THIS user's panels. A global pgrep also counts conky panels
    # owned by other logged-in users (e.g. a second desktop session), which can
    # push the total above MAX_PANELS and trigger an endless restart loop
    # (panels flicker: disappear and reappear every cooldown). Scope by UID.
    #
    # AND COUNT ONLY REAL conky PROCESSES, NOT COMMAND LINES THAT MENTION ONE.
    # The old body was a single `pgrep -af "conky .*kodachi.*conkyrc-.*\.conf"`,
    # i.e. an argv substring match. On a user's PC:
    # a shell running a command whose TEXT contained that pattern (a
    # `pgrep -af "conky .*conkyrc"` probe, a `bash -c` wrapper quoting a conky
    # invocation) was counted as a panel. Five real panels plus two such shells
    # read 7, above MAX_PANELS, and this watchdog restarted the user's whole
    # desktop HUD five times in fifteen minutes with the panels perfectly healthy.
    # Any process of this uid whose argv merely mentions a conky config could do
    # it: a text editor open on a conf, a grep, a log viewer.
    #
    # `pgrep -x conky` matches the process NAME (comm), which only an executable
    # called conky carries; the cmdline is then read from /proc to keep the
    # Kodachi-runtime filter, so a user's own unrelated conky is still excluded.
    local pid cmdline n=0
    for pid in $(pgrep -u "$(id -u)" -x conky 2>/dev/null); do
        cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null) || continue
        [[ "$cmdline" =~ kodachi.*conkyrc-.*\.conf ]] && n=$((n + 1))
    done
    echo "$n"
}

# Count panels sitting at an impossible Y coordinate (see MIN_PANEL_Y above).
# Reads absolute geometry from xwininfo rather than xdotool: conky panels do
# NOT come back from `xdotool search --classname conky` (measured, 0 results
# while 5 panels were on screen), but they are present in the root tree as
# ("Conky" "Conky"). Never fails the script under `set -e`.
# ---------------------------------------------------------------------------
# PER-PANEL PRESENCE, because a COUNT cannot see WHICH panel died.
#
# THE DEFECT THIS EXISTS FOR. The healthy band is MIN_PANELS=3..MAX_PANELS=6 for
# EXPECTED_PANELS=5, so losing one panel leaves 4, which is inside the band, and
# the watchdog whose entire job is to put panels back calls that healthy and does
# nothing for the rest of the session. On the <lab-host>
# live ISO: killed the gauges panel, count went 5 -> 4, and at t+3s, t+15s and
# t+35s it was still 4 with NO new line in the watchdog log for 90 minutes. Two
# dead panels would also be tolerated.
#
# WHY THE BAND IS NOT JUST WIDENED TO 5, and this is the trap: the band is
# deliberate. The comment in count_kodachi_conky above records restart LOOPS caused
# by the count reading HIGH, and the tolerance underneath is what damps a
# transient. Raising MIN_PANELS to 5 would make every momentary respawn gap a
# restart. So the fix is to stop asking "how many" and start asking "which".
#
# THE EXPECTED SET IS READ FROM THE LAUNCHER, NEVER HARDCODED HERE. Two lists of
# panel names in two files is a drift bug waiting to happen, and this codebase has
# already paid for that shape more than once today. conky-launcher.sh carries the
# canonical `panels=( ... )` array; this parses that array. If it cannot be read
# for any reason the function returns EMPTY and every caller falls back to the
# existing count-based band, so an unreadable launcher degrades to today's
# behaviour rather than to a restart loop.
expected_panel_configs() {
    local launcher="$1"
    [[ -n "$launcher" && -r "$launcher" ]] || return 0
    awk '
        /^[[:space:]]*local[[:space:]]+panels=\(/ { inarr = 1; next }
        inarr && /^[[:space:]]*\)/                { exit }
        inarr {
            line = $0
            gsub(/[",]/, "", line)
            gsub(/^[[:space:]]+|[[:space:]]+$/, "", line)
            if (line ~ /^conkyrc-.*\.conf$/) print line
        }
    ' "$launcher" 2>/dev/null
}

# The config basenames that currently have a LIVE conky, one per line.
# Same uid scoping and same real-process rule as count_kodachi_conky: a shell
# whose argv merely mentions a conf is not a panel (RULE 16).
live_panel_configs() {
    local pid cmdline base
    for pid in $(pgrep -u "$(id -u)" -x conky 2>/dev/null); do
        cmdline=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null) || continue
        [[ "$cmdline" =~ kodachi.*conkyrc-.*\.conf ]] || continue
        base=$(printf '%s\n' "$cmdline" | grep -oE 'conkyrc-[A-Za-z0-9_-]+\.conf' | head -1)
        [[ -n "$base" ]] && printf '%s\n' "$base"
    done | sort -u
}

# Names the panels that are expected but not live. Empty when the expected set
# cannot be determined, which is what keeps this fail-safe.
missing_panel_configs() {
    local launcher="$1" expected live
    expected="$(expected_panel_configs "$launcher")"
    [[ -n "$expected" ]] || return 0
    live="$(live_panel_configs)"
    comm -23 <(printf '%s\n' "$expected" | sort -u) <(printf '%s\n' "$live") 2>/dev/null
}

count_misplaced_panels() {
    if [[ "$PLACEMENT_CHECK" != "1" ]]; then
        echo 0
        return 0
    fi
    command -v xwininfo >/dev/null 2>&1 || { echo 0; return 0; }

    # THIS FUNCTION MUST PRINT EXACTLY ONE INTEGER ON ONE LINE. Its caller feeds
    # the value straight into `(( misplaced > 0 ))`, and bash arithmetic cannot
    # parse a two-line value.
    #
    # On the <lab-host> beta live ISO:
    #   conky-watchdog.sh: line 249: ((: 0
    #   0: syntax error in expression (error token is "0")
    # The old body ended the pipeline with `|| echo 0` while awk's own
    # `END { print c + 0 }` had ALREADY printed 0. `set -o pipefail` is in force
    # (line 21), and `grep` exits 1 whenever no Conky window is currently mapped,
    # which promotes the whole pipeline to non-zero, so BOTH producers fired and
    # the value became "0\n0". Reproduced byte-identically before fixing.
    # Consequence was not cosmetic: `(( ))` returns non-zero on a syntax error, so
    # the placement branch fell through to `misplaced_streak=0` and the placement
    # watchdog stopped working for exactly the window where a panel is unmapped.
    #
    # Fix has two halves, both needed:
    #   1. awk is the ONLY producer of the number. grep's no-match status is
    #      neutralised INSIDE the pipeline so pipefail cannot see it.
    #   2. The result is normalised to a single non-negative integer before it is
    #      printed, so no future pipeline change can hand the caller a value that
    #      `(( ))` chokes on.
    local raw
    #
    # Awk does the '("Conky"' filter itself. The old form spent two
    # subshells and a grep on it every 5 s. awk still prints its count on no match, a
    # failing xwininfo still ends as 0 through the normalisation below, and awk remains
    # the only producer of the number.
    raw=$( xwininfo -root -tree 2>/dev/null \
        | awk -v miny="$MIN_PANEL_Y" -v minw="$MIN_PANEL_WIDTH" '
            /\("Conky"/ {
                geom = $(NF-1); pos = $NF
                split(geom, g, "x"); w = g[1] + 0
                n = split(pos, p, "+")
                if (n >= 3 && w >= minw && (p[3] + 0) < miny) c++
            }
            END { print c + 0 }' 2>/dev/null ) || raw=""

    raw="${raw%%$'\n'*}"
    [[ "$raw" =~ ^[0-9]+$ ]] || raw=0
    printf '%s\n' "$raw"
}

# ONE pgrep PER TICK FOR BOTH THE COUNT AND THE LIVE SET.
#
# Each 5 s tick used to run count_kodachi_conky (pgrep, `id -u`, one `tr` per conky
# pid) and then missing_panel_configs (the awk over the launcher, pgrep and `id -u`
# again, `tr`, `grep -oE` and `head` per pid, `sort -u`, two process substitutions,
# `comm`), about forty processes a tick, around 480 a minute, for a loop that on a
# healthy desktop only confirms five panels are up.
#
# `pgrep -a` prints each pid with the same argv that /proc/<pid>/cmdline holds, joined
# by spaces, which is exactly the string the two functions above matched, so the
# count, the per-UID scoping (still `pgrep -u <euid>`, now from $EUID instead of an
# `id -u` subshell) and the "real conky process, kodachi conkyrc config" rule are
# unchanged. The FIRST conkyrc-*.conf in the argv is the one `grep -oE | head -1`
# returned. The expected list is the same awk over the launcher, sorted once, and
# re-read every 60 s rather than every 5 s. Missing = expected entries absent from
# the live set, in the expected list's sorted order, which is what
# `comm -23 <(sort -u expected) <(live)` printed.
WD_COUNT=0
WD_MISSING=""
WD_LIVE=()
WD_EXPECTED=()
WD_EXPECTED_TS=0

# The argv of one of THIS user's conky processes, joined by single spaces, in
# WD_LINE; 1 when the pid is gone, not ours or not conky. This is the line
# `pgrep -u "$EUID" -a -x conky` printed after the pid, built with builtins only:
# -x matches the comm, -u the effective uid, which is the owner of /proc/<pid> for
# a dumpable process such as conky, and -a joins the argv with single spaces.
WD_LINE=""
_wd_proc_line() {
    local pid="$1" comm IFS=' '
    local -a argv=()
    WD_LINE=""
    [[ -O "/proc/$pid" ]] || return 1
    { read -r comm < "/proc/$pid/comm"; } 2>/dev/null || return 1
    [[ "$comm" == conky ]] || return 1
    { mapfile -d '' -t argv < "/proc/$pid/cmdline"; } 2>/dev/null || return 1
    (( ${#argv[@]} > 0 )) || return 1
    WD_LINE="${argv[*]}"
}

# Pids and argv of the panels the last scan counted, the time of the last FULL
# walk, and whether the next scan must walk all of /proc regardless.
WD_PIDS=()
declare -A WD_ARGS=()
WD_PIDS_SIG=""
WD_FULL_TS=0
WD_FORCE_FULL=1
WD_PANEL_SET_CHANGED=0

_wd_scan() {
    local pid d args base n=0 now full=0 i sig
    local -A seen=()
    local -a pids=() lines=()
    printf -v now '%(%s)T' -1 2>/dev/null || now=0
    if (( WD_FORCE_FULL || ${#WD_PIDS[@]} == 0 || now - WD_FULL_TS >= PANEL_FULL_SCAN_SECS || now < WD_FULL_TS )); then
        full=1
    else
        # The cheap tick: every panel of the last walk must still be the same
        # process with the same argv. One that died or changed makes this a full
        # walk, so a lost panel is seen on the same tick it always was.
        for pid in "${WD_PIDS[@]}"; do
            if _wd_proc_line "$pid" && [[ "$WD_LINE" == "${WD_ARGS[$pid]-}" ]]; then
                pids+=("$pid")
                lines+=("$WD_LINE")
            else
                full=1
                break
            fi
        done
    fi
    if (( full )); then
        pids=()
        lines=()
        for d in /proc/[0-9]*; do
            pid="${d#/proc/}"
            _wd_proc_line "$pid" || continue
            pids+=("$pid")
            lines+=("$WD_LINE")
        done
        WD_FULL_TS="$now"
    fi
    WD_FORCE_FULL=0
    WD_LIVE=()
    WD_PIDS=()
    WD_ARGS=()
    for i in "${!pids[@]}"; do
        pid="${pids[$i]}"
        args="${lines[$i]}"
        [[ "$args " =~ kodachi.*conkyrc-.*\.conf ]] || continue
        n=$((n + 1))
        WD_PIDS+=("$pid")
        WD_ARGS[$pid]="$args"
        if [[ "$args" =~ (conkyrc-[A-Za-z0-9_-]+\.conf) ]]; then
            base="${BASH_REMATCH[1]}"
            if [[ -z "${seen[$base]+x}" ]]; then
                seen[$base]=1
                WD_LIVE+=("$base")
            fi
        fi
    done
    WD_COUNT="$n"
    sig="${WD_PIDS[*]}"
    if [[ "$sig" != "$WD_PIDS_SIG" ]]; then
        WD_PANEL_SET_CHANGED=1
        WD_PIDS_SIG="$sig"
    fi
}

_wd_missing() {
    local now e l found
    printf -v now '%(%s)T' -1 2>/dev/null || now=0
    if (( ${#WD_EXPECTED[@]} == 0 || now - WD_EXPECTED_TS >= 60 || now < WD_EXPECTED_TS )); then
        WD_EXPECTED=()
        mapfile -t WD_EXPECTED < <(expected_panel_configs "$launcher" | sort -u)
        WD_EXPECTED_TS="$now"
    fi
    WD_MISSING=""
    for e in "${WD_EXPECTED[@]}"; do
        [[ -n "$e" ]] || continue
        found=0
        for l in "${WD_LIVE[@]}"; do
            if [[ "$l" == "$e" ]]; then
                found=1
                break
            fi
        done
        (( found )) || WD_MISSING+="$e "
    done
    WD_MISSING="${WD_MISSING% }"
}

# Can THIS session draw on $DISPLAY? 0 = yes; 1 = the display is gone (no X server: poweroff, a
# console logout); 2 = an X server owns the socket but this session cannot use it. After an XFCE
# session ends, the login greeter's X server takes the same :0 socket while ~/.Xauthority holds no
# valid cookie: every conky start then fails authorization and segfaults, and the socket-only check
# called that alive, so the watchdog relaunched conky every few seconds until the next login
# (seen as 70 conky segfaults in 7 minutes). The socket is the evidence only
# when xdpyinfo is not installed.
display_alive() {
    local display_num="${DISPLAY#:}"
    display_num="${display_num%%.*}"
    local socket_dir="${KODACHI_X11_SOCKET_DIR:-/tmp/.X11-unix}"
    if command -v xdpyinfo >/dev/null 2>&1; then
        xdpyinfo -display "$DISPLAY" >/dev/null 2>&1 && return 0
        [[ -S "$socket_dir/X${display_num}" ]] && return 2
        return 1
    fi
    [[ -S "$socket_dir/X${display_num}" ]] && return 0
    return 1
}

# The per-tick display state, in WD_DISPLAY_STATE (same 0/1/2 as display_alive).
# After a full display_alive returned 0, a tick only checks with builtins that the
# socket is still there and that neither the socket nor $XAUTHORITY was replaced
# since that probe (both compared against a marker file touched right after it,
# with a builtin redirection). Anything else runs the full display_alive: a
# missing socket (so "display gone" is still confirmed by xdpyinfo before the
# watchdog stops), a new socket (a new X server, such as the greeter's), a
# rewritten $XAUTHORITY, and every tick while the state is 2. A marker that
# cannot be written means every tick probes, as before.
#
# The marker and the wait FIFO live ONLY in this user's own runtime directory
# (a real directory, owned by us, not a symlink), carry $EUID in their names, and
# are refused when they exist as a symlink or as something we do not own. There
# is no /tmp fallback: a shared sticky directory would let another user plant a
# symlink between the check and the write. Without a usable runtime directory
# every tick probes and the wait is `sleep`, which is the old behaviour.
WD_DISPLAY_STATE=0
WD_DISPLAY_OK=0
WD_PRIVATE_DIR=""
if [[ -n "${XDG_RUNTIME_DIR:-}" && -d "$XDG_RUNTIME_DIR" && ! -L "$XDG_RUNTIME_DIR" && -O "$XDG_RUNTIME_DIR" ]]; then
    WD_PRIVATE_DIR="$XDG_RUNTIME_DIR"
fi
WD_DISPLAY_MARK=""
[[ -n "$WD_PRIVATE_DIR" ]] && WD_DISPLAY_MARK="$WD_PRIVATE_DIR/kodachi-conky-watchdog.display-ok.$EUID"
# A path we may create or rewrite: absent, or a regular file we own, never a symlink.
_wd_private_path_ok() {
    [[ -n "$1" ]] || return 1
    [[ -L "$1" ]] && return 1
    [[ ! -e "$1" ]] && return 0
    [[ -f "$1" && -O "$1" ]]
}
display_state_tick() {
    local display_num="${DISPLAY#:}"
    display_num="${display_num%%.*}"
    local sock="${KODACHI_X11_SOCKET_DIR:-/tmp/.X11-unix}/X${display_num}"
    if (( WD_DISPLAY_OK )) && [[ -n "$WD_DISPLAY_MARK" && -S "$sock" && -f "$WD_DISPLAY_MARK" && ! -L "$WD_DISPLAY_MARK" ]] \
        && ! [[ "$sock" -nt "$WD_DISPLAY_MARK" ]] \
        && ! [[ -e "$XAUTHORITY" && "$XAUTHORITY" -nt "$WD_DISPLAY_MARK" ]]; then
        WD_DISPLAY_STATE=0
        return 0
    fi
    WD_DISPLAY_STATE=0
    display_alive || WD_DISPLAY_STATE=$?
    WD_DISPLAY_OK=0
    if (( WD_DISPLAY_STATE == 0 )) && _wd_private_path_ok "$WD_DISPLAY_MARK" \
        && { : > "$WD_DISPLAY_MARK"; } 2>/dev/null; then
        WD_DISPLAY_OK=1
    fi
    return 0
}

# The authority check right before a repair is acted on: a full display_alive,
# whatever the cached state says. 1 = do not repair now; the next tick then runs
# the full probe and takes the stop or wait branch exactly as before.
display_usable_for_repair() {
    local state=0
    display_alive || state=$?
    if (( state != 0 )); then
        WD_DISPLAY_OK=0
        log "X display $DISPLAY failed the check before a repair (state ${state}); not restarting now"
        return 1
    fi
    return 0
}

# A builtin wait. `read -t` on a FIFO this script holds open read-write never
# sees data and never sees EOF, so it waits the full timeout; on a closed stdin or
# /dev/null it would return at once and spin. Falls back to `sleep` when the FIFO
# cannot be made or opened. A trapped signal interrupts the read, so a stop is
# handled at once instead of after the rest of a `sleep`.
WD_WAIT_FD=""
WD_WAIT_FIFO=""
[[ -n "$WD_PRIVATE_DIR" ]] && WD_WAIT_FIFO="$WD_PRIVATE_DIR/kodachi-conky-watchdog.wait.$EUID"
_wd_wait_init() {
    [[ -n "$WD_WAIT_FIFO" ]] || return 0
    if [[ ! -p "$WD_WAIT_FIFO" ]]; then
        if [[ -e "$WD_WAIT_FIFO" || -L "$WD_WAIT_FIFO" ]]; then
            return 0
        fi
        mkfifo -m 0600 "$WD_WAIT_FIFO" 2>/dev/null || return 0
    fi
    [[ -O "$WD_WAIT_FIFO" && ! -L "$WD_WAIT_FIFO" ]] || return 0
    { exec {WD_WAIT_FD}<>"$WD_WAIT_FIFO"; } 2>/dev/null || WD_WAIT_FD=""
    return 0
}
_wd_wait() {
    local _ignored
    if [[ -n "$WD_WAIT_FD" ]]; then
        read -r -t "$1" -u "$WD_WAIT_FD" _ignored || true
    else
        sleep "$1"
    fi
}

# The display layout signature, read with builtins: every DRM connector's status
# and enabled state and the FIRST line of its modes list (the preferred mode,
# which a VM's display driver moves when the VM window is resized), plus each
# framebuffer's virtual_size. A change (a monitor plugged or unplugged, a
# resolution change) opens the fast placement window.
WD_DRM_SIG=""
_wd_drm_changed() {
    local f s sig=""
    for f in /sys/class/drm/*/status /sys/class/drm/*/enabled /sys/class/drm/*/modes /sys/class/graphics/fb*/virtual_size; do
        [[ -r "$f" ]] || continue
        s=""
        { read -r s < "$f"; } 2>/dev/null || true
        sig+="${f}=${s};"
    done
    if [[ "$sig" != "$WD_DRM_SIG" ]]; then
        WD_DRM_SIG="$sig"
        return 0
    fi
    return 1
}

# Until when (unix seconds) the placement check runs every tick, and when it
# last ran.
WD_FAST_UNTIL=0
WD_PLACE_TS=0
_wd_open_fast_window() {
    local now
    printf -v now '%(%s)T' -1 2>/dev/null || now=0
    WD_FAST_UNTIL=$((now + PLACEMENT_FAST_WINDOW))
}

restart_conky() {
    log "Restarting conky panels"
    "$launcher" --restart >> "$LOG_FILE" 2>&1 || log "ERROR: conky restart failed"
    # The relaunched panels are new processes: walk /proc on the next tick and
    # watch their placement every tick while they settle.
    WD_FORCE_FULL=1
    _wd_open_fast_window
}

# On SIGTERM/SIGINT (systemd stop, logout, shutdown): kill conky children and exit.
#
# Two paths, decided by display_alive:
#   - X alive, state 0 (user-triggered `systemctl --user stop` from health-control
#     conky-disable, dashboard, tray): SIGTERM first so conky can detach
#     from the X server cleanly. Abrupt SIGKILL while X is up leaves
#     dangling Window/Damage/Picture resources, which has been observed to
#     cascade into xfce4-panel exiting (status 0, looks like a clean quit
#     because the panel just sees its X connection go bad). Poll for up to
#     2s with 100ms granularity, then SIGKILL any stragglers, well within
#     the unit's TimeoutStopSec=5.
#   - X dying or gone, state 1 (logout/poweroff), or an X server this session
#     cannot use, state 2 (the login greeter's after the session ended):
#     SIGKILL immediately. conky's own SIGTERM handler tries to draw to a
#     display it has lost and segfaults; the historical 1-second wait here
#     once allowed hundreds of segfaults to flood the kernel log and stall
#     session-2.scope for 90+ seconds.
cleanup_and_exit() {
    SHUTTING_DOWN=1
    local shutdown_display=0
    display_alive || shutdown_display=$?
    if (( shutdown_display == 0 )); then
        log "Watchdog received shutdown signal (X alive); SIGTERM conky panels first"
        pkill -x conky >/dev/null 2>&1 || true

        # Poll for clean exit (up to 2s in 100ms steps).
        local _waited=0
        while (( _waited < 20 )); do
            if ! pgrep -x conky >/dev/null 2>&1; then
                break
            fi
            sleep 0.1
            _waited=$((_waited + 1))
        done

        # SIGKILL stragglers that ignored SIGTERM.
        if pgrep -x conky >/dev/null 2>&1; then
            log "Conky still alive after 2s SIGTERM; escalating to SIGKILL"
            pkill -9 -x conky >/dev/null 2>&1 || true
        fi
    else
        if (( shutdown_display == 2 )); then
            log "Watchdog received shutdown signal (X display $DISPLAY is up but not usable by this session); SIGKILL conky immediately"
        else
            log "Watchdog received shutdown signal (X display $DISPLAY gone or dying); SIGKILL conky immediately"
        fi
        pkill -9 -x conky >/dev/null 2>&1 || true
    fi
    # A launcher running --stop or --disable is the process that stopped this service. Killing it
    # here made a hand-run `conky-launcher.sh --stop` die with "Killed" (exit 137) before its own
    # conky cleanup. Every other launcher, such as a restart this watchdog
    # started, is still killed as before.
    local _lpid _largs
    for _lpid in $(pgrep -f conky-launcher 2>/dev/null); do
        _largs="$(tr '\0' ' ' < "/proc/$_lpid/cmdline" 2>/dev/null)" || continue
        case " $_largs " in
            *" --stop "*|*" --disable "*) continue ;;
        esac
        kill -9 "$_lpid" 2>/dev/null || true
    done
    log "Watchdog stopped (clean shutdown)"
    exit 0
}

trap cleanup_and_exit SIGTERM SIGINT SIGHUP
trap 'log "Watchdog stopped"' EXIT
log "Watchdog started (launcher=$launcher, display=$DISPLAY, expected_panels=$EXPECTED_PANELS, min_panels=$MIN_PANELS, max_panels=$MAX_PANELS, interval=${CHECK_INTERVAL}s)"

missing_streak=0
misplaced_streak=0
last_restart_ts=0

current_count="$(count_kodachi_conky)"
initial_missing="$(missing_panel_configs "$launcher" | tr '\n' ' ')"
initial_missing="${initial_missing% }"
# The startup repair asks the same display question as the loop: a watchdog (re)started while this
# session cannot draw must not launch conky into the greeter's X server (see display_alive).
initial_display=0
display_alive || initial_display=$?
if (( initial_display != 0 )); then
    log "Initial X display state ${initial_display} (1 gone, 2 not usable by this session); no startup restart, the loop decides"
elif (( current_count < MIN_PANELS )) || (( current_count > MAX_PANELS )); then
    log "Initial conky count=${current_count} outside range ${MIN_PANELS}-${MAX_PANELS}; requesting restart"
    restart_conky
    last_restart_ts=$(date +%s)
elif [[ -n "$initial_missing" ]]; then
    log "Initial count=${current_count} is inside ${MIN_PANELS}-${MAX_PANELS} but these panels are NOT running: ${initial_missing}; requesting restart"
    restart_conky
    last_restart_ts=$(date +%s)
fi

_wd_wait_init
_wd_drm_changed || true
_wd_open_fast_window

while true; do
    # Abort immediately if shutdown was signalled
    if (( SHUTTING_DOWN )); then
        break
    fi

    # If X display is gone (logout/shutdown), stop instead of restart-looping
    display_state_tick
    display_state="$WD_DISPLAY_STATE"
    if (( display_state == 1 )); then
        log "X display $DISPLAY is no longer available; stopping watchdog"
        # SIGKILL, as the shutdown handler does for a lost display: conky's own SIGTERM handler
        # draws to the display it lost and segfaults.
        pkill -9 -x conky >/dev/null 2>&1 || true
        break
    fi
    # An X server is up but this session cannot draw on it (the login greeter after the session
    # ended): never relaunch conky into it, every start fails authorization and segfaults. Wait for
    # a session that can (the next login writes a valid ~/.Xauthority), then watch as before.
    if (( display_state == 2 )); then
        if (( ! WAITING_FOR_DISPLAY )); then
            log "X display $DISPLAY is up but this session cannot use it; not relaunching conky until it can"
            WAITING_FOR_DISPLAY=1
        fi
        _wd_wait "$CHECK_INTERVAL"
        continue
    fi
    if (( WAITING_FOR_DISPLAY )); then
        log "X display $DISPLAY is usable again; watching the panels"
        WAITING_FOR_DISPLAY=0
        missing_streak=0
        misplaced_streak=0
        WD_FORCE_FULL=1
        _wd_open_fast_window
    fi

    # Any tick of an unhealthy streak walks all of /proc, so a streak is always
    # confirmed by the same full observation the old pgrep made.
    (( missing_streak > 0 )) && WD_FORCE_FULL=1
    _wd_scan
    current_count="$WD_COUNT"
    if (( WD_PANEL_SET_CHANGED )); then
        WD_PANEL_SET_CHANGED=0
        _wd_open_fast_window
    fi
    _wd_drm_changed && _wd_open_fast_window

    # A count inside the band is NOT proof every panel is alive. Ask which.
    # The repair is still the launcher's existing whole-set relaunch, because the
    # launcher computes per-panel geometry and has no single-panel entry point, and
    # a bare `conky -c` would place the panel wrong, which is the defect commit
    # an earlier fix and the misplaced_streak machinery exist for. So this changes
    # DETECTION, not the repair path: the repair is the same tested one that a
    # count-based trigger already uses.
    _wd_missing
    missing_named="$WD_MISSING"
    if (( current_count >= MIN_PANELS )) && (( current_count <= MAX_PANELS )) && [[ -n "$missing_named" ]]; then
        missing_streak=$((missing_streak + 1))
        log "Count ${current_count} is inside ${MIN_PANELS}-${MAX_PANELS} but these panels are NOT running: ${missing_named} (streak=${missing_streak}/${RESTART_AFTER_MISSES})"
        if (( missing_streak >= RESTART_AFTER_MISSES )) && display_usable_for_repair; then
            restart_conky
            last_restart_ts=$(date +%s)
            missing_streak=0
        fi
        _wd_wait "$CHECK_INTERVAL"
        continue
    fi
    if (( current_count < MIN_PANELS )) || (( current_count > MAX_PANELS )); then
        missing_streak=$((missing_streak + 1))
        log "Detected ${current_count} conky process(es); healthy range ${MIN_PANELS}-${MAX_PANELS} (streak=${missing_streak}/${RESTART_AFTER_MISSES})"

        if (( missing_streak >= RESTART_AFTER_MISSES )); then
            now_ts=$(date +%s)
            if (( now_ts - last_restart_ts >= RESTART_COOLDOWN )); then
                if display_usable_for_repair; then
                    restart_conky
                    last_restart_ts=$now_ts
                    missing_streak=0
                    _wd_wait 2
                fi
            else
                log "Restart suppressed by cooldown (${RESTART_COOLDOWN}s)"
            fi
        fi
    else
        missing_streak=0

        # Placement check runs only when the panel COUNT is healthy, so a
        # restart is never attributed to the wrong cause and the two checks
        # cannot fight each other over the same cooldown. It runs every tick
        # inside the fast window and while a misplacement streak is open, and
        # every PLACEMENT_SLOW_INTERVAL seconds otherwise (see the cost note at
        # the top). A skipped tick leaves the streak as it was.
        printf -v tick_ts '%(%s)T' -1 2>/dev/null || tick_ts=0
        if (( misplaced_streak > 0 || tick_ts < WD_FAST_UNTIL || tick_ts - WD_PLACE_TS >= PLACEMENT_SLOW_INTERVAL || tick_ts < WD_PLACE_TS )); then
            WD_PLACE_TS="$tick_ts"
            misplaced="$(count_misplaced_panels)"
            if (( misplaced > 0 )); then
                misplaced_streak=$((misplaced_streak + 1))
                log "Detected ${misplaced} conky panel(s) at Y<${MIN_PANEL_Y}; placement is invalid for every configured panel (streak=${misplaced_streak}/${MISPLACED_AFTER_MISSES})"
                if (( misplaced_streak >= MISPLACED_AFTER_MISSES )); then
                    now_ts=$(date +%s)
                    if (( now_ts - last_restart_ts >= RESTART_COOLDOWN )); then
                        if display_usable_for_repair; then
                            log "Restarting to correct panel placement"
                            restart_conky
                            last_restart_ts=$now_ts
                            misplaced_streak=0
                            _wd_wait 2
                        fi
                    else
                        log "Placement restart suppressed by cooldown (${RESTART_COOLDOWN}s)"
                    fi
                fi
            else
                misplaced_streak=0
            fi
        fi
    fi

    _wd_wait "$CHECK_INTERVAL"
done
