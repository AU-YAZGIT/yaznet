#!/usr/bin/env bash
# tests/test_http.sh - exercises check_http against local fake servers.
#
#   bash tests/test_http.sh
#
# Needs python3 for the fake servers. The TLS cases also need openssl to make
# a throw-away self-signed certificate; without it they are skipped.
# The fake servers cover: 200/301/404/500, connection dropped after accept,
# accept-then-silence, closed port, and HTTPS with an untrusted / trusted
# certificate whose issuer is "Yaznet Test Inspector".

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/checks/http.sh
source "$ROOT/scripts/checks/http.sh"

# Local probes must never go through a proxy configured in the environment.
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy CURL_CA_BUNDLE
export NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost

export YAZNET_TIMEOUT=2
fails=0
PIDS=()
TMP=$(mktemp -d)
# shellcheck disable=SC2154
trap 'for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; rm -rf "$TMP"' EXIT

# expect DESCRIPTION URL WANT_STATUS WANT_REASON_REGEX WANT_TEXT_REGEX [MAX_SECONDS]
# WANT_TEXT_REGEX is always present; "" means "do not check the detail text".
expect() {
  local desc=$1 target=$2 want_status=$3 want_reason=$4 want_text=$5 max=${6:-10}
  local rec lines t0=$SECONDS took text_ok=1
  rec=$(check_http test "$desc" "$target" yes "a hint")
  took=$((SECONDS - t0))
  lines=$(printf '%s\n' "$rec" | wc -l)
  record_parse "$rec"
  [[ -z $want_text || $REC_DETAIL =~ $want_text ]] || text_ok=0
  if [[ $lines -eq 1 && $REC_STATUS == "$want_status" && $REC_REASON =~ $want_reason \
        && $text_ok -eq 1 && $took -le $max ]]; then
    printf 'PASS  %-36s -> %s %s (%ss) %s\n' "$desc" "$REC_STATUS" "$REC_REASON" "$took" "$REC_DETAIL"
  else
    printf 'FAIL  %-36s -> got %s/%s lines=%s took=%ss detail=[%s]\n' \
      "$desc" "$REC_STATUS" "$REC_REASON" "$lines" "$took" "$REC_DETAIL"
    printf '      want %s/%s text=[%s] within %ss\n' "$want_status" "$want_reason" "$want_text" "$max"
    fails=$((fails + 1))
  fi
}

cat >"$TMP/fake.py" <<'PY'
import socket, ssl, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

mode, cert, key = sys.argv[1], sys.argv[2], sys.argv[3]

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass
    def do_GET(self):
        c = {"/nf": 404, "/err": 500, "/redir": 301}.get(self.path, 200)
        self.send_response(c)
        if c == 301:
            self.send_header("Location", "https://example.invalid/")
        self.send_header("Content-Length", "2")
        self.end_headers()
        self.wfile.write(b"ok")

if mode in ("http", "tls"):
    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    if mode == "tls":
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(cert, key)
        srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
    print(srv.server_address[1], flush=True)
    srv.serve_forever()
else:  # drop: accept and close at once. silent: accept and never answer.
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    s.listen(5)
    print(s.getsockname()[1], flush=True)
    held = []
    while True:
        c, _ = s.accept()
        if mode == "drop":
            c.close()
        else:
            held.append(c)
PY

# start_server MODE -> sets SPORT
start_server() {
  local pf="$TMP/port.$RANDOM" i
  python3 "$TMP/fake.py" "$1" "$TMP/cert.pem" "$TMP/key.pem" >"$pf" 2>"$pf.err" &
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

echo "== plain HTTP fake server =="
if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP  python3 not installed: fake-server cases not run"
else
  start_server http
  if [[ -z $SPORT ]]; then
    echo "FAIL  could not start the python http server"
    fails=$((fails + 1))
  else
    base="http://127.0.0.1:$SPORT"
    expect "200 OK"                "$base/ok"    PASS '^$'         'HTTP 200'
    expect "301 redirect = answered" "$base/redir" PASS '^$'        'HTTP 301.*example\.invalid'
    expect "404 = WARN, not a block" "$base/nf"   WARN '^HTTP_4XX$' 'HTTP 404'
    expect "500 = WARN, not a block" "$base/err"  WARN '^HTTP_5XX$' 'HTTP 500'
    kill "$LAST_PID" 2>/dev/null
    sleep 0.5
    expect "closed port"           "$base/ok"    FAIL '^TCP_REFUSED$' 'refused'
  fi

  echo
  echo "== connection behaviour =="
  start_server drop
  if [[ -n $SPORT ]]; then
    expect "accept then drop"  "http://127.0.0.1:$SPORT/" FAIL '^BANNER_MISSING$' 'dropped'
  else
    echo "FAIL  could not start the drop server"; fails=$((fails + 1))
  fi
  start_server silent
  if [[ -n $SPORT ]]; then
    expect "accept then silence" "http://127.0.0.1:$SPORT/" FAIL '^BANNER_MISSING$' 'no HTTP response' 7
  else
    echo "FAIL  could not start the silent server"; fails=$((fails + 1))
  fi

  echo
  echo "== TLS issuer =="
  if ! command -v openssl >/dev/null 2>&1; then
    echo "SKIP  openssl not installed: TLS cases not run"
  elif ! openssl req -x509 -newkey rsa:2048 -nodes -days 2 \
        -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
        -subj "/O=Yaznet Test Inspector/CN=127.0.0.1" \
        -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1; then
    echo "SKIP  could not generate a test certificate"
  else
    start_server tls
    if [[ -z $SPORT ]]; then
      echo "FAIL  could not start the python TLS server"; fails=$((fails + 1))
    else
      url="https://127.0.0.1:$SPORT/ok"
      # 1. Certificate not in the trust store: curl rejects it, issuer read via -k.
      expect "untrusted cert -> TLS_INTERCEPT" "$url" FAIL '^TLS_INTERCEPT$' 'Yaznet Test Inspector'

      # 2. Trusted (the cert is its own CA) but issuer is in the inspection list.
      export CURL_CA_BUNDLE="$TMP/cert.pem"
      META[TLS_INSPECTION_ISSUERS]="Some Other Vendor, yaznet test inspector"
      expect "trusted + listed issuer -> WARN" "$url" WARN '^TLS_INTERCEPT$' "matches 'yaznet test inspector'"

      # 3. Trusted, issuer not in the list (built-in list): plain PASS, issuer shown.
      unset 'META[TLS_INSPECTION_ISSUERS]'
      expect "trusted + unlisted issuer -> PASS" "$url" PASS '^$' 'issuer: .*Yaznet Test Inspector'
      unset CURL_CA_BUNDLE
    fi
  fi
fi

echo
echo "== config errors =="
expect "ftp scheme"          "ftp://example.com/"  SKIP '^CONFIG_ERROR$' 'bad target'
expect "no scheme"           "example.com"         SKIP '^CONFIG_ERROR$' 'bad target'
expect "empty host"          "http:///path"        SKIP '^CONFIG_ERROR$' 'bad target'
expect "empty target"        ""                    SKIP '^CONFIG_ERROR$' 'bad target'

echo
echo "== network dependent (informational, accepts realistic alternatives) =="
expect "NXDOMAIN (.invalid name)" "http://nonexistent.invalid/" FAIL '^DNS_(NXDOMAIN|TIMEOUT)$' '' 8
# TEST-NET-1 is never routed: packets vanish (TCP_TIMEOUT) or there is no route (TCP_ERROR).
expect "silent drop (192.0.2.1)"  "http://192.0.2.1:81/"        FAIL '^(TCP_TIMEOUT|TCP_ERROR)$' '' 7

echo
if ((fails == 0)); then echo "test_http: all passed"; exit 0; fi
echo "test_http: $fails failed"
exit 1
