#!/usr/bin/env bash
# checks/http.sh - does a full HTTP(S) request come back? Status code + TLS issuer.
#
# Follows the check interface documented in checks/tcp.sh:
#   check_http CATEGORY NAME TARGET CRITICAL HINT
#   prints exactly one record, returns 0, timeout from $YAZNET_TIMEOUT.
#
# TARGET is a full URL: http://... or https://...
#
# Method: one `curl` GET, body discarded, redirects NOT followed (a 301 means
# "the server answered", and following it could silently turn a port-80 test
# into a port-443 test). Status code comes from -w. The TLS issuer comes from
# the `issuer:` line that `curl -v` prints after a successful handshake (the
# curl in Ubuntu 24.04 uses OpenSSL; %{certs} needs --certinfo and is not
# dependable, so -v is the portable route).
#
# Result mapping
#   2xx / 3xx                 PASS
#   4xx / 5xx                 WARN  HTTP_4XX / HTTP_5XX (server answered: not a
#                                   network block by itself)
#   DNS failure               FAIL  DNS_NXDOMAIN / DNS_TIMEOUT
#   connect refused / drop    FAIL  TCP_REFUSED / TCP_TIMEOUT / TCP_ERROR
#   connected, then dropped   FAIL  BANNER_MISSING (reset, empty reply, or
#   or silent                       connected and then no response at all)
#   cert rejected by curl     FAIL  TLS_INTERCEPT (issuer shown; see below)
#   cert accepted but issuer  WARN  TLS_INTERCEPT
#   matches an inspection
#   vendor
#
# When is an issuer "unexpected"? Two signals, no allowlist of "good" CAs
# (legitimate CA changes would cause false alarms):
#   1. curl itself rejects the certificate (exit 60/51/83). Possible causes
#      besides interception: missing ca-certificates, or a wrong system clock
#      (an expired certificate is reported as such, not as interception).
#   2. The certificate is accepted but its issuer contains one of the names in
#      META TLS_INSPECTION_ISSUERS (comma-separated, case-insensitive
#      substrings). A built-in list is used when the key is absent.
# Either way the issuer is shown in the detail so a human can judge.
#
# Debug:  YAZNET_DEBUG=1 bash scripts/checks/http.sh URL   (raw curl -v to stderr)
# Direct use:  bash scripts/checks/http.sh https://github.com/

_HTTP_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=../record.sh
source "$_HTTP_DIR/../record.sh"

# Declared (not reset) so this file also works when sourced on its own.
declare -gA META

_HTTP_DEFAULT_INSPECTORS="Fortinet, FortiGate, Palo Alto, Zscaler, Cisco Umbrella, Cisco Firepower, Sophos, Blue Coat, Symantec Web, Netskope, Forcepoint, Websense, SonicWall, Check Point, WatchGuard, McAfee Web, Barracuda, iboss, Smoothwall, Untangle, Squid, mitmproxy"
_HTTP_MATCH=""

# Relies on the caller's locals: category name target crit hint start.
# The optional 4th argument overrides the hint (use "" to drop it).
_http_emit() {   # STATUS DETAIL REASON [HINT]
  local ms h=${4-$hint}
  rec_now_ms; ms=$((REPLY - start))
  record_emit "$1" "$category" "$name" http "$target" "$crit" "$2" "$3" "$h" "$ms"
}

# Last `issuer:` line of curl -v output -> REPLY ("" if none).
_http_parse_issuer() {   # TEXT
  local line re='^\*[[:space:]]+issuer:[[:space:]]*(.*)$'
  REPLY=""
  while IFS= read -r line; do
    line=${line%$'\r'}
    [[ $line =~ $re ]] && REPLY=${BASH_REMATCH[1]}
  done <<<"$1"
}

# Does ISSUER match an inspection vendor? Sets _HTTP_MATCH. Returns 0 on match.
_http_is_inspector() {   # ISSUER
  local list=${META[TLS_INSPECTION_ISSUERS]:-$_HTTP_DEFAULT_INSPECTORS}
  local low=${1,,} item
  local -a items
  IFS=, read -ra items <<<"$list"
  for item in "${items[@]}"; do
    item=${item#"${item%%[![:space:]]*}"}
    item=${item%"${item##*[![:space:]]}"}
    if [[ -n $item && $low == *"${item,,}"* ]]; then
      _HTTP_MATCH=$item
      return 0
    fi
  done
  return 1
}

check_http() {
  local category=$1 name=$2 target=$3 crit=$4 hint=${5:-}
  local t=${YAZNET_TIMEOUT:-5}
  local start out out2 rc guard host low line tls="" redirnote=""
  local code="" conn="" ip="" redir="" cmsg="" issuer="" connected=0 is_https=0
  local re_url='^https?://([^/?#@[:space:]]+)([/?#]|$)'
  local re_w='^YAZNET_W[[:space:]]+code=([0-9]+)[[:space:]]+conn=([^[:space:]]*)[[:space:]]+ip=([^[:space:]]*)[[:space:]]+redirect=(.*)$'
  local re_err='^curl:[[:space:]]+\([0-9]+\)[[:space:]]+(.*)$'

  rec_now_ms; start=$REPLY

  if [[ ! $target =~ $re_url ]]; then
    _http_emit SKIP "bad target '$target', expected an http:// or https:// URL" CONFIG_ERROR ""
    return 0
  fi
  host=${BASH_REMATCH[1]}
  [[ $target == https://* ]] && is_https=1

  if ! command -v curl >/dev/null 2>&1; then
    _http_emit SKIP "'curl' is not installed" TOOL_MISSING ""
    return 0
  fi
  if ! command -v timeout >/dev/null 2>&1; then
    _http_emit SKIP "'timeout' (coreutils) is not installed" TOOL_MISSING ""
    return 0
  fi

  guard=$(( ${t%.*} + 3 ))   # hard stop a little after curl's own --max-time

  out=$(LC_ALL=C timeout -k 1 "$guard" curl -sS -v -o /dev/null \
    --proto '=http,https' --connect-timeout "$t" --max-time "$t" \
    -A "yaznet/${YAZNET_VERSION:-dev}" \
    -w $'\nYAZNET_W code=%{http_code} conn=%{time_connect} ip=%{remote_ip} redirect=%{redirect_url}\n' \
    "$target" 2>&1)
  rc=$?
  [[ -n ${YAZNET_DEBUG:-} ]] && printf '%s\n' "$out" >&2
  low=${out,,}

  while IFS= read -r line; do
    line=${line%$'\r'}
    if [[ $line =~ $re_w ]]; then
      code=${BASH_REMATCH[1]}; conn=${BASH_REMATCH[2]}
      ip=${BASH_REMATCH[3]};   redir=${BASH_REMATCH[4]}
    elif [[ $line =~ $re_err ]]; then
      cmsg=${BASH_REMATCH[1]}
    fi
  done <<<"$out"
  # time_connect is 0.000000 until the TCP connection completes.
  [[ -n $conn && -n ${conn//[0.,]/} ]] && connected=1
  [[ $code =~ ^[0-9]+$ ]] || code=000
  code=$((10#$code))

  case $rc in
    0)
      if ((is_https)); then
        _http_parse_issuer "$out"; issuer=$REPLY
        if [[ -n $issuer ]]; then tls=", issuer: ${issuer:0:80}"; else tls=", issuer not captured"; fi
      fi
      [[ -n $redir ]] && redirnote=" -> ${redir:0:80}"
      [[ -n $ip ]] && ip=" from $ip"

      if [[ -n $issuer ]] && _http_is_inspector "$issuer"; then
        _http_emit WARN "HTTP $code${ip}${tls}; issuer matches '$_HTTP_MATCH', a known inspection product" TLS_INTERCEPT ""
      elif ((code >= 200 && code < 400)); then
        _http_emit PASS "HTTP $code${redirnote}${ip}${tls}" ""
      elif ((code >= 400 && code < 500)); then
        _http_emit WARN "HTTP $code${ip}${tls}" HTTP_4XX ""
      elif ((code >= 500 && code < 600)); then
        _http_emit WARN "HTTP $code${ip}${tls}" HTTP_5XX ""
      else
        _http_emit FAIL "no usable HTTP status (got $code)" TCP_ERROR
      fi
      ;;

    6)
      _http_emit FAIL "could not resolve '${host%%:*}'" DNS_NXDOMAIN
      ;;

    7)
      if [[ $low == *"connection refused"* ]]; then
        _http_emit FAIL "connection refused" TCP_REFUSED
      elif [[ $low == *"timed out"* ]]; then
        _http_emit FAIL "no response within ${t}s" TCP_TIMEOUT
      else
        _http_emit FAIL "${cmsg:-connect failed}" TCP_ERROR
      fi
      ;;

    28)
      if [[ $low == *"resolving timed out"* ]]; then
        _http_emit FAIL "resolver did not answer within ${t}s" DNS_TIMEOUT
      elif ((!connected)); then
        _http_emit FAIL "no response within ${t}s" TCP_TIMEOUT
      else
        _http_emit FAIL "connected, but no HTTP response within ${t}s" BANNER_MISSING
      fi
      ;;

    52|56)
      _http_emit FAIL "connected, but the connection was dropped before a response (${cmsg:-curl exit $rc})" BANNER_MISSING
      ;;

    35)
      if [[ $low == *"reset by peer"* || $low == *"unexpected eof"* ]]; then
        _http_emit FAIL "connected, but the connection was dropped during the TLS handshake" BANNER_MISSING
      else
        _http_emit FAIL "TLS handshake failed (${cmsg:-curl exit 35})" TCP_ERROR
      fi
      ;;

    60|51|83)
      if [[ $low == *"has expired"* ]]; then
        _http_emit FAIL "certificate has expired. Check the system clock (WSL clocks can drift)" TCP_ERROR
      else
        # curl rejected the certificate, so the verbose output has no issuer.
        # Probe once more with verification off, only to read who signed it.
        out2=$(LC_ALL=C timeout -k 1 "$guard" curl -sS -v -k -o /dev/null \
          --proto '=http,https' --connect-timeout "$t" --max-time "$t" "$target" 2>&1)
        _http_parse_issuer "$out2"; issuer=${REPLY:0:80}
        _http_emit FAIL "certificate not trusted by this system; issuer: ${issuer:-unknown} (${cmsg:-curl exit $rc}). Interception, or missing CA certificates" TLS_INTERCEPT ""
      fi
      ;;

    124|137)
      _http_emit FAIL "no response within ${guard}s" TCP_TIMEOUT
      ;;

    *)
      _http_emit FAIL "${cmsg:-curl failed (exit $rc)}" TCP_ERROR
      ;;
  esac
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  if [[ -z ${1:-} ]]; then
    echo "usage: bash scripts/checks/http.sh URL" >&2
    exit 2
  fi
  # shellcheck source=../output.sh
  source "$_HTTP_DIR/../output.sh"
  out_init auto
  OUT_VERBOSE=1
  rec=$(check_http adhoc "http $1" "$1" no "example hint")
  out_record "$rec"
  echo
  echo "raw:  ${rec//$REC_SEP/ | }"
  echo "json: $(record_to_json "$rec")"
fi
