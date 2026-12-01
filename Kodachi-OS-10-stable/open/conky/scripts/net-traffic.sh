#!/bin/bash

# net-traffic.sh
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
# Last updated: 2026-03-02
#
# Description:
# Kodachi Conky helper script for dashboard/runtime panel data.
# Uses the conky-status gateway where applicable.

set -u
# Answer from the snapshot-generation memo when nothing this script reads has
# changed (conky-snapshot-memo.sh explains why the output is identical). Any doubt
# falls through to the unchanged body below.
if [[ -z "${CONKY_MEMO_INNER:-}" && -r "${BASH_SOURCE[0]%/*}/conky-snapshot-memo.sh" ]]; then
    . "${BASH_SOURCE[0]%/*}/conky-snapshot-memo.sh" && conky_memo_run "${BASH_SOURCE[0]}" "$@"
fi
FIELD="${1:-iface}"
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
# The binary lookup with no subshell when the helper has its no-subshell form; a helper
# without it (an older or a stub gateway file) takes the command-substitution form.
BIN=""
if declare -F conky_gateway_find_binary_into >/dev/null 2>&1; then
    conky_gateway_find_binary_into BIN 2>/dev/null || true
else
    BIN=$(conky_gateway_find_binary 2>/dev/null || true)
fi
# The system panel's five TRAFFIC rows in one run (one ${execpi} instead of five ${execi}
# processes every panel tick). Each slot is what the per-field mode printed, escaped for conky
# because ${execpi} output is re-parsed, all five from ONE snapshot read.
if [[ "$FIELD" == lines-conky ]]; then
    _r='${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color2}'
    _iface="N/A" _up="N/A" _down="N/A" _tup="N/A" _tdown="N/A"
    if [[ -n "$BIN" ]]; then
        conky_gateway_prefetch "net-traffic.iface" "net-traffic.up" "net-traffic.down" "net-traffic.totalup" "net-traffic.totaldown" || true
        conky_gateway_value _v "net-traffic.iface" "N/A" 2 "$BIN"; conky_text_escape_to _iface "$_v"
        conky_gateway_value _v "net-traffic.up" "N/A" 2 "$BIN"; conky_text_escape_to _up "$_v"
        conky_gateway_value _v "net-traffic.down" "N/A" 2 "$BIN"; conky_text_escape_to _down "$_v"
        conky_gateway_value _v "net-traffic.totalup" "N/A" 2 "$BIN"; conky_text_escape_to _tup "$_v"
        conky_gateway_value _v "net-traffic.totaldown" "N/A" 2 "$BIN"; conky_text_escape_to _tdown "$_v"
    fi
    printf '%s\n' "${_r}"'Card: ${color1}${alignr}'"${_iface}" \
        "${_r}"'Up: ${color1}${alignr}'"${_up} KiB/s" \
        "${_r}"'Down: ${color1}${alignr}'"${_down} KiB/s" \
        "${_r}"'Upload: ${color1}${alignr}'"${_tup}" \
        "${_r}"'Download: ${color1}${alignr}'"${_tdown}"
    exit 0
fi
if [[ -z "$BIN" ]]; then
    echo "N/A"
    exit 0
fi
case "$FIELD" in
    gauges)
        # BATCH FIELD FOR THE GAUGES PANEL: up, down and totalpercent in ONE invocation,
        # emitted as three lines in that order.
        #
        # conky-gauges.lua asked for these three separately on every 3-second draw, so the
        # panel paid three bash startups, three stat calls and three jq calls twenty times a
        # minute. On a live <lab-host> beta system, one
        # gateway call costs ~322 ms and ~15 forks, and /proc cutime+cstime attributed
        # 16.33 CPU-seconds per minute of child work to this one panel.
        #
        # This changes NOTHING about refresh rate or displayed values: the three keys come
        # out of the same snapshot read that a single one would have used, and
        # conky_gateway_get_many falls back to the per-key path whenever the batch cannot be
        # served, so the values are identical either way.
        # Defensive: conky_gateway_get_many lives in conky-gateway-common.sh, which is
        # sourced above with `|| true`. If that source ever fails, the function is undefined
        # and the batch would emit nothing at all, which the Lua caller would read as a short
        # read. Fall back to the three single-key calls, which is exactly what it did before.
        if declare -F conky_gateway_get_many >/dev/null 2>&1; then
            conky_gateway_get_many "0" "net-traffic.up" "net-traffic.down" "net-traffic.totalpercent"
        else
            conky_gateway_get_or_default "net-traffic.up" "0" 2 "$BIN"
            conky_gateway_get_or_default "net-traffic.down" "0" 2 "$BIN"
            conky_gateway_get_or_default "net-traffic.totalpercent" "0" 2 "$BIN"
        fi
        ;;
    iface|up|down|totalup|totaldown)
        conky_gateway_get_or_default "net-traffic.$FIELD" "N/A" 2 "$BIN"
        ;;
    totalbytes_up|totalbytes_down|totalpercent)
        conky_gateway_get_or_default "net-traffic.$FIELD" "0" 2 "$BIN"
        ;;
    *)
        echo "N/A"
        ;;
esac
