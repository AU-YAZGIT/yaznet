#!/usr/bin/env bash
# tests/field_stun.sh - manual STUN probe for a real network. Not a unit test.
#
#   bash tests/field_stun.sh LABEL      e.g. home, campus-day, hotspot
#
# Probes the stun target from config/targets.conf and a public control server,
# 5 rounds each, then does a full yaznet run. Everything is shown on screen and
# saved to results/field-LABEL-<time>.txt.
#
# The control server lives only here: yaznet itself probes listed targets only.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
CONTROL="stun.cloudflare.com:3478"
ROUNDS=5

label=${1:-}
if [[ ! $label =~ ^[A-Za-z0-9._-]+$ ]]; then
  echo "usage: bash tests/field_stun.sh LABEL   (e.g. home, campus-day, hotspot)" >&2
  exit 2
fi

# shellcheck source=../scripts/checks/stun.sh
source "$ROOT/scripts/checks/stun.sh"
# shellcheck source=../scripts/targets.sh
source "$ROOT/scripts/targets.sh"

targets_load "$ROOT/config/targets.conf" || exit 2
server=""
for i in "${!T_TYPE[@]}"; do
  if [[ ${T_TYPE[i]} == stun ]]; then server=${T_TARGET[i]}; break; fi
done
if [[ -z $server ]]; then
  echo "field_stun: no stun target in config/targets.conf" >&2
  exit 2
fi

probe() {   # TITLE TARGET
  local n rec ok=0
  echo
  echo "== $1: $2 =="
  for ((n = 1; n <= ROUNDS; n++)); do
    rec=$(check_stun field "$1" "$2" no "")
    record_parse "$rec"
    printf '  %d  %-4s %-13s %5s ms  %s\n' "$n" "$REC_STATUS" "$REC_REASON" "$REC_ELAPSED" "$REC_DETAIL"
    [[ $REC_STATUS == PASS ]] && ok=$((ok + 1))
  done
  echo "  replies: $ok of $ROUNDS"
}

mkdir -p "$ROOT/results"
log="$ROOT/results/field-$label-$(date +%Y%m%d-%H%M%S).txt"

{
  echo "yaznet STUN field probe"
  echo "label: $label"
  echo "time:  $(date '+%Y-%m-%d %H:%M %Z (%a)')"
  probe "our server" "$server"
  probe "control" "$CONTROL"
  echo
  echo "== full run =="
  bash "$ROOT/run.sh" --no-color --targets "$ROOT/config/targets.conf"
} 2>&1 | tee "$log"

echo
echo "Saved: $log"
