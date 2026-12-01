#!/bin/bash

# security-metrics.sh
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
FIELD="${1:-score}"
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

# `printf '%s' "$v" | tr -d '\r' | xargs` (xargs runs echo: blank runs collapse to one space,
# quotes and backslashes are interpreted, a lone option word prints nothing, no input prints an
# empty line) answered in the shell, into <var>, when <value> is empty or plain words with one
# space between them, made of characters none of those rules touch and none starting with "-":
# for such a value the pipeline prints the value itself. Any other value takes the pipeline.
_sm_xargs_trim_into() {
    local -n _sm_xt_out="$1"
    local _sm_xt_v="${2:-}"
    local _sm_xt_word='[A-Za-z0-9_./:%+@,=][A-Za-z0-9_./:%+@,=-]*'
    if [[ -z "$_sm_xt_v" || "$_sm_xt_v" =~ ^${_sm_xt_word}( ${_sm_xt_word})*$ ]]; then
        _sm_xt_out="$_sm_xt_v"
    else
        _sm_xt_out=$(printf '%s' "$_sm_xt_v" | tr -d '\r' | xargs 2>/dev/null || printf '%s' "$_sm_xt_v")
    fi
}

# tr '[:upper:]' '[:lower:]' lowers ASCII letters only (it works byte by byte); ${v,,} under
# LC_ALL=C does exactly that. The C locale is scoped to this one helper, so nothing else in a
# caller turns byte-wise. The value carries no trailing newline for $(...) to have dropped.
_sm_lower_ascii_into() {
    local -n _sm_la_out="$1"
    local LC_ALL=C
    _sm_la_out="${2,,}"
}

normalize_onoff_value() {
    local raw="${1:-}"
    local lowered=""

    _sm_xargs_trim_into raw "$raw"
    _sm_lower_ascii_into lowered "$raw"

    case "$lowered" in
        on) echo "On" ;;
        off) echo "Off" ;;
        *) echo "$raw" ;;
    esac
}

get_hardening_display() {
    local display

    conky_gateway_value display "data.health.hardening.display" "N/A" 2 "$BIN"
    _sm_xargs_trim_into display "$display"

    case "$display" in
        ""|"N/A"|"n/a"|"-") echo "N/A" ;;
        *)
            echo "$display"
            ;;
    esac
}

case "$FIELD" in
    usbguard) _sm_keys=("data.system.services.usbguard") ;;
    usbkill) _sm_keys=("data.system.services.usbkill") ;;
    score|score-conky) _sm_keys=("data.health.percentage_display" "data.health.score_display" "data.health.level") ;;
    harden) _sm_keys=("data.health.hardening.display") ;;
    identity-conky) _sm_keys=("security-metrics.identity" "security-metrics.identity-alerts") ;;
    *) _sm_keys=() ;;
esac
if (( ${#_sm_keys[@]} > 0 )) && declare -F conky_gateway_prefetch >/dev/null 2>&1; then
    conky_gateway_prefetch "${_sm_keys[@]}" 2>/dev/null || true
fi

case "$FIELD" in
    usbguard)
        conky_gateway_value value "data.system.services.usbguard" "N/A" 2 "$BIN"
        normalize_onoff_value "$value"
        ;;
    usbkill)
        conky_gateway_value value "data.system.services.usbkill" "N/A" 2 "$BIN"
        normalize_onoff_value "$value"
        ;;
    # conkyrc-security.conf renders this as "<value>/100", so it MUST be the
    # normalised percentage, not the raw weighted point total. health-control
    # scores against an ADAPTIVE maximum (81 on a live ISO / legacy BIOS, 100 on
    # an installed EFI box) because checks that cannot physically apply are
    # dropped from the denominator rather than failed. `score_display` is that
    # raw total, so pairing it with "/100" under-reports: 43.8 points out of an
    # applicable 81 is 54%, but rendered as "44/100".
    #
    # `percentage_display` is emitted by conky-status >= the build that added it.
    # Fall back to the raw total on older binaries so the panel keeps showing a
    # number instead of N/A until the new conky-status is deployed.
    # score-conky is the same reading, coloured for a conky line: health-control
    # says "Incomplete" while a critical check (firewall, kill switch, Tor routing, DNS leak protection)
    # could not be read, whatever the percentage, so the score then shows in the warning colour with
    # the word, never green. The panels call it through ${execpi}.
    score|score-conky)
        conky_gateway_value value "data.health.percentage_display" "N/A" 2 "$BIN"
        if [ -z "$value" ] || [ "$value" = "N/A" ]; then
            conky_gateway_value value "data.health.score_display" "N/A" 2 "$BIN"
        fi
        # DEGRADED CYCLE: when conky-status cannot compute the score it still
        # writes a full health block, but flags it (sections.score:false,
        # level "Unknown", score 0.0). That 0 is a NO-READING SENTINEL, not a
        # real score of zero. Rendering it as "Score: 0/100" tells the user their
        # machine is completely unprotected, which is a lie. Print "--" instead.
        # (A genuinely 0-scoring machine still gets a real level, e.g. "Critical",
        # so it is not suppressed by this check.)
        # "N/A" joined the sentinel set on 2026-09-28: conky-status used to publish
        # `score: 0` / `percentage_display: "0"` on a degraded cycle and now publishes
        # null / "N/A", which is more honest at the source but reaches this script as
        # its own "N/A" default and so missed the guard below. Both spellings of "no
        # reading" now print this panel's own sentinel.
        conky_gateway_value level "data.health.level" "" 2 "$BIN"
        if [ "$level" = "Unknown" ] && { [ "$value" = "0" ] || [ -z "$value" ] || [ "$value" = "N/A" ]; }; then
            value="--"
        fi
        if [ "$FIELD" = score-conky ]; then
            # score-conky is an ${execpi}: conky re-parses it, so the value's "$" is doubled.
            value_text="$(conky_text_escape "$value")"
            if [ "$level" = "Incomplete" ]; then
                printf '%s\n' "\${color7}${value_text}/100 Incomplete"
            else
                printf '%s\n' "\${color1}${value_text}/100"
            fi
        else
            printf '%s\n' "$value"
        fi
        ;;
    # The underlying raw weighted points and their adaptive ceiling, for callers
    # that want the absolute figures rather than the percentage.
    score_points) conky_gateway_get_or_default "data.health.score_display" "N/A" 2 "$BIN" ;;
    score_max) conky_gateway_get_or_default "data.health.max_score" "N/A" 2 "$BIN" ;;
    harden) get_hardening_display ;;
    # The identity watch (kodachi-soc identity alerts). Watching shows the alert count when
    # there is a current document; off is neutral; unreadable is red; a snapshot without the
    # field and anything else print Unknown.
    identity-conky)
        conky_gateway_value status "security-metrics.identity" "unknown" 2 "$BIN"
        conky_gateway_value count "security-metrics.identity-alerts" "" 2 "$BIN"
        # identity-conky is an ${execpi}: the alert count is printed through conky_text_escape.
        case "$count" in ""|"N/A"|"null") suffix="" ;; *) suffix=" ($(conky_text_escape "$count"))" ;; esac
        case "$status" in
            watching) printf '%s\n' "\${color1}Watching${suffix}" ;;
            watching_partial) printf '%s\n' "\${color7}Partial${suffix}" ;;
            off) printf '%s\n' '${color3}Off' ;;
            unreadable) printf '%s\n' '${color6}Unreadable' ;;
            *) printf '%s\n' '${color7}Unknown' ;;
        esac
        ;;
    *) echo "N/A" ;;
esac
