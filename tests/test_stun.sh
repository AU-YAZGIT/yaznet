#!/usr/bin/env bash
# tests/test_stun.sh - exercises check_stun against local fake UDP servers.
#
#   bash tests/test_stun.sh
#
# Needs python3 for the fake servers. The behaviour cases run twice: with the
# bash (/dev/udp) method and with the python3 fallback. The fake servers only
# answer a well-formed 20-byte Binding Request, so a request that gets split or
# mangled on the way out shows up as a failure. The NXDOMAIN case depends on
# your resolver.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/checks/stun.sh
source "$ROOT/scripts/checks/stun.sh"

export YAZNET_TIMEOUT=2
unset YAZNET_STUN_METHOD
fails=0
PIDS=()
TMP=$(mktemp -d)
# shellcheck disable=SC2154
trap 'for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "$TMP"' EXIT

# expect DESCRIPTION TARGET WANT_STATUS WANT_REASON_REGEX WANT_TEXT_REGEX [MAX_SECONDS]
# WANT_TEXT_REGEX is always present; "" means "do not check the detail text".
expect() {
  local desc=$1 target=$2 want_status=$3 want_reason=$4 want_text=$5 max=${6:-10}
  local rec lines t0=$SECONDS took text_ok=1
  rec=$(check_stun test "$desc" "$target" yes "a hint")
  took=$((SECONDS - t0))
  lines=$(printf '%s\n' "$rec" | wc -l)
  record_parse "$rec"
  [[ -z $want_text || $REC_DETAIL =~ $want_text ]] || text_ok=0
  if [[ $lines -eq 1 && $REC_STATUS == "$want_status" && $REC_REASON =~ $want_reason \
        && $text_ok -eq 1 && $took -le $max ]]; then
    printf 'PASS  %-34s -> %s %s (%ss) %s\n' "$desc" "$REC_STATUS" "$REC_REASON" "$took" "$REC_DETAIL"
  else
    printf 'FAIL  %-34s -> got %s/%s lines=%s took=%ss detail=[%s]\n' \
      "$desc" "$REC_STATUS" "$REC_REASON" "$lines" "$took" "$REC_DETAIL"
    printf '      want %s/%s text=[%s] within %ss\n' "$want_status" "$want_reason" "$want_text" "$max"
    fails=$((fails + 1))
  fi
}

cat >"$TMP/fake.py" <<'PY'
import socket, sys

mode = sys.argv[1]
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1], flush=True)

seen = set()
while True:
    data, addr = s.recvfrom(2048)
    if mode == "silent":
        continue
    if len(data) != 20 or data[:8] != bytes.fromhex("000100002112a442"):
        continue
    txid = data[8:]
    if mode == "second" and txid not in seen:
        seen.add(txid)
        continue
    if mode == "junk":
        s.sendto(b"hello", addr)
    elif mode == "error":
        s.sendto(bytes.fromhex("011100002112a442") + txid, addr)
    else:
        attr = bytes.fromhex("002000080001000000000000")
        s.sendto(bytes.fromhex("0101000c2112a442") + txid + attr, addr)
PY

# start_server MODE -> sets SPORT
start_server() {
  local pf="$TMP/port.$1" i pid
  python3 "$TMP/fake.py" "$1" >"$pf" 2>"$pf.err" &
  pid=$!
  PIDS+=("$pid")
  disown "$pid" 2>/dev/null
  SPORT=""
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    SPORT=$(head -n1 "$pf" 2>/dev/null)
    [[ $SPORT =~ ^[0-9]+$ ]] && break
    SPORT=""
    sleep 0.2
  done
  if [[ -z $SPORT ]]; then
    echo "FAIL  could not start the $1 server"
    fails=$((fails + 1))
  fi
}

if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP  python3 not installed: fake-server cases not run"
else
  start_server success; P_OK=$SPORT
  start_server error;   P_ERR=$SPORT
  start_server junk;    P_JUNK=$SPORT
  start_server second;  P_SECOND=$SPORT
  start_server silent;  P_SILENT=$SPORT
  # A port with nothing listening: bind, note the number, let go.
  P_CLOSED=$(python3 -c '
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])')

  for method in bash python3; do
    export YAZNET_STUN_METHOD=$method
    echo "== method: $method =="
    expect "binding success"             "127.0.0.1:$P_OK"     PASS '^$' 'STUN binding success, 32 bytes \(attempt 1 of 3\)'
    expect "error response still counts" "127.0.0.1:$P_ERR"    PASS '^$' 'STUN error response, 20 bytes'
    expect "non-STUN reply still counts" "127.0.0.1:$P_JUNK"   PASS '^$' 'not an answer to our request, 5 bytes'
    expect "first request lost"          "127.0.0.1:$P_SECOND" PASS '^$' 'attempt 2 of 3'
    expect "silent server"               "127.0.0.1:$P_SILENT" FAIL '^UDP_NO_REPLY$' 'no reply to 3 requests' 5
    expect "closed port"                 "127.0.0.1:$P_CLOSED" FAIL '^UDP_NO_REPLY$' 'rejected' 5
    echo
  done

  # The request has 12 random bytes. Repeating makes it very likely that some
  # contain 0x0a, the byte that would split a carelessly written packet.
  echo "== bash method, 60 requests in a row =="
  export YAZNET_STUN_METHOD=bash
  bad=0
  for ((i = 0; i < 60; i++)); do
    rec=$(check_stun test repeat "127.0.0.1:$P_OK" yes "")
    record_parse "$rec"
    [[ $REC_STATUS == PASS && $REC_DETAIL == *"attempt 1 of 3"* ]] || bad=$((bad + 1))
  done
  if ((bad == 0)); then
    echo "PASS  all 60 answered on the first attempt"
  else
    echo "FAIL  $bad of 60 did not pass on the first attempt (last: $REC_DETAIL)"
    fails=$((fails + 1))
  fi

  echo
  echo "== automatic method choice =="
  unset YAZNET_STUN_METHOD
  expect "auto"                          "127.0.0.1:$P_OK"     PASS '^$' 'STUN binding success'
fi

echo
echo "== config errors =="
expect "no port in target" "justahost"       SKIP '^CONFIG_ERROR$' 'bad target'
expect "port out of range" "127.0.0.1:99999" SKIP '^CONFIG_ERROR$' 'bad target'
expect "port zero"         "127.0.0.1:0"     SKIP '^CONFIG_ERROR$' 'bad target'

echo
echo "== network dependent =="
expect "NXDOMAIN (.invalid name)" "nonexistent.invalid:3478" FAIL '^DNS_(NXDOMAIN|TIMEOUT)$' '' 8

echo
if ((fails == 0)); then echo "test_stun: all passed"; exit 0; fi
echo "test_stun: $fails failed"
exit 1
