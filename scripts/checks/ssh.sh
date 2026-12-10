#!/usr/bin/env bash
# checks/ssh.sh - does the server answer with an SSH banner (not just an open port)?
#
# Follows the check interface documented in checks/tcp.sh:
#   check_ssh CATEGORY NAME TARGET CRITICAL HINT
#   prints exactly one record, returns 0, timeout from $YAZNET_TIMEOUT.
#
# TARGET is host:port, e.g. github.com:22 or ssh.github.com:443
#
# Method: one connection over /dev/tcp, then read lines until one starts with
# "SSH-" (RFC 4253 lets a server send other lines first, so up to 5 are read).
# SSH servers speak first, so a connection that opens and then closes or stays
# silent is the signature of protocol-aware filtering. Nothing is sent and no
# login is attempted.
#
# Result mapping
#   banner received           PASS  detail shows the banner
#   refused / timeout / DNS   FAIL  TCP_REFUSED / TCP_TIMEOUT / TCP_ERROR / DNS_*
#   opens, then closed        FAIL  BANNER_MISSING
#   opens, then silent        FAIL  BANNER_MISSING
#   opens, non-SSH data       FAIL  BANNER_MISSING (a proxy or portal may answer)
#
# Direct use:  bash scripts/checks/ssh.sh github.com:22

_SSH_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=../record.sh
source "$_SSH_DIR/../record.sh"

# Relies on the caller's locals: category name target crit hint start.
_ssh_emit() {   # STATUS DETAIL REASON
  local ms
  rec_now_ms; ms=$((REPLY - start))
  record_emit "$1" "$category" "$name" ssh "$target" "$crit" "$2" "$3" "$hint" "$ms"
}

# Runs inside `bash -c`: $1 host, $2 port. Prints YAZNET_CONNECTED once the
# connection is open, then the banner (exit 0) or the first non-SSH line
# (exit 13). Exit 10 = connect failed, 12 = closed before any data.
_SSH_SCRIPT='
exec 3<>"/dev/tcp/$1/$2" || exit 10
echo YAZNET_CONNECTED
n=0
first=""
while ((n < 5)); do
  if ! IFS= read -r line <&3 2>/dev/null && [[ -z $line ]]; then
    if [[ -n $first ]]; then printf "%s\n" "$first"; exit 13; fi
    exit 12
  fi
  if [[ $line == SSH-* ]]; then printf "%s\n" "$line"; exit 0; fi
  [[ -z $first && -n ${line//[[:space:]]/} ]] && first=$line
  n=$((n + 1))
done
printf "%s\n" "$first"
exit 13
'

check_ssh() {
  local category=$1 name=$2 target=$3 crit=$4 hint=${5:-}
  local t=${YAZNET_TIMEOUT:-5}
  local host port start out rc line seen=0 payload="" msg
  local re_target='^([^:]+):([0-9]{1,5})$'
  local re_ip4='^[0-9]+(\.[0-9]+){3}$'

  rec_now_ms; start=$REPLY

  if [[ ! $target =~ $re_target ]] || ((10#${BASH_REMATCH[2]} < 1 || 10#${BASH_REMATCH[2]} > 65535)); then
    _ssh_emit SKIP "bad target '$target', expected host:port" CONFIG_ERROR
    return 0
  fi
  host=${BASH_REMATCH[1]}
  port=$((10#${BASH_REMATCH[2]}))

  if ! command -v timeout >/dev/null 2>&1; then
    _ssh_emit SKIP "'timeout' (coreutils) is not installed" TOOL_MISSING
    return 0
  fi

  # Name resolution first, so DNS failures are reported as DNS failures.
  if [[ ! $host =~ $re_ip4 ]] && command -v getent >/dev/null 2>&1; then
    timeout -k 1 "$t" getent hosts "$host" >/dev/null 2>&1
    rc=$?
    case $rc in
      0) ;;
      2)       _ssh_emit FAIL "name '$host' not found" DNS_NXDOMAIN; return 0 ;;
      124|137) _ssh_emit FAIL "resolver did not answer within ${t}s" DNS_TIMEOUT; return 0 ;;
      *)       _ssh_emit FAIL "resolver error (getent exit $rc)" DNS_TIMEOUT; return 0 ;;
    esac
  fi

  out=$(timeout -k 1 "$t" bash -c "$_SSH_SCRIPT" _ "$host" "$port" 2>&1)
  rc=$?

  # Connected? And what is the first line after the marker (or the last line
  # of output when the connect itself failed)?
  while IFS= read -r line; do
    line=${line%$'\r'}
    if ((seen)); then payload=$line; break; fi
    if [[ $line == YAZNET_CONNECTED ]]; then seen=1; else payload=$line; fi
  done <<<"$out"
  payload=${payload:0:80}

  case $rc in
    0)
      _ssh_emit PASS "banner: $payload" ""
      ;;
    10)
      if [[ ${out,,} == *"connection refused"* ]]; then
        _ssh_emit FAIL "connection refused" TCP_REFUSED
      else
        msg=${payload##*: }
        _ssh_emit FAIL "${msg:-connect failed}" TCP_ERROR
      fi
      ;;
    12)
      _ssh_emit FAIL "connected, but the server closed the connection without sending a banner" BANNER_MISSING
      ;;
    13)
      _ssh_emit FAIL "connected, but the server did not speak SSH (first line: $payload)" BANNER_MISSING
      ;;
    124|137)
      if ((seen)); then
        _ssh_emit FAIL "connected, but no banner within ${t}s" BANNER_MISSING
      else
        _ssh_emit FAIL "no response within ${t}s" TCP_TIMEOUT
      fi
      ;;
    *)
      _ssh_emit FAIL "check failed (exit $rc)" TCP_ERROR
      ;;
  esac
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  if [[ -z ${1:-} ]]; then
    echo "usage: bash scripts/checks/ssh.sh host:port" >&2
    exit 2
  fi
  # shellcheck source=../output.sh
  source "$_SSH_DIR/../output.sh"
  out_init auto
  OUT_VERBOSE=1
  rec=$(check_ssh adhoc "ssh $1" "$1" no "example hint")
  out_record "$rec"
  echo
  echo "raw:  ${rec//$REC_SEP/ | }"
  echo "json: $(record_to_json "$rec")"
fi
