#!/usr/bin/env bash
# output.sh - terminal renderer (JSON and export come later).
#
# API
#   out_init [auto|always|never]   decide colour (auto = TTY and no NO_COLOR)
#   out_title TEXT                 banner line
#   out_kv KEY VALUE               aligned "key  value" line (environment block)
#   out_section CATEGORY           category heading (out_record does this itself)
#   out_record "$rec"              one check line, plus reason/hint on problems
#   out_totals PASS WARN FAIL SKIP summary line
#
# Settings (set after sourcing, before rendering):
#   OUT_QUIET=1     only print records that are not PASS
#   OUT_VERBOSE=1   also print each record's target
#
# Direct use:  bash scripts/output.sh --demo [--color|--no-color] [--quiet] [--verbose]

_O_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=record.sh
source "$_O_DIR/record.sh"

OUT_COLOR=0
OUT_QUIET=0
OUT_VERBOSE=0
OUT_LAST_CAT=""
C_RESET="" C_BOLD="" C_DIM="" C_PASS="" C_WARN="" C_FAIL="" C_SKIP=""

declare -gA OUT_LABELS=([apt]=APT)

out_init() {
  local mode=${1:-auto}
  OUT_COLOR=0
  case $mode in
    always) OUT_COLOR=1 ;;
    never)  ;;
    *) if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-} != dumb ]]; then OUT_COLOR=1; fi ;;
  esac
  if ((OUT_COLOR)); then
    C_RESET=$'\e[0m'; C_BOLD=$'\e[1m'; C_DIM=$'\e[2m'
    C_PASS=$'\e[32m'; C_WARN=$'\e[33m'; C_FAIL=$'\e[31m'; C_SKIP=$'\e[90m'
  else
    C_RESET="" C_BOLD="" C_DIM="" C_PASS="" C_WARN="" C_FAIL="" C_SKIP=""
  fi
  OUT_LAST_CAT=""
}

out_title() { printf '%s%s%s\n' "$C_BOLD" "$1" "$C_RESET"; }

out_kv() { printf '  %-14s %s\n' "$1" "$2"; }

out_section() {
  local label=${OUT_LABELS[$1]:-${1^}}
  printf '\n%s%s%s\n' "$C_BOLD" "$label" "$C_RESET"
  OUT_LAST_CAT=$1
}

out_record() {
  record_parse "$1"

  if ((OUT_QUIET)) && [[ $REC_STATUS == PASS ]]; then return 0; fi
  if [[ $REC_CATEGORY != "$OUT_LAST_CAT" ]]; then out_section "$REC_CATEGORY"; fi

  local color ms
  case $REC_STATUS in
    PASS) color=$C_PASS ;;
    WARN) color=$C_WARN ;;
    FAIL) color=$C_FAIL ;;
    *)    color=$C_SKIP ;;
  esac
  if [[ $REC_STATUS == SKIP ]]; then
    printf -v ms '%8s' ''
  else
    printf -v ms '%5d ms' "$REC_ELAPSED"
  fi

  printf '  %s%-4s%s  %-24s %s  %s\n' \
    "$color" "$REC_STATUS" "$C_RESET" "$REC_NAME" "$ms" "$REC_DETAIL"

  if ((OUT_VERBOSE)); then
    printf '        %starget: %s%s\n' "$C_DIM" "$REC_TARGET" "$C_RESET"
  fi

  if [[ $REC_STATUS != PASS && -n $REC_REASON ]]; then
    local crit=""
    [[ $REC_CRITICAL == yes ]] && crit=" ${color}(critical)${C_RESET}${C_DIM}"
    printf '        %s%s%s: %s%s\n' "$C_DIM" "$REC_REASON" "$crit" \
      "${REC_REASON_TEXT[$REC_REASON]:-}" "$C_RESET"
  fi
  if [[ $REC_STATUS != PASS && -n $REC_HINT ]]; then
    printf '        -> %s\n' "$REC_HINT"
  fi
}

out_totals() {
  printf '\n%sSummary:%s %s passed, %s warnings, %s failed, %s skipped\n' \
    "$C_BOLD" "$C_RESET" "${1:-0}" "${2:-0}" "${3:-0}" "${4:-0}"
}

# ---------------------------------------------------------------- demo

_out_demo() {
  local -a recs=()
  recs+=("$(record_emit PASS git 'GitHub HTTPS' http https://github.com/ yes 'HTTP 200, issuer Sectigo' '' '' 118)")
  recs+=("$(record_emit FAIL git 'GitHub SSH' ssh github.com:22 yes 'no response within 5s' TCP_TIMEOUT 'Use ssh.github.com:443' 5003)")
  recs+=("$(record_emit PASS git 'GitHub SSH (443)' ssh ssh.github.com:443 no 'banner SSH-2.0-babeld' '' '' 142)")
  recs+=("$(record_emit FAIL apt 'Ubuntu mirror 80' http http://archive.ubuntu.com/ yes 'connection refused' TCP_REFUSED 'Try an HTTPS mirror' 31)")
  recs+=("$(record_emit WARN apt 'Ubuntu mirror 443' http https://archive.ubuntu.com/ no 'HTTP 200 but slow' SLOW '' 4210)")
  recs+=("$(record_emit SKIP cordatus 'Model download' throughput URL_TBD yes 'URL not configured yet' CONFIG_ERROR '' 0)")

  local p=0 w=0 f=0 s=0 r
  out_title "yaznet demo (fake data)"
  out_kv "OS" "Ubuntu 24.04 (WSL2)"
  out_kv "DNS" "10.255.255.254"
  for r in "${recs[@]}"; do
    out_record "$r"
    record_parse "$r"
    case $REC_STATUS in PASS) ((p++)) ;; WARN) ((w++)) ;; FAIL) ((f++)) ;; SKIP) ((s++)) ;; esac
  done
  out_totals "$p" "$w" "$f" "$s"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  mode=auto
  for a in "$@"; do
    case $a in
      --color)    mode=always ;;
      --no-color) mode=never ;;
      --quiet)    OUT_QUIET=1 ;;
      --verbose)  OUT_VERBOSE=1 ;;
      --demo)     ;;
      *) echo "usage: bash scripts/output.sh --demo [--color|--no-color] [--quiet] [--verbose]" >&2; exit 2 ;;
    esac
  done
  out_init "$mode"
  _out_demo
fi
