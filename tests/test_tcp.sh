#!/usr/bin/env bash
# tests/test_tcp.sh - exercises check_tcp against local fake servers.
#
#   bash tests/test_tcp.sh
#
# Needs python3 for the local listener (open/closed cases are skipped without
# it). The "silent drop" and "NXDOMAIN" cases depend on your network, so they
# accept the realistic alternatives and print what they actually got.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/checks/tcp.sh
source "$ROOT/scripts/checks/tcp.sh"

export YAZNET_TIMEOUT=2
fails=0
LPID=""
PORTFILE=""
trap 'kill "$LPID" 2>/dev/null; rm -f "$PORTFILE"' EXIT

# expect DESCRIPTION TARGET WANT_STATUS WANT_REASON_REGEX [MAX_SECONDS]
expect() {
  local desc=$1 target=$2 want_status=$3 want_reason=$4 max=${5:-10}
  local rec lines t0=$SECONDS took
  rec=$(check_tcp test "$desc" "$target" yes "a hint")
  took=$((SECONDS - t0))
  lines=$(printf '%s\n' "$rec" | wc -l)
  record_parse "$rec"
  if [[ $lines -eq 1 && $REC_STATUS == "$want_status" && $REC_REASON =~ $want_reason && $took -le $max ]]; then
    printf 'PASS  %-34s -> %s %s (%ss) %s\n' "$desc" "$REC_STATUS" "$REC_REASON" "$took" "$REC_DETAIL"
  else
    printf 'FAIL  %-34s -> got %s/%s lines=%s took=%ss detail=[%s]; want %s/%s within %ss\n' \
      "$desc" "$REC_STATUS" "$REC_REASON" "$lines" "$took" "$REC_DETAIL" \
      "$want_status" "$want_reason" "$max"
    fails=$((fails + 1))
  fi
}

start_listener() {
  PORTFILE=$(mktemp)
  python3 -c '
import socket, time
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(5)
print(s.getsockname()[1], flush=True)
time.sleep(60)
' >"$PORTFILE" &
  LPID=$!
  disown "$LPID" 2>/dev/null
  LPORT=""
  local _
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    LPORT=$(cat "$PORTFILE" 2>/dev/null)
    [[ -n $LPORT ]] && break
    sleep 0.2
  done
}

echo "== local fake server =="
if command -v python3 >/dev/null 2>&1; then
  start_listener
  if [[ -z $LPORT ]]; then
    echo "FAIL  could not start the python listener"
    fails=$((fails + 1))
  else
    expect "open port"   "127.0.0.1:$LPORT" PASS '^$'
    kill "$LPID" 2>/dev/null
    sleep 0.5
    expect "closed port" "127.0.0.1:$LPORT" FAIL '^TCP_REFUSED$'
  fi
else
  echo "SKIP  python3 not installed: open/closed port cases not run"
fi

echo
echo "== config errors =="
expect "no port in target"      "justahost"      SKIP '^CONFIG_ERROR$'
expect "port out of range"      "127.0.0.1:99999" SKIP '^CONFIG_ERROR$'
expect "port zero"              "127.0.0.1:0"    SKIP '^CONFIG_ERROR$'

echo
echo "== network dependent (informational, accepts realistic alternatives) =="
# TEST-NET-1 (RFC 5737) is never routed. With a default route the packets
# vanish (TCP_TIMEOUT); with no route you get an immediate error (TCP_ERROR).
# Either way it must return within the timeout plus a small margin.
expect "silent drop (192.0.2.1)" "192.0.2.1:81" FAIL '^(TCP_TIMEOUT|TCP_ERROR)$' 6
# .invalid never exists. A resolver that hijacks NXDOMAIN would make this fail.
expect "NXDOMAIN (.invalid name)" "nonexistent.invalid:80" FAIL '^DNS_(NXDOMAIN|TIMEOUT)$' 8

echo
if ((fails == 0)); then echo "test_tcp: all passed"; exit 0; fi
echo "test_tcp: $fails failed"
exit 1
