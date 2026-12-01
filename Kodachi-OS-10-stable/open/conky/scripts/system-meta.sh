#!/bin/bash

# system-meta.sh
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
# changed (conky-snapshot-memo.sh explains why the output is identical). Besides the
# snapshot this script reads build-meta.json, so every candidate path
# resolve_build_meta_file below may pick is declared: one appearing, disappearing
# or changing is a miss. Any doubt falls through to the unchanged body below.
if [[ -z "${CONKY_MEMO_INNER:-}" && -r "${BASH_SOURCE[0]%/*}/conky-snapshot-memo.sh" ]]; then
    # shellcheck disable=SC2034  # read by conky_memo_run in the sourced helper
    CONKY_MEMO_DEPS=(
        "${BUILD_META_FILE_CACHE:-}"
        "${KODACHI_BUILD_META_FILE:-}"
        "/opt/kodachi/dashboard/hooks/config/build-meta.json"
        "$HOME/k900/dashboard/hooks/config/build-meta.json"
        "$HOME/dashboard/hooks/config/build-meta.json"
        "$HOME/Desktop/dashboard/hooks/config/build-meta.json"
        "/usr/share/kodachi/config/build-meta.json"
    )
    . "${BASH_SOURCE[0]%/*}/conky-snapshot-memo.sh" && conky_memo_run "${BASH_SOURCE[0]}" "$@"
    unset CONKY_MEMO_DEPS
fi
FIELD="${1:-files}"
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

sanitize_value() {
    # PURE BASH ON PURPOSE. This used to be `$(echo "$value" | sed ...)`, which is a subshell
    # plus a sed on EVERY call, and this function is called from get_key, get_build_meta_value,
    # compose_version_with_build and first_non_na, so it is the hottest thing in the conky path.
    #
    # On an installed <lab-host> desktop, in a 40 s window, the machine ran 4,969
    # forks (124/s) while idle, and this script's six subcommands were the top spawners at
    # roughly 31/s between them. `sed s/[[:space:]]\+/ /g` was the single most frequent child
    # command sampled. Each call cost a fork for the command substitution plus a fork for sed;
    # bash parameter expansion costs neither.
    #
    # Proven byte-identical to the sed version over 12 adversarial inputs (leading, trailing and
    # interior runs, tabs, CR, LF, vertical tab, form feed, empty, already-clean), with a
    # positive control confirming a broken implementation is detected.
    local value="${1:-}"
    value="${value//$'\r'/ }"
    value="${value//$'\n'/ }"
    value="${value//$'\t'/ }"
    value="${value//$'\v'/ }"
    value="${value//$'\f'/ }"
    while [[ "$value" == *"  "* ]]; do value="${value//  / }"; done
    value="${value# }"
    value="${value% }"
    # `printf`, NEVER `echo`. MEASURED against the pre-rewrite version: a value
    # of `-n`, `-e`, `-E` or `-ne` is swallowed by bash's builtin echo as an OPTION, so those four
    # inputs printed "N/A" before this function was rewritten and printed an EMPTY LINE afterwards.
    # An empty line in a conky ${exec} is a blank field on the user's desktop, which is exactly
    # the class of silent wrong output this function exists to prevent.
    #
    # AND ONE ACCEPTED DIFFERENCE FROM THE OLD `sed` VERSION, stated rather than hidden: under a
    # UTF-8 locale sed's [[:space:]] also collapsed U+2003, U+3000, U+1680, U+2028 and U+2009 to a
    # space, and these bash substitutions do not, so 9 of 24 measured inputs differ there. They are
    # left alone deliberately: adding multibyte literals to the replacement list behaves differently
    # depending on whether conky runs this under a UTF-8 or a C locale, and that is not a change to
    # make lightly.
    if [[ -z "$value" ]]; then
        printf '%s\n' "N/A"
    else
        printf '%s\n' "$value"
    fi
}

compose_version_with_build() {
    local version=""
    local build=""

    version="$(sanitize_value "${1:-}")"
    build="$(sanitize_value "${2:-}")"
    version="${version#v}"

    if [[ "$version" == "N/A" ]]; then
        echo "N/A"
        return 0
    fi

    # Conky is space-constrained: use the COMPACT dotted form "X.Y.Z.N".
    # Already-dotted (3+ segment) values pass through unchanged.
    if [[ "$version" =~ ^[0-9]+(\.[0-9]+){3,}$ ]]; then
        echo "$version"
        return 0
    fi

    if [[ "$build" =~ ^[0-9]+$ ]] && [[ "$version" =~ ^[0-9]+(\.[0-9]+){2}$ ]]; then
        printf '%s.%s\n' "$version" "$build"
        return 0
    fi

    echo "$version"
}

# Every field evaluates ALL its first_non_na candidates, so one
# call made about nine get_key reads, each a subshell, a stat and a jq (a burst of
# ~440 processes every 300 s on a live session). While the snapshot is fresh every key
# this script names is prefetched with ONE jq (conky_gateway_get_many). On a fresh
# snapshot conky_gateway_get_or_default answers from the same fast-path read with the
# same alias and null rules, and returns the default for an absent or empty key,
# which the sentinel maps back to. A key not prefetched takes the original path.
declare -A SM_PREFETCH=()
SM_PREFETCH_MISS="__SM_PREFETCH_MISS__"
SM_PREFETCH_KEYS=(
    "system-meta.ntp"
    "system-meta.binary-cur"
    "data.versions.binary.cur"
    "data.health.binary_version"
    "data.versions.binary.on"
    "data.online_info.releases.binary_pack.nightly_version"
    "system-meta.binary-on"
    "system-meta.binary-nb"
    "data.versions.binary.nb"
    "data.versions.binary.online.build_number"
    "system-meta.terminal-cur"
    "data.versions.terminal.cur"
    "data.versions.terminal.on"
    "data.online_info.releases.terminal.nightly_version"
    "system-meta.terminal-on"
    "system-meta.terminal-nb"
    "data.versions.terminal.nb"
    "data.versions.terminal.online.build_number"
    "system-meta.desktop-cur"
    "data.versions.desktop.cur"
    "data.versions.desktop.on"
    "data.online_info.releases.desktop.nightly_version"
    "system-meta.desktop-on"
    "system-meta.desktop-nb"
    "data.versions.desktop.nb"
    "data.versions.desktop.online.build_number"
)

get_key() {
    local key="$1"
    local default_value="${2:-N/A}"
    if [[ -z "${BIN:-}" ]]; then
        sanitize_value "$default_value"
        return 0
    fi
    if [[ -n "${SM_PREFETCH[$key]+x}" ]]; then
        local _sm_v="${SM_PREFETCH[$key]}"
        [[ "$_sm_v" == "$SM_PREFETCH_MISS" ]] && _sm_v="$default_value"
        sanitize_value "$_sm_v"
        return 0
    fi
    sanitize_value "$(conky_gateway_get_or_default "$key" "$default_value" 2 "$BIN")"
}

first_non_na() {
    local value
    for value in "$@"; do
        value="$(sanitize_value "$value")"
        if [[ "$value" != "N/A" ]]; then
            echo "$value"
            return 0
        fi
    done
    echo "N/A"
}

BUILD_META_FILE_CACHE="${BUILD_META_FILE_CACHE:-}"

resolve_build_meta_file() {
    if [[ -n "${BUILD_META_FILE_CACHE:-}" ]] && [[ -f "$BUILD_META_FILE_CACHE" ]]; then
        printf '%s\n' "$BUILD_META_FILE_CACHE"
        return 0
    fi

    local candidates=()
    local candidate=""

    if [[ -n "${KODACHI_BUILD_META_FILE:-}" ]]; then
        candidates+=("$KODACHI_BUILD_META_FILE")
    fi

    candidates+=(
        "/opt/kodachi/dashboard/hooks/config/build-meta.json"
        "$HOME/k900/dashboard/hooks/config/build-meta.json"
        "$HOME/dashboard/hooks/config/build-meta.json"
        "$HOME/Desktop/dashboard/hooks/config/build-meta.json"
        "/usr/share/kodachi/config/build-meta.json"
    )

    for candidate in "${candidates[@]}"; do
        if [[ -f "$candidate" ]]; then
            BUILD_META_FILE_CACHE="$candidate"
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    return 1
}

build_meta_lookup() {
    local edition="${1:-}"
    local field="${2:-}"
    local meta_file=""

    [[ -n "$edition" && -n "$field" ]] || return 1
    meta_file="$(resolve_build_meta_file)" || return 1

    python3 - "$meta_file" "$edition" "$field" <<'PY'
import json
import sys
from pathlib import Path

meta_path, edition, field = sys.argv[1:4]

try:
    data = json.loads(Path(meta_path).read_text(encoding="utf-8"))
except Exception:
    raise SystemExit(1)

editions = data.get("editions") or {}
entry = editions.get(edition) or {}

def clean(value):
    if value is None:
        return ""
    if isinstance(value, float) and value.is_integer():
        value = int(value)
    text = str(value).strip()
    if not text or text.lower() == "null":
        return ""
    return text

root_version = clean(data.get("version"))
root_build = clean(data.get("build_number"))
root_nightly = clean(data.get("nightly_version"))
entry_build = clean(entry.get("build_number")) or (root_build if edition == "binary_pack" else "")
entry_nightly = clean(entry.get("nightly_version")) or (root_nightly if edition == "binary_pack" else "")

if field == "version":
    value = clean(entry.get("version")) or root_version
elif field == "build_number":
    value = entry_build
elif field == "nightly_version":
    # Conky uses the COMPACT dotted form "<stamp>.<build>" (e.g. 9.8.2.318).
    # entry_nightly already holds "<version>.<build>" from build-meta.json.
    value = entry_nightly
    if not value and root_version and entry_build:
        value = f"{root_version}.{entry_build}"
else:
    value = clean(entry.get(field))

if value:
    print(value)
PY
}

get_build_meta_value() {
    local edition="${1:-}"
    local field="${2:-}"
    sanitize_value "$(build_meta_lookup "$edition" "$field" 2>/dev/null || true)"
}

compose_version_from_keys() {
    local version_key="${1:-}"
    local build_key="${2:-}"

    compose_version_with_build \
        "$(get_key "$version_key" "N/A")" \
        "$(get_key "$build_key" "N/A")"
}

# AN ISO EDITION THIS MACHINE DOES NOT CARRY HAS NO LOCAL VERSION (2026-09-26).
#
# build-meta.json carries a figure for all three tracks, but an ISO build stamps only its OWN
# track (`iso_stamped_track`). The other ISO edition keeps whatever was frozen into the binary
# pack, which is older every time the other edition is rebuilt. On the <lab-host> stable
# desktop image: the panel showed Terminal local <lab-host> against remote <lab-host> and lit the
# update dot, on a freshly built image, for an edition the machine does not even have. The
# frozen 19 came from `pack_date` 2026-09-25T16:12:46Z, since when terminal went 19 -> 20 -> 21
# -> 22.
#
# Reporting N/A is the honest answer AND fixes the dot for free: version-check.sh already maps
# an N/A on either side to status "N/A", which renders the neutral colour instead of the update
# colour. binary_pack is always applicable, because those binaries are installed on every edition.
# THE MARKER HAS THREE STATES AND `or ""` COLLAPSED TWO OF THEM (2026-09-26).
#
#   a track name  this image IS that ISO edition    -> only that edition is applicable
#   empty string  the binary pack on no Kodachi ISO -> NEITHER ISO edition is applicable
#   key absent    a build-meta.json older than it   -> unknown, keep showing it
#
# pack-kodachi.sh writes the empty form and the ISO hook overwrites it with its track, so a
# binary-pack-only install (the pack on plain Debian, no Kodachi ISO) is now distinguishable
# from an install too old to say. It used to read as "unknown" and got both ISO editions
# compared against the server, dot and all, on a machine carrying neither.
edition_applicable() {
    local want="${1:-}" meta_file="" track=""
    case "$want" in binary_pack|binary) return 0 ;; esac
    # build_meta_lookup() only reads editions[<edition>][<field>], so it cannot fetch a
    # top-level key. Read iso_stamped_track directly from the same resolved file.
    meta_file="$(resolve_build_meta_file 2>/dev/null)" || return 0
    # ABSENT prints the sentinel __ABSENT__, PRESENT-AND-EMPTY prints an empty line. An
    # unreadable or unparseable file exits non-zero, which the rc check separates from
    # both: a broken file must never be read as "no ISO edition on this machine".
    track="$(python3 - "$meta_file" 2>/dev/null <<'PY'
import json, sys
from pathlib import Path
data = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
print("__ABSENT__" if "iso_stamped_track" not in data else (data.get("iso_stamped_track") or "").strip())
PY
    )" || return 0
    case "$track" in
        __ABSENT__) return 0 ;;                 # unknown, keep the old behaviour
        "")         return 1 ;;                 # binary pack only: no ISO edition here
        *)          [ "$track" = "$want" ] ;;
    esac
}

# A CARRIED ISO EDITION WHOSE BUILD IS UNKNOWN PRINTS "unknown", NOT A NUMBER (2026-10-04).
#
# An apt upgrade used to replace build-meta.json (kodachi-assets payload) and erase the ISO's
# stamp; the kodachi-assets postinst now re-applies it from /etc/kodachi/iso-edition.json.
# On an install an earlier upgrade already stripped, the postinst repairs the EDITION but the
# ISO build number may be gone for good, so it marks editions.<track>.build_unknown = true and
# withdraws the pack's frozen counter. Every fallback below that marker would print a number
# that is not this machine's ISO build (the pack's counter, or the binary version), so the
# honest answer is "unknown"; version-check.sh reads it as "update available".
edition_build_unknown() {
    local want="${1:-}" flag=""
    case "$want" in terminal|desktop) ;; *) return 1 ;; esac
    flag="$(get_build_meta_value "$want" "build_unknown")"
    case "${flag,,}" in true|1|yes) return 0 ;; esac
    return 1
}

# ONE stat and ONE jq for every key above, in this shell (conky_gateway_prefetch), when the
# snapshot is fresh: each key holds its value, or the miss sentinel where the fresh snapshot
# lacks it, exactly the table the conky_gateway_get_many batch built (that batch fell back
# key by key on any doubt, and get_key does the same here when the prefetch does not run).
if [[ -n "${BIN:-}" ]] \
    && declare -F conky_gateway_prefetch >/dev/null 2>&1 \
    && conky_gateway_prefetch "${SM_PREFETCH_KEYS[@]}" 2>/dev/null \
    && (( CONKY_GW_PREFETCH_FRESH == 1 )); then
    for _sm_k in "${SM_PREFETCH_KEYS[@]}"; do
        if [[ -n "${CONKY_GW_PREFETCH[$_sm_k]+x}" ]]; then
            SM_PREFETCH["$_sm_k"]="${CONKY_GW_PREFETCH[$_sm_k]}"
        else
            SM_PREFETCH["$_sm_k"]="$SM_PREFETCH_MISS"
        fi
    done
fi

case "$FIELD" in
    files|timezone|resolution|boot|mode|hostname|kernel)
        get_key "system-meta.$FIELD" "N/A"
        ;;
    # Clock sync (On/Off/On*/Off*/?). Tor will not build circuits on a skewed
    # clock, so a privacy HUD should say whether the clock is trusted. A trailing
    # "*" is a reading carried from the previous cycle (detection phase tripped,
    # at most two cycles, then "?"). Added 2026-09-05.
    ntp)
        get_key "system-meta.ntp" "?"
        ;;
    ntp-conky)
        case "$(get_key "system-meta.ntp" "?")" in
            On)     printf '%s\n' '${color1}On' ;;
            Off)    printf '%s\n' '${color6}Off' ;;
            "On*")  printf '%s\n' '${color1}On${color6}*' ;;
            "Off*") printf '%s\n' '${color6}Off*' ;;
            *)      printf '%s\n' '${color3}?' ;;
        esac
        ;;
    # "CURRENT" IS LOCAL ONLY: the last fallbacks of each *_cur block were the ONLINE
    # version (with the local build number), so with every local source missing version-check.sh compared the online
    # record with itself and called the machine current. No local source now prints N/A, which reads as unknown.
    binary_cur)
        first_non_na \
            "$(get_build_meta_value "binary_pack" "nightly_version")" \
            "$(compose_version_from_keys "system-meta.binary-cur" "system-meta.binary-nb")" \
            "$(compose_version_from_keys "data.versions.binary.cur" "data.versions.binary.nb")" \
            "$(get_build_meta_value "binary_pack" "version")" \
            "$(get_key "system-meta.binary-cur" "N/A")" \
            "$(get_key "data.versions.binary.cur" "N/A")" \
            "$(get_key "data.health.binary_version" "N/A")"
        ;;
    # THE "LATEST" COLUMN PAIRS THE ONLINE VERSION WITH THE ONLINE BUILD NUMBER. These
    # fallbacks paired it with the LOCAL build-meta number (data.versions.<x>.nb), so whenever the online nightly
    # was not in the snapshot the panel advertised a build that does not exist (a desktop live session under load:
    # "latest" terminal <lab-host> from the pack's lockstep editions, while the server served <lab-host>) or called
    # an out-of-date machine current. No online number now means the version alone, never a local number.
    binary_on)
        first_non_na \
            "$(compose_version_with_build "$(get_key "data.online_info.releases.binary_pack.nightly_version" "N/A")" "")" \
            "$(compose_version_from_keys "data.versions.binary.on" "data.versions.binary.online.build_number")" \
            "$(get_key "system-meta.binary-on" "N/A")" \
            "$(get_key "data.versions.binary.on" "N/A")"
        ;;
    binary_nb)
        first_non_na \
            "$(get_build_meta_value "binary_pack" "build_number")" \
            "$(get_key "system-meta.binary-nb" "N/A")" \
            "$(get_key "data.versions.binary.nb" "N/A")"
        ;;
    terminal_cur)
        edition_applicable "terminal" || { echo "N/A"; exit 0; }
        edition_build_unknown "terminal" && { echo "unknown"; exit 0; }
        first_non_na \
            "$(get_build_meta_value "terminal" "nightly_version")" \
            "$(compose_version_from_keys "system-meta.terminal-cur" "system-meta.terminal-nb")" \
            "$(compose_version_from_keys "data.versions.terminal.cur" "data.versions.terminal.nb")" \
            "$(get_build_meta_value "terminal" "version")" \
            "$(get_key "system-meta.terminal-cur" "N/A")" \
            "$(get_key "data.versions.terminal.cur" "N/A")" \
            "$(get_key "data.health.binary_version" "N/A")"
        ;;
    terminal_on)
        first_non_na \
            "$(compose_version_with_build "$(get_key "data.online_info.releases.terminal.nightly_version" "N/A")" "")" \
            "$(compose_version_from_keys "data.versions.terminal.on" "data.versions.terminal.online.build_number")" \
            "$(get_key "system-meta.terminal-on" "N/A")" \
            "$(get_key "data.versions.terminal.on" "N/A")"
        ;;
    terminal_nb)
        edition_build_unknown "terminal" && { echo "unknown"; exit 0; }
        first_non_na \
            "$(get_build_meta_value "terminal" "build_number")" \
            "$(get_key "system-meta.terminal-nb" "N/A")" \
            "$(get_key "data.versions.terminal.nb" "N/A")"
        ;;
    desktop_cur)
        edition_applicable "desktop" || { echo "N/A"; exit 0; }
        edition_build_unknown "desktop" && { echo "unknown"; exit 0; }
        first_non_na \
            "$(get_build_meta_value "desktop" "nightly_version")" \
            "$(compose_version_from_keys "system-meta.desktop-cur" "system-meta.desktop-nb")" \
            "$(compose_version_from_keys "data.versions.desktop.cur" "data.versions.desktop.nb")" \
            "$(get_build_meta_value "desktop" "version")" \
            "$(get_key "system-meta.desktop-cur" "N/A")" \
            "$(get_key "data.versions.desktop.cur" "N/A")" \
            "$(get_key "data.health.binary_version" "N/A")"
        ;;
    desktop_on)
        first_non_na \
            "$(compose_version_with_build "$(get_key "data.online_info.releases.desktop.nightly_version" "N/A")" "")" \
            "$(compose_version_from_keys "data.versions.desktop.on" "data.versions.desktop.online.build_number")" \
            "$(get_key "system-meta.desktop-on" "N/A")" \
            "$(get_key "data.versions.desktop.on" "N/A")"
        ;;
    desktop_nb)
        edition_build_unknown "desktop" && { echo "unknown"; exit 0; }
        first_non_na \
            "$(get_build_meta_value "desktop" "build_number")" \
            "$(get_key "system-meta.desktop-nb" "N/A")" \
            "$(get_key "data.versions.desktop.nb" "N/A")"
        ;;
    binary_applicable|terminal_applicable|desktop_applicable)
        # Exposed so version-check.sh can tell "this machine does not carry that edition"
        # apart from "I could not determine the version". Both print N/A, but only the
        # second should make an aggregate status unknown.
        case "$FIELD" in
            binary_applicable)   edition_applicable "binary_pack" && echo yes || echo no ;;
            terminal_applicable) edition_applicable "terminal"    && echo yes || echo no ;;
            desktop_applicable)  edition_applicable "desktop"     && echo yes || echo no ;;
        esac
        ;;
    *)
        echo "N/A"
        ;;
esac
