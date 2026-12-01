#!/bin/bash

# ai-agents.sh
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
FIELD="${1:-list}"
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
if [[ -z "$BIN" ]]; then
    echo "N/A"
    exit 0
fi

read_ai_snapshot_field() {
    local jq_expr="$1"
    local snapshot_file

    snapshot_file=$(conky_gateway_snapshot_path 2>/dev/null || true)
    [[ -n "$snapshot_file" && -s "$snapshot_file" ]] || return 1
    jq -r "$jq_expr // empty" "$snapshot_file" 2>/dev/null
}

case "$FIELD" in
    count)
        snapshot_count="$(read_ai_snapshot_field '.data.system.runtime.ai.count' || true)"
        if [[ -n "${snapshot_count:-}" ]]; then
            printf '%s\n' "$snapshot_count"
            exit 0
        fi
        conky_gateway_get_or_default "data.system.runtime.ai.count" "0" 2 "$BIN"
        ;;
    list)
        snapshot_list="$(read_ai_snapshot_field '.data.system.runtime.ai.conky' || true)"
        # Right after boot the snapshot holds the "detection did not finish" placeholder, not a
        # list: show a short neutral value beside the "AI Agents" label (conky-gateway-common.sh).
        if conky_runtime_block_is_pending "${snapshot_list:-}"; then
            printf '%s\n' '${color3}checking...'
            exit 0
        fi
        if [[ -n "${snapshot_list:-}" ]]; then
            printf '%s\n' "$snapshot_list"
            exit 0
        fi
        # A BLANK PANEL IS NOT A STATUS. On the <lab-host>-3 live ISO: all 8
        # ai-* binaries are installed and none is running, so the snapshot carries
        # ai.entries=[] / count=0 and this rendered an empty region with no
        # explanation. Say so instead, and distinguish "not installed" from
        # "installed but idle" so the panel is actionable either way.
        ai_list="$(conky_gateway_get_multiline_or_default "ai-agents.list" "" 5 "$BIN")"
        if conky_runtime_block_is_pending "$ai_list"; then
            printf '%s\n' '${color3}checking...'
        elif [[ -n "${ai_list//[[:space:]]/}" ]]; then
            printf '%s\n' "$ai_list"
        elif ls /opt/kodachi/dashboard/hooks/ai-* >/dev/null 2>&1; then
            echo "no agents running"
        else
            echo "not installed"
        fi
        ;;
    *)
        echo "N/A"
        ;;
esac
