#!/bin/bash

# auth-detail.sh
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
FIELD="${1:-authenticated}"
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
# The security panel's two account rows in one run. They used to sit inside
# ${if_match "${execi 37 auth-detail.sh authenticated}" == "Yes"} ... ${endif}, so they are
# printed only when that field reads exactly "Yes"; each slot is what the per-field mode
# printed, escaped for conky because ${execpi} output is re-parsed, from ONE snapshot read.
_auth_group_label() { # <var> <value>: the group mode's tier mapping
    local -n _agl_out="$1"
    local _lc="${2,,}"
    if [[ -z "$2" || "$2" == "N/A" ]]; then
        _agl_out="$2"
        return 0
    fi
    case "$_lc" in
        vip|premium) _agl_out="Premium" ;;
        custom) _agl_out="Custom" ;;
        normal) _agl_out="Normal" ;;
        *) _agl_out="${_lc^}" ;;
    esac
}
if [[ "$FIELD" == lines-conky ]]; then
    # Without a binary the authenticated field printed N/A: the rows stay hidden.
    [[ -n "$BIN" ]] || exit 0
    conky_gateway_prefetch "auth-detail.authenticated" "auth-detail.group" "auth-detail.blocked" \
        "auth-detail.sessionid" "auth-detail.secureid" || true
    conky_gateway_value _v "auth-detail.authenticated" "N/A" 2 "$BIN"
    [[ "$_v" == "Yes" ]] || exit 0
    conky_gateway_value _v "auth-detail.group" "N/A" 2 "$BIN"
    _auth_group_label _g "$_v"; conky_text_escape_to _group "$_g"
    conky_gateway_value _v "auth-detail.blocked" "?" 2 "$BIN"
    case "$_v" in
        On) _blocked='${color6}On' ;;
        Off) _blocked='${color1}Off' ;;
        *) _blocked='${color3}?' ;;
    esac
    conky_gateway_value _v "auth-detail.sessionid" "N/A" 2 "$BIN"; conky_text_escape_to _sess "$_v"
    conky_gateway_value _v "auth-detail.secureid" "N/A" 2 "$BIN"; conky_text_escape_to _sec "$_v"
    printf '%s\n' '${voffset 4}${goto 5}${font Liberation Sans Narrow:size=10}${color3}Group: ${color1}'"${_group}"'${alignr}${color3}Blocked: '"${_blocked}"
    printf '%s\n' '${voffset 2}${goto 5}${font Liberation Sans Narrow:size=10}${color3}SessID: ${color1}'"${_sess}"'${alignr}${color3}SecID: ${color1}'"${_sec}"
    exit 0
fi
if [[ -z "$BIN" ]]; then
    echo "N/A"
    exit 0
fi
case "$FIELD" in
    group)
        # The auth-shared JSON exposes the user's tier in lowercase
        # (normal / premium / custom / vip / …). Conky rendered it
        # verbatim, so the Security panel showed "premium" with a
        # lowercase "p" in the SIGNAL DECK. A user report
        # with a screenshot, plus a follow-up ("how about
        # normal custom, will they all have the fix? you have to be
        # smart"): mirror the dashboard's tier mapping so conky and
        # dashboard agree (see LaunchReadiness.svelte: vip→Premium,
        # premium→Premium, custom→Custom, normal→Normal, fallback
        # first-letter-cap). Bash `${val^}` alone would render `vip`
        # as `Vip` which is wrong (it's an acronym, and the dashboard
        # collapses vip into Premium).
        _val=$(conky_gateway_get_or_default "auth-detail.$FIELD" "N/A" 2 "$BIN")
        if [[ -z "$_val" || "$_val" == "N/A" ]]; then
            echo "$_val"
        else
            _lc="${_val,,}"
            case "$_lc" in
                vip|premium)   echo "Premium" ;;
                custom)        echo "Custom" ;;
                normal)        echo "Normal" ;;
                *)             echo "${_lc^}" ;;
            esac
        fi
        ;;
    authenticated|blocked|sessionid|secureid)
        conky_gateway_get_or_default "auth-detail.$FIELD" "N/A" 2 "$BIN"
        ;;
    # The Blocked row's coloured token: a read without is_blocked is "?", never the
    # green "Off" the two-way if_match drew for it.
    blocked-conky)
        case "$(conky_gateway_get_or_default "auth-detail.blocked" "?" 2 "$BIN")" in
            On) printf '%s\n' '${color6}On' ;;
            Off) printf '%s\n' '${color1}Off' ;;
            *) printf '%s\n' '${color3}?' ;;
        esac
        ;;
    *)
        echo "N/A"
        ;;
esac
