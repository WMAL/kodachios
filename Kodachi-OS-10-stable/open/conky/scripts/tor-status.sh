#!/bin/bash

# tor-status.sh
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
FIELD="${1:-tor}"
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
# Whole security-panel rows (one ${execpi} per row instead of one process per field). Each
# slot prints exactly what the per-field mode below printed for it, every non-constant value
# escaped for conky (RULE: execpi output is re-parsed), all fields from ONE snapshot read.
case "$FIELD" in
    line-tor|line-torrified)
        _row='${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}'
        if [[ -z "$BIN" ]]; then
            # Every per-field object printed N/A without a binary.
            case "$FIELD" in
                line-tor) printf '%s\n' "${_row}"'Tor: N/A ${color3}N/A ${color7}N/A${alignr}${color3}Tor DNS: N/A' ;;
                *) printf '%s\n' "${_row}"'Torrified: N/A${alignr}${color3}Tor Backend: ${color1}N/A' ;;
            esac
            exit 0
        fi
        if [[ "$FIELD" == line-tor ]]; then
            conky_gateway_prefetch "data.tor.onoff" "tor-status.pool" "tor-status.bootstrap" "data.tor.tor_dns_onoff" || true
            conky_gateway_value _v "data.tor.onoff" "N/A" 2 "$BIN"
            case "$_v" in On) _tor='${color1}On' ;; Off) _tor='${color6}Off' ;; *) _tor='${color7}Unknown' ;; esac
            conky_gateway_value _v "tor-status.pool" "" 2 "$BIN"
            case "$_v" in ""|"N/A"|"null") _pool="" ;; *) conky_text_escape_to _pool "(${_v// of //})" ;; esac
            conky_gateway_value _v "tor-status.bootstrap" "" 2 "$BIN"
            case "$_v" in ""|"N/A"|"null") _boot="" ;; *) conky_text_escape_to _boot "$_v" ;; esac
            conky_gateway_value _v "data.tor.tor_dns_onoff" "N/A" 2 "$BIN"
            case "$_v" in On) _dns='${color1}On' ;; Off) _dns='${color6}Off' ;; *) _dns='${color7}Unknown' ;; esac
            printf '%s\n' "${_row}Tor: ${_tor} "'${color3}'"${_pool} "'${color7}'"${_boot}"'${alignr}${color3}Tor DNS: '"${_dns}"
        else
            conky_gateway_prefetch "data.tor.torrified_onoff" "data.tor.backend" || true
            conky_gateway_value _v "data.tor.torrified_onoff" "N/A" 2 "$BIN"
            case "$_v" in On) _torr='${color1}On' ;; Off) _torr='${color6}Off' ;; *) _torr='${color7}Unknown' ;; esac
            conky_gateway_value _v "data.tor.backend" "N/A" 2 "$BIN"; conky_text_escape_to _backend "$_v"
            printf '%s\n' "${_row}Torrified: ${_torr}"'${alignr}${color3}Tor Backend: ${color1}'"${_backend}"
        fi
        exit 0
        ;;
esac
if [[ -z "$BIN" ]]; then
    echo "N/A"
    exit 0
fi
case "$FIELD" in
    tor) conky_gateway_get_or_default "data.tor.onoff" "N/A" 2 "$BIN" ;;
    tordns) conky_gateway_get_or_default "data.tor.tor_dns_onoff" "N/A" 2 "$BIN" ;;
    torrified) conky_gateway_get_or_default "data.tor.torrified_onoff" "N/A" 2 "$BIN" ;;
    backend) conky_gateway_get_or_default "data.tor.backend" "N/A" 2 "$BIN" ;;
    dnscrypt) conky_gateway_get_or_default "data.dns.dnscrypt_onoff" "N/A" 2 "$BIN" ;;
    # "N of M" Kodachi Tor instances, compacted to "(N/M)" for the Tor row. The
    # snapshot has carried instances_display since 2026-08-18 (check-tor-all is
    # the only producer of it) and no panel row ever showed it: "Tor: On" with
    # 0 of 5 instances alive read exactly like 5 of 5. Empty when the snapshot
    # predates the field or the pool probe failed, so the row degrades to the
    # old plain "Tor: On".
    pool)
        value=$(conky_gateway_get_or_default "tor-status.pool" "" 2 "$BIN")
        case "$value" in
            ""|"N/A"|"null") ;;
            *) printf '(%s)\n' "${value// of //}" ;;
        esac
        ;;
    # The security panel rendered these three rows as
    #   ${if_match "${execi 17 tor-status.sh X}" == "On"}${color1}On${else}${color6}Off${endif}
    # so "?" (adapters/tor.rs publishes it when tor-switch did not answer) and "N/A"
    # (no tor block in the snapshot) both printed a red "Off": a failed read shown as
    # "not Tor". These modes print the coloured value for ${execpi}: On and Off exactly
    # as before, anything else "Unknown". One process per row instead of one per
    # if_match branch.
    tor-conky|tordns-conky|torrified-conky)
        case "$FIELD" in
            tor-conky) _tor_key="data.tor.onoff" ;;
            tordns-conky) _tor_key="data.tor.tor_dns_onoff" ;;
            *) _tor_key="data.tor.torrified_onoff" ;;
        esac
        case "$(conky_gateway_get_or_default "$_tor_key" "N/A" 2 "$BIN")" in
            On) printf '%s\n' '${color1}On' ;;
            Off) printf '%s\n' '${color6}Off' ;;
            *) printf '%s\n' '${color7}Unknown' ;;
        esac
        ;;
    # DNSCrypt's row, one exec with an amber third state: the old
    # two-exec if_match chain printed "Off" for "Unknown", which conky-status
    # publishes when the dnscrypt read failed or lacked a field.
    dnscrypt-conky)
        case "$(conky_gateway_get_or_default "data.dns.dnscrypt_onoff" "N/A" 2 "$BIN")" in
            On) printf '%s\n' '${color1}On' ;;
            Up) printf '%s\n' '${color7}Up' ;;
            Off) printf '%s\n' '${color6}Off' ;;
            *) printf '%s\n' '${color7}Unknown' ;;  # dnscrypt read failed or lacked a field
        esac
        ;;
    # Kodachi's Tor pool bootstrap, "45%" only while the lowest instance is below 100.
    # Empty when it is 100, unread, or the snapshot predates the field (an older
    # conky-status), so the Tor row stays as it was.
    bootstrap)
        value=$(conky_gateway_get_or_default "tor-status.bootstrap" "" 2 "$BIN")
        case "$value" in
            ""|"N/A"|"null") ;;
            *) printf '%s\n' "$value" ;;
        esac
        ;;
    # The firewall-rules watch. Off is the default and a choice, so it is neutral, not
    # red; "?" (the state file could not be read), a snapshot without the field and anything
    # else print Unknown, never Off.
    fwwatch-conky)
        case "$(conky_gateway_get_or_default "tor-status.fwwatch" "N/A" 2 "$BIN")" in
            On) printf '%s\n' '${color1}On' ;;
            Off) printf '%s\n' '${color3}Off' ;;
            *) printf '%s\n' '${color7}Unknown' ;;
        esac
        ;;
    *) echo "N/A" ;;
esac
