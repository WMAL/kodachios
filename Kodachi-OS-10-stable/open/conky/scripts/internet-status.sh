#!/bin/bash

# internet-status.sh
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
FIELD="${1:-status}"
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
# The health adapter has classified connectivity into a QUALITY tier since
# 2026-05 (green: IP+DNS fine; yellow: routable but DNS broken or cache-only;
# red: only HTTP works, the classic Tor/proxy path; off: nothing answers) and
# documented that the panel should show it. The panel only ever rendered the
# On/Off string. `tier` exposes it; `conky` renders the whole coloured value in
# ONE execpi call so the conf does not need three nested ${if_match} probes.
# Both fall back to the plain status so an older snapshot still renders.
tier_value() {
    local t
    t=$(conky_gateway_get_or_default "internet-tier" "" 2 "$BIN")
    case "$t" in
        green|yellow|red|off) printf '%s\n' "$t"; return 0 ;;
    esac
    case "$(conky_gateway_get_or_default "internet-status" "N/A" 2 "$BIN")" in
        Online) echo "green" ;;
        Offline) echo "off" ;;
        *) echo "unknown" ;;
    esac
}
case "$FIELD" in
    tier) tier_value ;;
    conky)
        case "$(tier_value)" in
            green)      printf '%s\n' '${color1}On' ;;
            yellow|red) printf '%s\n' '${color7}On' ;;
            off)        printf '%s\n' '${color6}Off' ;;
            *)          printf '%s\n' '${color3}?' ;;
        esac
        ;;
    *) conky_gateway_get_or_default "internet-status" "N/A" 2 "$BIN" ;;
esac
