#!/bin/bash

# crypto-price.sh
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
COIN="${1:-btc}"
COIN_LC=$(printf '%s' "$COIN" | tr '[:upper:]' '[:lower:]')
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
# The system panel's price rows in one run. They used to be
# ${if_match "${execi 300 crypto-price.sh state}" == "off"} <Prices off row> ${else} <3 rows> ${endif}
# with one process per price; each slot is what the per-coin mode printed, escaped for conky
# because ${execpi} output is re-parsed, all from ONE snapshot read.
if [[ "$COIN_LC" == block-conky ]]; then
    _r='${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}'
    _state="N/A"
    declare -A _p=([btc]="N/A" [eth]="N/A" [xmr]="N/A" [azero]="N/A" [xau]="N/A" [xag]="N/A")
    if [[ -n "$BIN" ]]; then
        conky_gateway_prefetch "crypto-price.state" "crypto-price.btc" "crypto-price.eth" "crypto-price.xmr" \
            "crypto-price.azero" "crypto-price.xau" "crypto-price.xag" || true
        conky_gateway_value _state "crypto-price.state" "unknown" 2 "$BIN"
        for _c in btc eth xmr azero xau xag; do
            conky_gateway_value _v "crypto-price.$_c" "N/A" 2 "$BIN"; conky_text_escape_to _e "$_v"; _p[$_c]="$_e"
        done
    fi
    if [[ "$_state" == "off" ]]; then
        printf '%s\n' "${_r}"'Prices off${alignr}${color7}enable in Dashboard'
    else
        printf '%s\n' "${_r}"'BTC: ${color7}'"${_p[btc]}"'${alignr}${color3}ETH: ${color7}'"${_p[eth]}" \
            "${_r}"'XMR: ${color7}'"${_p[xmr]}"'${alignr}${color3}AZERO: ${color7}'"${_p[azero]}" \
            "${_r}"'GOLD: ${color7}'"${_p[xau]}"'${alignr}${color3}SILVER: ${color7}'"${_p[xag]}"
    fi
    exit 0
fi
if [[ -z "$BIN" ]]; then
    echo "N/A"
    exit 0
fi

case "$COIN_LC" in
    state)
        # "off" while the price ticker is switched off (on by default),
        # "on" when conky-status polled prices, "unknown" when the state was not read.
        # conkyrc-system.conf shows one "Prices off" row for "off", and the price rows
        # otherwise. Unknown is NOT off: an unread state keeps the rows and their N/A.
        conky_gateway_get_or_default "crypto-price.state" "unknown" 2 "$BIN"
        ;;
    btc|eth|xmr|azero|xau|xag)
        conky_gateway_get_or_default "crypto-price.$COIN_LC" "N/A" 2 "$BIN"
        ;;
    gold)
        conky_gateway_get_or_default "crypto-price.xau" "N/A" 2 "$BIN"
        ;;
    silver)
        conky_gateway_get_or_default "crypto-price.xag" "N/A" 2 "$BIN"
        ;;
    *)
        echo "N/A"
        ;;
esac
