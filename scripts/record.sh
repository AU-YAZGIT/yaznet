#!/usr/bin/env bash
# record.sh - the one record format every check, renderer and export uses.
#
# A record is ONE line of 10 fields joined by the ASCII unit separator (0x1f):
#
#   status category name type target critical detail reason hint elapsed_ms
#
# Why 0x1f and not tab: `read` treats tab as whitespace and collapses empty
# fields; 0x1f is not whitespace, so empty fields survive. Fields are cleaned
# of control characters on the way in, so a record is always exactly one line.
#
# API
#   record_emit STATUS CATEGORY NAME TYPE TARGET CRITICAL DETAIL REASON HINT MS
#                         prints one record line on stdout
#   record_parse "$rec"   sets REC_STATUS REC_CATEGORY REC_NAME REC_TYPE
#                         REC_TARGET REC_CRITICAL REC_DETAIL REC_REASON
#                         REC_HINT REC_ELAPSED
#   record_to_json "$rec" prints one JSON object (JSON-lines friendly)
#   rec_now_ms            sets REPLY to epoch milliseconds
#
# Policies enforced here, so checks stay simple:
#   - STATUS must be PASS|WARN|FAIL|SKIP (anything else becomes FAIL)
#   - hint is dropped on PASS and SKIP (it is only a workaround for problems)
#   - critical is normalised to yes|no, elapsed to an integer
#
# Direct use:  bash scripts/record.sh --selftest

if [[ -n ${_YAZNET_RECORD_LOADED:-} ]]; then return 0; fi
_YAZNET_RECORD_LOADED=1

REC_SEP=$'\x1f'

# Failure taxonomy (architecture 6.4) plus two additions marked (+).
declare -gA REC_REASON_TEXT=(
  [DNS_NXDOMAIN]="The name could not be found. It may not exist, or this network may filter DNS."
  [DNS_TIMEOUT]="The DNS resolver did not answer in time."
  [TCP_TIMEOUT]="Packets are being silently dropped, which usually means a firewall."
  [TCP_REFUSED]="The port was actively closed (firewall reject, or nothing is listening)."
  [TCP_ERROR]="The connection failed for another reason (see detail)."
  [TLS_INTERCEPT]="The certificate issuer is unexpected, which suggests a proxy or inspection."
  [HTTP_4XX]="The server answered with a client error. Not a network block by itself."
  [HTTP_5XX]="The server answered with a server error. Not a network block by itself."
  [BANNER_MISSING]="The port opened but the connection was dropped before the server spoke."
  [UDP_NO_REPLY]="No UDP reply in time: UDP may be filtered, or nothing is listening."
  [SLOW]="It works, but below the speed threshold (throttling or congestion)."
  [TOOL_MISSING]="A tool this check needs is not installed, so it was not run."
  [CONFIG_ERROR]="This target line could not be used (unknown type or bad target)."
)

# Current time in epoch milliseconds, result in REPLY (no subshell).
rec_now_ms() {
  if [[ -n ${EPOCHREALTIME:-} ]]; then
    local t=${EPOCHREALTIME/[.,]/}   # some locales use a comma
    REPLY=$((10#$t / 1000))
  else
    REPLY=$(date +%s%3N)
  fi
}

_rec_jstr() {   # JSON-escape $1 into REPLY, with quotes
  local s=$1 bs='\'
  s=${s//"$bs"/"$bs$bs"}
  s=${s//'"'/"$bs\""}
  REPLY="\"$s\""
}

record_emit() {
  local status=${1^^} category=$2 name=$3 type=$4 target=$5 crit=${6,,}
  local detail=$7 reason=$8 hint=$9 ms=${10:-0}

  case $status in
    PASS|WARN|FAIL|SKIP) ;;
    *) detail="internal error: bad status '$1' ($detail)"; status=FAIL; reason="" ;;
  esac
  [[ $crit == yes ]] || crit=no
  [[ $ms =~ ^[0-9]+$ ]] || ms=0
  [[ $status == PASS || $status == SKIP ]] && hint=""

  # Control characters (tab, newline, 0x1f, ...) become spaces.
  category=${category//[[:cntrl:]]/ }
  name=${name//[[:cntrl:]]/ }
  type=${type//[[:cntrl:]]/ }
  target=${target//[[:cntrl:]]/ }
  detail=${detail//[[:cntrl:]]/ }
  reason=${reason//[[:cntrl:]]/ }
  hint=${hint//[[:cntrl:]]/ }

  local S=$REC_SEP
  printf '%s\n' "$status$S$category$S$name$S$type$S$target$S$crit$S$detail$S$reason$S$hint$S$ms"
}

record_parse() {
  IFS=$REC_SEP read -r REC_STATUS REC_CATEGORY REC_NAME REC_TYPE REC_TARGET \
    REC_CRITICAL REC_DETAIL REC_REASON REC_HINT REC_ELAPSED <<<"$1"
}

record_to_json() {
  record_parse "$1"
  local crit=false el=$REC_ELAPSED out
  [[ $REC_CRITICAL == yes ]] && crit=true
  [[ $el =~ ^[0-9]+$ ]] || el=0
  _rec_jstr "$REC_STATUS";   out="{\"status\":$REPLY"
  _rec_jstr "$REC_CATEGORY"; out+=",\"category\":$REPLY"
  _rec_jstr "$REC_NAME";     out+=",\"name\":$REPLY"
  _rec_jstr "$REC_TYPE";     out+=",\"type\":$REPLY"
  _rec_jstr "$REC_TARGET";   out+=",\"target\":$REPLY"
  out+=",\"critical\":$crit"
  _rec_jstr "$REC_DETAIL";   out+=",\"detail\":$REPLY"
  _rec_jstr "$REC_REASON";   out+=",\"reason\":$REPLY"
  _rec_jstr "$REC_HINT";     out+=",\"hint\":$REPLY"
  out+=",\"elapsed_ms\":$el}"
  printf '%s\n' "$out"
}

# ---------------------------------------------------------------- selftest

_rec_selftest() {
  local fails=0 rec expected got

  _t() {  # _t DESCRIPTION ACTUAL EXPECTED
    if [[ $2 == "$3" ]]; then
      echo "PASS  $1"
    else
      echo "FAIL  $1  (got [$2], want [$3])"
      fails=$((fails + 1))
    fi
  }

  rec=$(record_emit PASS git "GitHub" http http://x yes "HTTP 200" "" "ignored hint" 41)
  record_parse "$rec"
  _t "round trip: status"            "$REC_STATUS"  "PASS"
  _t "round trip: detail"            "$REC_DETAIL"  "HTTP 200"
  _t "round trip: elapsed"           "$REC_ELAPSED" "41"
  _t "hint dropped on PASS"          "$REC_HINT"    ""

  rec=$(record_emit FAIL apt "m" http u no "" TCP_TIMEOUT "" 7)
  record_parse "$rec"
  _t "empty detail kept (no shift)"  "$REC_DETAIL"  ""
  _t "reason stays in its field"     "$REC_REASON"  "TCP_TIMEOUT"
  _t "empty hint kept"               "$REC_HINT"    ""
  _t "elapsed after empty fields"    "$REC_ELAPSED" "7"

  rec=$(record_emit FAIL git "n" ssh h:22 yes "d" TCP_TIMEOUT "Use 443" 5)
  record_parse "$rec"
  _t "hint kept on FAIL"             "$REC_HINT"    "Use 443"

  rec=$(record_emit FAIL git $'A\tB\nC\x1fD' tcp h:1 no "d" "" "" 1)
  record_parse "$rec"
  _t "control chars become spaces"   "$REC_NAME"    "A B C D"
  _t "record is a single line"       "$([[ $rec == *$'\n'* ]] && echo multi || echo one)" "one"

  rec=$(record_emit BOGUS git n tcp h:1 maybe "d" "" "" abc)
  record_parse "$rec"
  _t "bad status becomes FAIL"       "$REC_STATUS"   "FAIL"
  _t "bad critical becomes no"       "$REC_CRITICAL" "no"
  _t "bad elapsed becomes 0"         "$REC_ELAPSED"  "0"

  rec=$(record_emit PASS git 'A "q" B' http http://x yes 'd\e' '' '' 12)
  expected='{"status":"PASS","category":"git","name":"A \"q\" B","type":"http","target":"http://x","critical":true,"detail":"d\\e","reason":"","hint":"","elapsed_ms":12}'
  got=$(record_to_json "$rec")
  _t "JSON escaping and layout"      "$got" "$expected"

  rec_now_ms; local a=$REPLY; sleep 0.2; rec_now_ms; local b=$REPLY
  _t "rec_now_ms advances (150-1000 ms for a 200 ms sleep)" \
    "$(( (b - a) >= 150 && (b - a) < 1000 ? 1 : 0 ))" "1"

  echo
  if ((fails == 0)); then echo "selftest: all passed"; return 0; fi
  echo "selftest: $fails failed"; return 1
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  case "${1:-}" in
    --selftest) _rec_selftest; exit $? ;;
    *) sed -n '2,24p' "${BASH_SOURCE[0]}"; exit 0 ;;
  esac
fi