#!/usr/bin/env bash
# tests/test_main.sh - end-to-end: exit codes, argument handling, categories.
#
#   bash tests/test_main.sh
#
# Uses temporary targets files pointing at local listeners (needs python3).
# Only tcp targets are used, so this keeps working as more checks are added.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
RUN=(bash "$ROOT/run.sh")

fails=0
TMPS=()
PIDS=()
trap 'kill "${PIDS[@]}" 2>/dev/null; rm -f "${TMPS[@]}"' EXIT

if ! command -v python3 >/dev/null 2>&1; then
  echo "python3 is required for this test (local listener)."
  exit 2
fi

start_listener() {
  local pf
  pf=$(mktemp); TMPS+=("$pf")
  python3 -c '
import socket, time
s = socket.socket()
s.bind(("127.0.0.1", 0))
s.listen(128)
print(s.getsockname()[1], flush=True)
time.sleep(60)
' >"$pf" &
  LPID=$!
  disown "$LPID" 2>/dev/null
  PIDS+=("$LPID")
  LPORT=""
  local _
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    LPORT=$(cat "$pf" 2>/dev/null)
    [[ -n $LPORT ]] && break
    sleep 0.2
  done
}

start_listener; OPEN=$LPORT
start_listener; CLOSED=$LPORT; kill "$LPID" 2>/dev/null; sleep 0.5

mkconf() {   # prints the path of a new targets file whose content is stdin
  local f
  f=$(mktemp); TMPS+=("$f")
  cat >"$f"
  printf '%s\n' "$f"
}

F_OK=$(mkconf <<EOF
[targets]
x | open port        | tcp | 127.0.0.1:$OPEN   | yes | -
x | closed, optional | tcp | 127.0.0.1:$CLOSED | no  | -
EOF
)
F_CRIT=$(mkconf <<EOF
[targets]
y | closed, critical | tcp | 127.0.0.1:$CLOSED | yes | Open the port
EOF
)
F_MIX=$(mkconf <<EOF
[targets]
x | open port        | tcp | 127.0.0.1:$OPEN   | yes | -
y | closed, critical | tcp | 127.0.0.1:$CLOSED | yes | Open the port
EOF
)
F_TYPE=$(mkconf <<EOF
[targets]
z | made-up type | wibble | foo | yes | -
EOF
)

# t DESCRIPTION WANT_EXIT WANT_TEXT ARGS...
#   WANT_TEXT is always the third argument; "" means "do not check the text".
#   Combined stdout+stderr is kept in $OUT.
t() {
  local desc=$1 want=$2 text=$3 rc text_ok
  shift 3
  OUT=$("${RUN[@]}" "$@" 2>&1)
  rc=$?
  if [[ -z $text || $OUT == *"$text"* ]]; then text_ok=1; else text_ok=0; fi
  if [[ $rc -eq $want && $text_ok -eq 1 ]]; then
    printf 'PASS  %s (exit %s)\n' "$desc" "$rc"
  else
    printf 'FAIL  %s: exit %s (want %s), text %s\n' "$desc" "$rc" "$want" \
      "$( ((text_ok)) && echo ok || echo "missing [$text]")"
    printf '%s\n' "$OUT" | sed 's/^/      | /'
    fails=$((fails + 1))
  fi
}

COMMON=(--no-color --timeout 2)

echo "== exit codes =="
t "open + optional closed -> 0"   0 "PASS"          --targets "$F_OK"   "${COMMON[@]}"
t "critical closed -> 1"          1 "TCP_REFUSED"   --targets "$F_CRIT" "${COMMON[@]}"
t "hint shown on failure"         1 "Open the port" --targets "$F_CRIT" "${COMMON[@]}"
t "mixed file -> 1"               1 ""              --targets "$F_MIX"  "${COMMON[@]}"
t "unknown type is SKIP, exit 0"  0 "SKIP"          --targets "$F_TYPE" "${COMMON[@]}"
YAZNET_BUDGET=0 t "budget 0 skips all -> 0" 0 "budget" --targets "$F_CRIT" "${COMMON[@]}"

echo
echo "== categories =="
t "check x -> 0"                  0 "open port"     check x --targets "$F_MIX" "${COMMON[@]}"
case $OUT in
  *"closed, critical"*) echo "FAIL  category y leaked into 'check x'"; fails=$((fails + 1)) ;;
  *) echo "PASS  category y not run by 'check x'" ;;
esac
t "check y -> 1"                  1 "TCP_REFUSED"   check y --targets "$F_MIX" "${COMMON[@]}"
t "check is case-insensitive"     0 "open port"     check X --targets "$F_MIX" "${COMMON[@]}"
t "unknown category -> 2"         2 "Known:"        check nope --targets "$F_MIX" "${COMMON[@]}"

echo
echo "== usage errors (all exit 2) =="
t "unknown option"                2 "unknown option"  --bogus
t "unknown command"               2 "unknown command" frobnicate
t "check without category"        2 "usage: yaznet check" check --targets "$F_MIX"
t "extra argument to list"        2 "unexpected argument" list extra --targets "$F_MIX"
t "--timeout without value"       2 "--timeout needs" --timeout
t "--timeout abc"                 2 "--timeout needs" --timeout abc
t "--timeout 0"                   2 "--timeout needs" --timeout 0
t "--targets without value"       2 "--targets needs" --targets
t "--targets missing file"        2 "cannot read"     --targets /nonexistent/file
t "not-yet-available command"     2 "not available"   export
t "--json with list is a usage error" 2 "only applies to" --json list --targets "$F_OK"

echo
echo "== other commands =="
t "--version"                     0 "yaznet "       --version
t "--help"                        0 "Usage:"        --help
t "list"                          0 "open port"     list --targets "$F_MIX" --no-color
t "env"                           0 "Environment"   env --no-color

echo
echo "== output switches =="
t "--quiet run succeeds"          0 "Summary:"      --quiet --targets "$F_OK" "${COMMON[@]}"
case $OUT in
  *"PASS"*) echo "FAIL  --quiet still printed a PASS line"; fails=$((fails + 1)) ;;
  *) echo "PASS  --quiet printed no PASS line" ;;
esac
case $OUT in
  *"closed, optional"*) echo "PASS  --quiet still shows the failing check" ;;
  *) echo "FAIL  --quiet hid the failing check"; fails=$((fails + 1)) ;;
esac
t "--verbose shows target"        0 "target: 127.0.0.1" --verbose --targets "$F_OK" "${COMMON[@]}"

echo
if ((fails == 0)); then echo "test_main: all passed"; exit 0; fi
echo "test_main: $fails failed"
exit 1
