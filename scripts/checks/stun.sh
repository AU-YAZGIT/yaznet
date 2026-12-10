#!/usr/bin/env bash
# checks/stun.sh - does a UDP request to a STUN server get a reply?
#
# Follows the check interface documented in checks/tcp.sh:
#   check_stun CATEGORY NAME TARGET CRITICAL HINT
#   prints exactly one record, returns 0, timeout from $YAZNET_TIMEOUT.
#
# TARGET is host:port, e.g. 51.12.248.128:3478
#
# Method: a 20-byte STUN Binding Request is sent up to 3 times (a single UDP
# packet can simply get lost); the timeout is shared between the attempts.
# Primary: bash /dev/udp with dd and od. Fallback: a python3 socket.
# YAZNET_STUN_METHOD=bash|python3 forces one of them (used by the tests).
#
# ASSUMPTION (architecture 6.2): any reply counts. The detail says what kind of
# reply it was, so this can be tightened once the real server has been probed.
#
# Privacy: a STUN reply carries your public IP address. It is never decoded,
# printed or stored.
#
# Result mapping
#   any reply                 PASS  detail shows reply kind, size, attempt
#   silence or rejection      FAIL  UDP_NO_REPLY
#   name does not resolve     FAIL  DNS_NXDOMAIN / DNS_TIMEOUT
#   no way to send UDP        SKIP  TOOL_MISSING
#
# Direct use:  bash scripts/checks/stun.sh 51.12.248.128:3478

_STUN_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=../record.sh
source "$_STUN_DIR/../record.sh"

_STUN_TRIES=3

# Both probe programs take: ADDRESS PORT WAIT_PER_ATTEMPT TRIES
# and report the same way:
#   exit 0   last line "ATTEMPT TXID_HEX REPLY_HEX"
#   exit 10  could not open the socket
#   exit 11  no reply to any attempt
#   exit 12  an error came back instead of a reply
#   exit 13  local send or read failure (last line says what)

_STUN_SH='
exec 3<>"/dev/udp/$1/$2" || exit 10

# Binding Request: type 0x0001, length 0, magic cookie, 12 random bytes.
req="\x00\x01\x00\x00\x21\x12\xa4\x42"
txid=""
for ((i = 0; i < 12; i++)); do
  printf -v b "%02x" $((RANDOM % 256))
  req+="\x$b"
  txid+=$b
done

for ((n = 1; n <= $4; n++)); do
  # dd collects all 20 bytes and writes them once: one write, one datagram.
  # (printf alone would split the packet at any 0x0a byte.)
  err=$(printf "%b" "$req" | LC_ALL=C dd bs=20 count=1 iflag=fullblock status=none 2>&1 >&3)
  if (($? != 0)); then
    ((n > 1)) && exit 12
    echo "send failed: ${err##*: }"
    exit 13
  fi
  # A single read returns one whole datagram.
  got=$(timeout "$3" dd bs=2048 count=1 status=none <&3 2>/dev/null | od -An -v -tx1
        echo "rc=${PIPESTATUS[0]}")
  case ${got##*rc=} in
    0)       hex=${got%rc=*}
             echo "$n $txid ${hex//[[:space:]]/}"
             exit 0 ;;
    124|137) ;;
    1)       exit 12 ;;
    *)       echo "read failed (exit ${got##*rc=})"
             exit 13 ;;
  esac
done
exit 11
'

_STUN_PY='
import os, socket, sys
host, port = sys.argv[1], int(sys.argv[2])
wait, tries = float(sys.argv[3]), int(sys.argv[4])
req = bytes.fromhex("000100002112a442") + os.urandom(12)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(wait)
try:
    s.connect((host, port))
except OSError as e:
    print(e.strerror or e)
    sys.exit(10)
for n in range(1, tries + 1):
    try:
        s.send(req)
    except ConnectionRefusedError:
        sys.exit(12)
    except OSError as e:
        print("send failed: %s" % (e.strerror or e))
        sys.exit(13)
    try:
        data = s.recv(2048)
    except socket.timeout:
        continue
    except OSError:
        sys.exit(12)
    print(n, req[8:].hex(), data.hex())
    sys.exit(0)
sys.exit(11)
'

# Relies on the caller's locals: category name target crit hint start.
_stun_emit() {   # STATUS DETAIL REASON
  local ms
  rec_now_ms; ms=$((REPLY - start))
  record_emit "$1" "$category" "$name" stun "$target" "$crit" "$2" "$3" "$hint" "$ms"
}

# Seconds ("5" or "2.5") -> wait per attempt, with 3 decimals, in REPLY.
# Never below 0.1, because `timeout 0` would mean "no timeout".
_stun_wait() {   # TOTAL_SECONDS
  local int=${1%%.*} frac="" ms
  if [[ $1 == *.* ]]; then frac=${1#*.}; fi
  frac=${frac}000
  ms=$(( (10#$int * 1000 + 10#${frac:0:3}) / _STUN_TRIES ))
  if ((ms < 100)); then ms=100; fi
  printf -v REPLY '%d.%03d' $((ms / 1000)) $((ms % 1000))
}

# These two set the caller's rc and out. rc=20 means "method not available".
_stun_try_bash() {
  if ! command -v dd >/dev/null 2>&1 || ! command -v od >/dev/null 2>&1; then
    rc=20
    return
  fi
  out=$(timeout -k 1 "$guard" bash -c "$_STUN_SH" _ "$addr" "$port" "$each" "$_STUN_TRIES" 2>&1)
  rc=$?
  # A bash built without /dev/udp treats the path as a missing file.
  if ((rc == 10)) && [[ $out == *"No such file or directory"* ]]; then rc=20; fi
}

_stun_try_python() {
  if ! command -v python3 >/dev/null 2>&1; then
    rc=20
    return
  fi
  out=$(timeout -k 1 "$guard" python3 -c "$_STUN_PY" "$addr" "$port" "$each" "$_STUN_TRIES" 2>&1)
  rc=$?
}

check_stun() {
  local category=$1 name=$2 target=$3 crit=$4 hint=${5:-}
  local t=${YAZNET_TIMEOUT:-5}
  local host port addr start each guard msg rc=0 out=""
  local attempt txid hex size kind
  local re_target='^([^:]+):([0-9]{1,5})$'
  local re_ip4='^[0-9]+(\.[0-9]+){3}$'

  rec_now_ms; start=$REPLY
  [[ $t =~ ^[0-9]+([.][0-9]+)?$ ]] || t=5

  if [[ ! $target =~ $re_target ]] || ((10#${BASH_REMATCH[2]} < 1 || 10#${BASH_REMATCH[2]} > 65535)); then
    _stun_emit SKIP "bad target '$target', expected host:port" CONFIG_ERROR
    return 0
  fi
  host=${BASH_REMATCH[1]}
  port=$((10#${BASH_REMATCH[2]}))

  if ! command -v timeout >/dev/null 2>&1; then
    _stun_emit SKIP "'timeout' (coreutils) is not installed" TOOL_MISSING
    return 0
  fi

  # Resolve to IPv4 first, so DNS failures are reported as DNS failures. UDP
  # gives no sign that an IPv6 route is broken, so IPv4 is used on purpose.
  addr=$host
  if [[ ! $host =~ $re_ip4 ]] && command -v getent >/dev/null 2>&1; then
    out=$(timeout -k 1 "$t" getent ahostsv4 "$host" 2>/dev/null)
    rc=$?
    case $rc in
      0)       addr=${out%%[[:space:]]*} ;;
      2)       _stun_emit FAIL "name '$host' not found" DNS_NXDOMAIN; return 0 ;;
      124|137) _stun_emit FAIL "resolver did not answer within ${t}s" DNS_TIMEOUT; return 0 ;;
      *)       _stun_emit FAIL "resolver error (getent exit $rc)" DNS_TIMEOUT; return 0 ;;
    esac
  fi

  _stun_wait "$t"; each=$REPLY
  guard=$((10#${t%%.*} + 3))   # safety net around the whole probe

  case ${YAZNET_STUN_METHOD:-auto} in
    bash)    _stun_try_bash ;;
    python3) _stun_try_python ;;
    *)       _stun_try_bash
             if ((rc == 20)); then _stun_try_python; fi ;;
  esac

  case $rc in
    0)
      msg=${out##*$'\n'}
      read -r attempt txid hex <<<"$msg"
      size=$((${#hex} / 2))
      kind="reply that is not an answer to our request"
      # Bytes 8-19 of a STUN message echo the request's transaction ID.
      if [[ ${hex:16:24} == "$txid" ]]; then
        case ${hex:0:4} in
          0101) kind="STUN binding success" ;;
          0111) kind="STUN error response" ;;
          *)    kind="STUN message of type 0x${hex:0:4}" ;;
        esac
      fi
      _stun_emit PASS "$kind, $size bytes (attempt $attempt of $_STUN_TRIES)" ""
      ;;
    11)
      _stun_emit FAIL "no reply to $_STUN_TRIES requests within ${t}s" UDP_NO_REPLY
      ;;
    12)
      _stun_emit FAIL "rejected: an error came back instead of a reply (usually port unreachable)" UDP_NO_REPLY
      ;;
    20)
      _stun_emit SKIP "no way to send UDP here (needs bash /dev/udp or python3)" TOOL_MISSING
      ;;
    124|137)
      _stun_emit FAIL "no reply within ${guard}s" UDP_NO_REPLY
      ;;
    *)
      msg=${out##*$'\n'}
      msg=${msg##*: }
      _stun_emit FAIL "could not probe: ${msg:-exit $rc}" UDP_NO_REPLY
      ;;
  esac
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  if [[ -z ${1:-} ]]; then
    echo "usage: bash scripts/checks/stun.sh host:port" >&2
    exit 2
  fi
  # shellcheck source=../output.sh
  source "$_STUN_DIR/../output.sh"
  out_init auto
  OUT_VERBOSE=1
  rec=$(check_stun adhoc "stun $1" "$1" no "example hint")
  out_record "$rec"
  echo
  echo "raw:  ${rec//$REC_SEP/ | }"
  echo "json: $(record_to_json "$rec")"
fi
