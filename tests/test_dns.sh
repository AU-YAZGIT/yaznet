#!/usr/bin/env bash
# tests/test_dns.sh - exercises check_dns.
#
#   bash tests/test_dns.sh
#
# "localhost" resolves through /etc/hosts, so it needs no network. The
# NXDOMAIN case depends on your resolver and accepts a timeout as well.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/checks/dns.sh
source "$ROOT/scripts/checks/dns.sh"

export YAZNET_TIMEOUT=2
fails=0

# expect DESCRIPTION TARGET WANT_STATUS WANT_REASON_REGEX WANT_TEXT_REGEX [MAX_SECONDS]
# WANT_TEXT_REGEX is always present; "" means "do not check the detail text".
expect() {
  local desc=$1 target=$2 want_status=$3 want_reason=$4 want_text=$5 max=${6:-10}
  local rec lines t0=$SECONDS took text_ok=1
  rec=$(check_dns test "$desc" "$target" yes "a hint")
  took=$((SECONDS - t0))
  lines=$(printf '%s\n' "$rec" | wc -l)
  record_parse "$rec"
  [[ -z $want_text || $REC_DETAIL =~ $want_text ]] || text_ok=0
  if [[ $lines -eq 1 && $REC_STATUS == "$want_status" && $REC_REASON =~ $want_reason \
        && $text_ok -eq 1 && $took -le $max ]]; then
    printf 'PASS  %-32s -> %s %s (%ss) %s\n' "$desc" "$REC_STATUS" "$REC_REASON" "$took" "$REC_DETAIL"
  else
    printf 'FAIL  %-32s -> got %s/%s lines=%s took=%ss detail=[%s]; want %s/%s text=[%s] within %ss\n' \
      "$desc" "$REC_STATUS" "$REC_REASON" "$lines" "$took" "$REC_DETAIL" \
      "$want_status" "$want_reason" "$want_text" "$max"
    fails=$((fails + 1))
  fi
}

echo "== resolves locally =="
expect "localhost (via /etc/hosts)" "localhost" PASS '^$' '127\.0\.0\.1|::1'

echo
echo "== config errors =="
expect "IPv4 literal"   "192.0.2.1"   SKIP '^CONFIG_ERROR$' 'IP address'
expect "IPv6 literal"   "::1"         SKIP '^CONFIG_ERROR$' 'IP address'
expect "space in name"  "bad name"    SKIP '^CONFIG_ERROR$' 'bad target'
expect "leading dash"   "-x.example"  SKIP '^CONFIG_ERROR$' 'bad target'
expect "empty target"   ""            SKIP '^CONFIG_ERROR$' 'bad target'
expect "host:port form" "github.com:22" SKIP '^CONFIG_ERROR$' 'IP address'

echo
echo "== network dependent (informational, accepts realistic alternatives) =="
# .invalid never exists. A resolver that hijacks NXDOMAIN would make this fail.
expect "NXDOMAIN (.invalid name)" "nonexistent.invalid" FAIL '^DNS_(NXDOMAIN|TIMEOUT)$' '' 8

echo
if ((fails == 0)); then echo "test_dns: all passed"; exit 0; fi
echo "test_dns: $fails failed"
exit 1
