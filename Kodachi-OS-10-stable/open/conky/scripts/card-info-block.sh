#!/bin/bash

# card-info-block.sh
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
CARD_SCRIPT="$SCRIPT_DIR/card-info.sh"

# No output means no visual gap in conky when card data is unavailable.
if [[ ! -x "$CARD_SCRIPT" ]]; then
    exit 0
fi

# Ask card-info.sh for the WHOLE block with literal values, from one
# process. The heredoc below printed nine ${exec card-info.sh <field>} objects, and an
# ${exec} re-runs on every panel update (20 s), so this block alone started card-info.sh
# 27 times a minute. `block` prints the same rows from the same per-field rules, or
# nothing with status 0 when there is no card. Anything else (an older card-info.sh
# without the mode, a failure) falls through to the original path unchanged.
_block_out="$("$CARD_SCRIPT" block 2>/dev/null)"
_block_rc=$?
if (( _block_rc == 0 )); then
    case "$_block_out" in
        '')
            exit 0
            ;;
        '${goto 5}${font Liberation Sans Narrow:size=10:bold}${color3}VPS CARD INFO '*)
            printf '%s\n' "$_block_out"
            exit 0
            ;;
    esac
fi

if [[ "$("$CARD_SCRIPT" available 2>/dev/null)" != "Yes" ]]; then
    exit 0
fi

cat <<'EOF'
${goto 5}${font Liberation Sans Narrow:size=10:bold}${color3}VPS CARD INFO ${color5}${stippled_hr}${font}
${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}IPv4: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh ipv4}${alignr}${color3}Country: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh vpscountry}
${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}IPv6: ${color1}${alignr}${exec ~/.config/kodachi/conky/scripts/card-info.sh ipv6}
${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}Type: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh type}${alignr}${color3}Host: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh hostname}
${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}Load: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh load}${alignr}${color3}Mem: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh memory} MB
${voffset 6}${goto 5}${font Liberation Sans Narrow:size=10}${color3}Uptime: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh uptime}${alignr}${color3}Services: ${color1}${exec ~/.config/kodachi/conky/scripts/card-info.sh services}
${color5}${stippled_hr}${font}
EOF
