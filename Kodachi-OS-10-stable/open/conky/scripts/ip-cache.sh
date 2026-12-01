#!/bin/bash

# ip-cache.sh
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
FIELD="${1:-ip}"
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
# The security panel's Country/City row in one run: each slot is what the per-field mode
# printed, escaped for conky because ${execpi} output is re-parsed, from ONE snapshot read.
if [[ "$FIELD" == line-geo ]]; then
    _row='${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}Country: ${color1}'
    if [[ -z "$BIN" ]]; then
        printf '%s\n' "${_row}"'N/A${alignr}${color3}City: ${color1}N/A'
        exit 0
    fi
    conky_gateway_prefetch "ip-cache.country" "ip-cache.city" || true
    conky_gateway_value _v "ip-cache.country" "N/A" 2 "$BIN"; conky_text_escape_to _country "$_v"
    conky_gateway_value _v "ip-cache.city" "N/A" 2 "$BIN"; conky_text_escape_to _city "$_v"
    printf '%s\n' "${_row}${_country}"'${alignr}${color3}City: ${color1}'"${_city}"
    exit 0
fi
if [[ -z "$BIN" ]]; then
    echo "N/A"
    exit 0
fi
case "$FIELD" in
    ip|country|city)
        conky_gateway_get_or_default "ip-cache.$FIELD" "N/A" 2 "$BIN"
        ;;
    *)
        echo "N/A"
        ;;
esac
