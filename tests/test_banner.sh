#!/usr/bin/env bash
# test_banner.sh - when the banner shows, what it contains, colour and width.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/banner.sh
source "$ROOT/scripts/banner.sh"

FAILS=0
ok()  { echo "PASS  $1"; }
bad() { echo "FAIL  $1"; FAILS=$((FAILS + 1)); }

export YAZNET_COLS=100
ESC=$'\e'

out_init never
got=$(YAZNET_BANNER=auto out_banner "v1"); rc=$?
if [[ $rc -eq 1 && -z $got ]]; then ok "auto, not a terminal: nothing printed, returns 1"
else bad "auto, not a terminal (rc=$rc, ${#got} bytes)"; fi

got=$(YAZNET_BANNER=never out_banner "v1"); rc=$?
if [[ $rc -eq 1 && -z $got ]]; then ok "never: nothing printed, returns 1"
else bad "never (rc=$rc, ${#got} bytes)"; fi

got=$(YAZNET_BANNER=always out_banner "v1.2.3"); rc=$?
[[ $rc -eq 0 ]] && ok "always: returns 0" || bad "always: returns 0 (got $rc)"
[[ $got == *"yaznet v1.2.3"* ]] && ok "shows the name and label" || bad "shows the name and label"
[[ $got == *"Can I work on this network?"* ]] && ok "shows the tagline" || bad "shows the tagline"
[[ $got != *"$ESC"* ]] && ok "no colour: no escape codes" || bad "no colour: no escape codes"

wide=0
while IFS= read -r line; do ((${#line} > 80)) && wide=$((wide + 1)); done <<<"$got"
[[ $wide -eq 0 ]] && ok "no line is wider than 80 columns" || bad "$wide line(s) wider than 80 columns"

out_init always
got=$(TERM=xterm-256color YAZNET_BANNER=always out_banner "v1")
[[ $got == *"38;5;51m"* && $got == *"38;5;171m"* ]] && ok "256-colour terminal: gradient" || bad "256-colour terminal: gradient"

got=$(TERM=xterm COLORTERM='' YAZNET_BANNER=always out_banner "v1")
[[ $got == *"${ESC}[1;36m"* && $got != *"38;5;"* ]] && ok "basic terminal: plain cyan" || bad "basic terminal: plain cyan"

out_init never
got=$(YAZNET_COLS=40 YAZNET_BANNER=always out_banner "v1"); rc=$?
if [[ $rc -eq 1 && -z $got ]]; then ok "narrow terminal: nothing printed, returns 1"
else bad "narrow terminal (rc=$rc, ${#got} bytes)"; fi

echo
if ((FAILS == 0)); then echo "test_banner: all passed"; exit 0; fi
echo "test_banner: $FAILS failed"
exit 1
