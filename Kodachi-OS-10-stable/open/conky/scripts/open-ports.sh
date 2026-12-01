#!/bin/bash

# open-ports.sh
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
# Author: Warith Al Maawali
# Version: the Kodachi release this file ships in (no per-file number)
# Last updated: 2026-03-05
#
# Description:
# Kodachi Conky helper script for ESTABLISHED CONNECTIONS section.
# Replaces native tcp_portmon calls with smart domain shortening
# to prevent long hostnames from overflowing the 260px panel.
#
# Usage: Called via ${execpi 20 ...} from conkyrc-system.conf
#        No arguments needed - outputs full Conky-formatted section.

set -u

# SCRIPT_DIR with no process when the script path is absolute and already canonical (conky
# and the lua gauges call ~/.config/kodachi/conky/scripts/<name>, expanded): that directory
# is exactly what `cd "$(dirname ...)" && pwd` prints. Any other path takes that form.
_kd_sd="${BASH_SOURCE[0]%/*}"
if [[ "${BASH_SOURCE[0]}" == /*/* && "$_kd_sd" != *//* && "$_kd_sd" != */. && "$_kd_sd" != */.. \
      && "$_kd_sd" != */./* && "$_kd_sd" != */../* && "$_kd_sd" != *$'\n'* && -d "$_kd_sd" && -x "$_kd_sd" ]]; then
    SCRIPT_DIR="$_kd_sd"
else
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
unset _kd_sd
# shellcheck source=/dev/null
. "$SCRIPT_DIR/conky-gateway-common.sh" 2>/dev/null || true

MAX_HOST_LEN=28
MAX_ROWS=8
DNS_TIMEOUT=2
PTR_ALLOWED=false

# Reverse DNS can disclose every peer IP to a cleartext resolver. Permit it
# only when a fresh shared snapshot proves DNSCrypt or Tor DNS is active.
# The path conky_gateway_snapshot_path prints, with no command substitution ("" when the
# gateway helper did not load, as the failed substitution gave).
snapshot_file=""
if declare -F conky_gateway_snapshot_path_into >/dev/null 2>&1; then
    conky_gateway_snapshot_path_into snapshot_file
fi
if [[ -n "$snapshot_file" ]] && _conky_snapshot_is_fresh 2>/dev/null && command -v jq >/dev/null 2>&1; then
    if [[ "$(jq -r '(.data.dns.dnscrypt_active == true) or (.data.tor.tor_dns == true)' "$snapshot_file" 2>/dev/null)" == "true" ]]; then
        PTR_ALLOWED=true
    fi
fi


# ── Try reverse DNS for a single IP (with timeout) ──────────
# Smart domain shortening, into <var> with no subshell: strips leftmost subdomains until the
# host fits MAX_HOST_LEN; a raw IPv4 passes through, an IPv6 is cut with "..", and a bare TLD
# is never the answer (the original is cut with ".." instead). Trailing newlines are dropped.
_op_shorten_host_into() {
    local -n _op_sh_out="$1"
    local _op_sh_host="$2" _op_sh_rem _op_sh_best="" _op_sh_strip
    if [[ ${#_op_sh_host} -le $MAX_HOST_LEN ]] || [[ "$_op_sh_host" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        _op_sh_out="$_op_sh_host"
    elif [[ "$_op_sh_host" =~ : ]]; then
        _op_sh_out="${_op_sh_host:0:$((MAX_HOST_LEN - 2))}.."
    else
        _op_sh_rem="$_op_sh_host"
        while true; do
            _op_sh_strip="${_op_sh_rem#*.}"
            if [[ "$_op_sh_strip" == "$_op_sh_rem" ]]; then
                break
            fi
            _op_sh_rem="$_op_sh_strip"
            if [[ ${#_op_sh_rem} -le $MAX_HOST_LEN ]]; then
                _op_sh_best="$_op_sh_rem"
                break
            fi
        done
        if [[ -n "$_op_sh_best" && "$_op_sh_best" == *.* ]]; then
            _op_sh_out="$_op_sh_best"
        else
            _op_sh_out="${_op_sh_host:0:$((MAX_HOST_LEN - 2))}.."
        fi
    fi
    while [[ "$_op_sh_out" == *$'\n' ]]; do _op_sh_out="${_op_sh_out%$'\n'}"; done
}

# Reverse lookup, into <var>: the PTR name getent gives, or the address itself. The lookup
# keeps its timeout (getent has no bound of its own); the name is each output line's second
# blank-separated field (what awk '{print $2}' printed), joined by newlines, trailing ones dropped.
_op_resolve_host_into() {
    local -n _op_rh_out="$1"
    local _op_rh_ip="$2" _op_rh_res="" _op_rh_f2 _op_rh_line
    local -a _op_rh_lines=()
    mapfile -t _op_rh_lines < <(timeout "${DNS_TIMEOUT}s" getent hosts "$_op_rh_ip" 2>/dev/null)
    for _op_rh_line in "${_op_rh_lines[@]}"; do
        _op_rh_f2=""
        read -r _ _op_rh_f2 _ <<< "$_op_rh_line"
        _op_rh_res+="$_op_rh_f2"$'\n'
    done
    while [[ "$_op_rh_res" == *$'\n' ]]; do _op_rh_res="${_op_rh_res%$'\n'}"; done
    if [[ -n "$_op_rh_res" && "$_op_rh_res" != "$_op_rh_ip" ]]; then
        _op_rh_out="$_op_rh_res"
    else
        _op_rh_out="$_op_rh_ip"
    fi
    while [[ "$_op_rh_out" == *$'\n' ]]; do _op_rh_out="${_op_rh_out%$'\n'}"; done
}


# ── Gather connection data ──────────────────────────────────
# Use numeric-only ss for speed and reliable parsing
raw_data=$(ss -tn state established 2>/dev/null) || raw_data=""

# Parse connections: extract remote host and port
# ss -tn format: "Recv-Q Send-Q Local-Addr:Port Peer-Addr:Port"
declare -a hosts=()
declare -a ports=()
count=0
total_count=0

while IFS= read -r line; do
    # Skip header line
    [[ "$line" =~ ^Recv-Q ]] && continue

    total_count=$((total_count + 1))

    # Only collect up to MAX_ROWS for display
    [[ $count -ge $MAX_ROWS ]] && continue

    # Extract peer address:port (4th column)
    # Builtin split. `awk '{print $4}'` was a subshell plus awk per
    # connection line; read with the default IFS splits on runs of blanks and drops
    # leading ones exactly as awk's default FS does, so the fourth field is the same.
    peer=""
    read -r _ _ _ peer _ <<< "$line"
    [[ -z "$peer" ]] && continue

    # Split host and port
    local_host=""
    local_port=""
    if [[ "$peer" =~ ^\[(.+)\]:([0-9]+)$ ]]; then
        # IPv6: [::1]:443
        local_host="${BASH_REMATCH[1]}"
        local_port="${BASH_REMATCH[2]}"
    elif [[ "$peer" =~ ^(.+):([0-9]+)$ ]]; then
        # IPv4: 1.2.3.4:443
        local_host="${BASH_REMATCH[1]}"
        local_port="${BASH_REMATCH[2]}"
    else
        continue
    fi

    # Skip localhost and wildcard
    case "$local_host" in
        127.0.0.1|::1|localhost|"*"|0.0.0.0|::) continue ;;
    esac

    # Resolve peers only through an encrypted DNS path proven by the snapshot.
    if [[ "$PTR_ALLOWED" == "true" ]]; then
        _op_resolve_host_into local_host "$local_host"
    fi

    hosts+=("$local_host")
    ports+=("$local_port")
    count=$((count + 1))
done <<< "$raw_data"

# ── Output Conky markup ─────────────────────────────────────
# Section header with port count
echo "\${voffset 6}\${goto 5}\${font Liberation Sans Narrow:size=10:bold}\${color3}CONNECTIONS \${color1}${total_count} \${color5}\${stippled_hr}\${font}"

# Listening sockets, from the snapshot (conky-status reads /proc/net/{tcp,udp}
# directly, so it sees every user's sockets; `ss -p` as the desktop user does
# not). Public = bound on something other than loopback, wildcard included. A
# non-zero public count is highlighted: it is the box's exposure to its LAN.
listen_display=""
listen_public=""
if [[ -n "$snapshot_file" ]] && _conky_snapshot_is_fresh 2>/dev/null && command -v jq >/dev/null 2>&1; then
    # One jq for both values: this script already runs jq once for the PTR gate, and
    # every extra jq is a fork per 43 s cycle.
    IFS=$'\t' read -r listen_display listen_public < <(jq -r '[(.data.system.network.listening.display // ""), ((.data.system.network.listening.public // "") | tostring)] | @tsv' "$snapshot_file" 2>/dev/null || true)
fi
if [[ -n "$listen_display" ]]; then
    # Text from the snapshot: conky re-parses ${execpi} output, so each "$" is doubled.
    listen_text="$(conky_text_escape "$listen_display")"
    if [[ "$listen_public" =~ ^[0-9]+$ ]] && (( listen_public > 0 )); then
        echo "\${voffset 6}\${goto 5}\${font Liberation Sans Narrow:size=10}\${color3}Listening: \${color7}${listen_text}"
    else
        echo "\${voffset 6}\${goto 5}\${font Liberation Sans Narrow:size=10}\${color3}Listening: \${color1}${listen_text}"
    fi
fi

# Column labels
echo "\${voffset 6}\${goto 5}\${font Liberation Sans Narrow:size=10}\${color2}IP\${alignr}PORT"

# Connection rows
if [[ $count -eq 0 ]]; then
    echo "\${voffset 6}\${goto 5}\${font Liberation Sans Narrow:size=10}\${color3}No connections"
else
    for ((i = 0; i < count; i++)); do
        # A reverse-DNS name is chosen by whoever controls the peer's PTR record, and conky
        # re-parses ${execpi} output: each "$" is doubled (conky-gateway-common.sh).
        _op_shorten_host_into short_host "${hosts[$i]}"
        conky_text_escape_to short "$short_host"
        echo "\${voffset 6}\${goto 5}\${font Liberation Sans Narrow:size=10}\${color1}${short}\${alignr}${ports[$i]}"
    done
fi

# Pad remaining rows to keep consistent section height
for ((i = count; i < MAX_ROWS; i++)); do
    echo "\${voffset 6}\${goto 5}\${font Liberation Sans Narrow:size=10}\${color5} "
done
