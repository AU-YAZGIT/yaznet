#!/usr/bin/env bash
# tests/test_ssh.sh - exercises check_ssh against local fake servers.
#
#   bash tests/test_ssh.sh
#
# Needs python3 for the fake servers. Fake behaviours: proper banner, banner
# after a greeting line, accept-then-close, accept-then-silence, a non-SSH
# reply, and a closed port. The last two cases depend on your network.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/checks/ssh.sh
source "$ROOT/scripts/checks/ssh.sh"

export YAZNET_TIMEOUT=2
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
  rec=$(check_ssh test "$desc" "$target" yes "a hint")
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
import socket, sys, threading, time

mode = sys.argv[1]
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0))
s.listen(5)
print(s.getsockname()[1], flush=True)

held = []
def handle(c):
    try:
        if mode == "banner":
            c.sendall(b"SSH-2.0-FakeSSH_1.0\r\n")
        elif mode == "greeting":
            c.sendall(b"Welcome to the fake host\r\nSSH-2.0-FakeSSH_1.0\r\n")
        elif mode == "garbage":
            c.sendall(b"HTTP/1.1 400 Bad Request\r\n\r\n")
        elif mode == "drop":
            c.close()
            return
        elif mode == "silent":
            held.append(c)
            return
        time.sleep(0.5)
        c.close()
    except OSError:
        pass

while True:
    c, _ = s.accept()
    threading.Thread(target=handle, args=(c,), daemon=True).start()
PY

# start_server MODE -> sets SPORT and LAST_PID
start_server() {
  local pf="$TMP/port.$RANDOM" i
  python3 "$TMP/fake.py" "$1" >"$pf" 2>"$pf.err" &
  LAST_PID=$!
  PIDS+=("$LAST_PID")
  disown "$LAST_PID" 2>/dev/null
  SPORT=""
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    SPORT=$(head -n1 "$pf" 2>/dev/null)
    [[ $SPORT =~ ^[0-9]+$ ]] && break
    SPORT=""
    sleep 0.2
  done
}

echo "== local fake servers =="
if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP  python3 not installed: fake-server cases not run"
else
  start_server banner
  if [[ -n $SPORT ]]; then
    expect "banner" "127.0.0.1:$SPORT" PASS '^$' 'banner: SSH-2\.0-FakeSSH_1\.0$'
    kill "$LAST_PID" 2>/dev/null
    sleep 0.5
    expect "closed port" "127.0.0.1:$SPORT" FAIL '^TCP_REFUSED$' 'refused'
  else
    echo "FAIL  could not start the banner server"; fails=$((fails + 1))
  fi

  start_server greeting
  if [[ -n $SPORT ]]; then
    expect "greeting line before banner" "127.0.0.1:$SPORT" PASS '^$' 'banner: SSH-2\.0-FakeSSH_1\.0$'
  else
    echo "FAIL  could not start the greeting server"; fails=$((fails + 1))
  fi

  start_server drop
  if [[ -n $SPORT ]]; then
    expect "open, then closed (no banner)" "127.0.0.1:$SPORT" FAIL '^BANNER_MISSING$' 'closed the connection'
  else
    echo "FAIL  could not start the drop server"; fails=$((fails + 1))
  fi

  start_server silent
  if [[ -n $SPORT ]]; then
    expect "open, then silent" "127.0.0.1:$SPORT" FAIL '^BANNER_MISSING$' 'no banner within 2s' 6
  else
    echo "FAIL  could not start the silent server"; fails=$((fails + 1))
  fi

  start_server garbage
  if [[ -n $SPORT ]]; then
    expect "non-SSH reply" "127.0.0.1:$SPORT" FAIL '^BANNER_MISSING$' 'did not speak SSH.*HTTP/1\.1'
  else
    echo "FAIL  could not start the garbage server"; fails=$((fails + 1))
  fi
fi

echo
echo "== config errors =="
expect "no port in target" "justahost"        SKIP '^CONFIG_ERROR$' 'bad target'
expect "port out of range" "127.0.0.1:99999"  SKIP '^CONFIG_ERROR$' 'bad target'
expect "port zero"         "127.0.0.1:0"      SKIP '^CONFIG_ERROR$' 'bad target'

echo
echo "== network dependent (informational, accepts realistic alternatives) =="
expect "silent drop (192.0.2.1)"  "192.0.2.1:22"           FAIL '^(TCP_TIMEOUT|TCP_ERROR)$' '' 6
expect "NXDOMAIN (.invalid name)" "nonexistent.invalid:22" FAIL '^DNS_(NXDOMAIN|TIMEOUT)$' '' 8

echo
if ((fails == 0)); then echo "test_ssh: all passed"; exit 0; fi
echo "test_ssh: $fails failed"
exit 1
