#!/usr/bin/env bash
# checks/tcp.sh - does a TCP connection complete?
#
# THE CHECK INTERFACE (every checks/<type>.sh follows this):
#
#   check_<type> CATEGORY NAME TARGET CRITICAL HINT
#
#   - prints EXACTLY ONE record line on stdout (via record_emit), always,
#     including when something goes wrong. Failure is a result, not an error.
#   - never exits and never calls `set -e`; it returns 0.
#   - reads the per-probe timeout (seconds) from $YAZNET_TIMEOUT (default 5).
#   - runs in a subshell: the runner does  rec=$(check_tcp ...)
#   - never writes anything else to stdout (diagnostics would go to stderr).
#
# Method: bash's /dev/tcp inside `timeout`. If the host is a name, the
# system resolver is tried first (getent) so DNS failures are reported as DNS
# failures and not as connection failures.
#
# Direct use:  bash scripts/checks/tcp.sh host:port

_TCP_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=../record.sh
source "$_TCP_DIR/../record.sh"

# Emits this check's record. Relies on the caller's locals (bash dynamic
# scope): category name target crit hint start.
_tcp_emit() {   # STATUS DETAIL REASON
  local ms
  rec_now_ms; ms=$((REPLY - start))
  record_emit "$1" "$category" "$name" tcp "$target" "$crit" "$2" "$3" "$hint" "$ms"
}

check_tcp() {
  local category=$1 name=$2 target=$3 crit=$4 hint=${5:-}
  local t=${YAZNET_TIMEOUT:-5}
  local host port start err rc msg

  rec_now_ms; start=$REPLY

  if [[ ! $target =~ ^([^:]+):([0-9]{1,5})$ ]] || ((10#${BASH_REMATCH[2]} < 1 || 10#${BASH_REMATCH[2]} > 65535)); then
    _tcp_emit SKIP "bad target '$target', expected host:port" CONFIG_ERROR
    return 0
  fi
  host=${BASH_REMATCH[1]}
  port=$((10#${BASH_REMATCH[2]}))

  if ! command -v timeout >/dev/null 2>&1; then
    _tcp_emit SKIP "'timeout' (coreutils) is not installed" TOOL_MISSING
    return 0
  fi

  # Name resolution first, unless the target is an IPv4 literal.
  if [[ ! $host =~ ^[0-9]+(\.[0-9]+){3}$ ]] && command -v getent >/dev/null 2>&1; then
    timeout -k 1 "$t" getent hosts "$host" >/dev/null 2>&1
    rc=$?
    case $rc in
      0) ;;
      2)       _tcp_emit FAIL "name '$host' not found" DNS_NXDOMAIN; return 0 ;;
      124|137) _tcp_emit FAIL "resolver did not answer within ${t}s" DNS_TIMEOUT; return 0 ;;
      *)       _tcp_emit FAIL "resolver error (getent exit $rc)" DNS_TIMEOUT; return 0 ;;
    esac
  fi

  # Host and port go in as positional args, never interpolated into the script.
  err=$(timeout -k 1 "$t" bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "$host" "$port" 2>&1)
  rc=$?

  case $rc in
    0)
      _tcp_emit PASS "connected to $host:$port" ""
      ;;
    124|137)
      _tcp_emit FAIL "no response within ${t}s" TCP_TIMEOUT
      ;;
    *)
      if [[ ${err,,} == *"connection refused"* ]]; then
        _tcp_emit FAIL "connection refused" TCP_REFUSED
      else
        msg=${err##*$'\n'}
        msg=${msg##*: }
        _tcp_emit FAIL "${msg:-connect failed (exit $rc)}" TCP_ERROR
      fi
      ;;
  esac
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  if [[ -z ${1:-} ]]; then
    echo "usage: bash scripts/checks/tcp.sh host:port" >&2
    exit 2
  fi
  # shellcheck source=../output.sh
  source "$_TCP_DIR/../output.sh"
  out_init auto
  OUT_VERBOSE=1
  rec=$(check_tcp adhoc "tcp $1" "$1" no "example hint")
  out_record "$rec"
  echo
  echo "raw:  ${rec//$REC_SEP/ | }"
  echo "json: $(record_to_json "$rec")"
fi
