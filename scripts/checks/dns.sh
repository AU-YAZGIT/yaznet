#!/usr/bin/env bash
# checks/dns.sh - does the system resolver resolve this name?
#
# Follows the check interface documented in checks/tcp.sh:
#   check_dns CATEGORY NAME TARGET CRITICAL HINT
#   prints exactly one record, returns 0, timeout from $YAZNET_TIMEOUT.
#
# TARGET is a bare hostname (no scheme, no port), e.g. github.com
#
# Method: `getent hosts` inside `timeout`. This goes through the same resolver
# path (nsswitch: /etc/hosts, then DNS) that apt, git and curl use, which is
# what a participant cares about. Note that /etc/hosts entries also resolve.
#
# Direct use:  bash scripts/checks/dns.sh github.com

_DNS_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=../record.sh
source "$_DNS_DIR/../record.sh"

# Relies on the caller's locals: category name target crit hint start.
_dns_emit() {   # STATUS DETAIL REASON
  local ms
  rec_now_ms; ms=$((REPLY - start))
  record_emit "$1" "$category" "$name" dns "$target" "$crit" "$2" "$3" "$hint" "$ms"
}

check_dns() {
  local category=$1 name=$2 target=$3 crit=$4 hint=${5:-}
  local t=${YAZNET_TIMEOUT:-5}
  local start out rc line addr joined seen=" "
  local -a addrs=()
  local re_host='^[A-Za-z0-9]([A-Za-z0-9._-]*[A-Za-z0-9])?$'
  local re_ip4='^[0-9]+(\.[0-9]+){3}$'

  rec_now_ms; start=$REPLY

  if [[ $target =~ $re_ip4 || $target == *:* ]]; then
    _dns_emit SKIP "target '$target' is an IP address, there is nothing to resolve" CONFIG_ERROR
    return 0
  fi
  if [[ ! $target =~ $re_host ]]; then
    _dns_emit SKIP "bad target '$target', expected a hostname" CONFIG_ERROR
    return 0
  fi
  if ! command -v timeout >/dev/null 2>&1; then
    _dns_emit SKIP "'timeout' (coreutils) is not installed" TOOL_MISSING
    return 0
  fi
  if ! command -v getent >/dev/null 2>&1; then
    _dns_emit SKIP "'getent' is not installed" TOOL_MISSING
    return 0
  fi

  out=$(timeout -k 1 "$t" getent hosts "$target" 2>/dev/null)
  rc=$?

  case $rc in
    0)
      while read -r addr _; do
        [[ -n $addr && $seen != *" $addr "* ]] || continue
        seen+="$addr "
        addrs+=("$addr")
      done <<<"$out"
      if ((${#addrs[@]} == 0)); then
        _dns_emit FAIL "resolver returned an empty answer" DNS_NXDOMAIN
      else
        printf -v joined '%s, ' "${addrs[@]:0:3}"
        joined=${joined%, }
        ((${#addrs[@]} > 3)) && joined+=" (+$((${#addrs[@]} - 3)) more)"
        _dns_emit PASS "resolves to $joined" ""
      fi
      ;;
    2)       _dns_emit FAIL "name '$target' not found" DNS_NXDOMAIN ;;
    124|137) _dns_emit FAIL "resolver did not answer within ${t}s" DNS_TIMEOUT ;;
    *)       _dns_emit FAIL "resolver error (getent exit $rc)" DNS_TIMEOUT ;;
  esac
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  if [[ -z ${1:-} ]]; then
    echo "usage: bash scripts/checks/dns.sh hostname" >&2
    exit 2
  fi
  # shellcheck source=../output.sh
  source "$_DNS_DIR/../output.sh"
  out_init auto
  OUT_VERBOSE=1
  rec=$(check_dns adhoc "dns $1" "$1" no "example hint")
  out_record "$rec"
  echo
  echo "raw:  ${rec//$REC_SEP/ | }"
  echo "json: $(record_to_json "$rec")"
fi
