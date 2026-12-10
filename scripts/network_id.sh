#!/usr/bin/env bash
# network_id.sh - which network is this? Name, WSL mode, fingerprint, time.
#
# API
#   netid_collect [SCHEDULE]  fill the NETID_* variables (never fails).
#                             SCHEDULE is the ON_HOURS value from [meta].
#   netid_display             print the "Network" block
#
# Why Windows is asked on WSL: inside WSL the gateway and DNS server belong to
# WSL's own virtual network, so they say nothing about the network you are on.
# The real ones come from the Windows host, through one powershell.exe call.
#   - The name is the Windows connection profile name. On Wi-Fi this is
#     normally the SSID (Windows may add a suffix such as " 2"). netsh is not
#     used: recent Windows 11 only lets it read the SSID with location on.
#   - If Windows cannot be asked, name and fingerprint stay empty. WSL's
#     virtual values are never used as a substitute.
# Native Linux uses its own gateway and DNS, and has no network name.
#
# Fingerprint: 12 hex digits of sha256 over the gateway's /24 and the sorted
# DNS servers. It is a grouping hint, not proof: two home routers with the same
# addresses match, and a large campus Wi-Fi may have several.
#
# ON_HOURS format: "Mon-Fri 08:30-17:30", several entries separated by commas.
#
# Overrides (mainly for tests): YAZNET_POWERSHELL, YAZNET_WIN_TIMEOUT (8 s).
#
# Direct use:  bash scripts/network_id.sh          the Network block
#              bash scripts/network_id.sh --raw    what Windows answered

_NI_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=environment.sh
declare -F detect_environment >/dev/null || source "$_NI_DIR/environment.sh"

NETID_NAME=""          # network name (SSID on Wi-Fi)
NETID_MEDIA=""         # wifi | wired | ""
NETID_WSL_MODE=""      # nat | mirrored | ... | ""
NETID_GATEWAY_NET=""   # e.g. 192.168.1.0/24
NETID_DNS=()
NETID_FINGERPRINT=""
NETID_SOURCE="none"    # windows | linux | none
NETID_TIME=""
NETID_HOURS=""         # on-hours | off-hours | invalid | "" (no schedule)

# Passed to PowerShell as ONE line, so every statement ends with ";". Only
# single quotes are used: double quotes tend to get lost on the way to Windows.
read -r -d '' _NETID_PS <<'PS'
$ErrorActionPreference = 'SilentlyContinue';
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8;
$r = Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1;
if ($r) {
  $i = $r.ifIndex;
  'gateway=' + $r.NextHop;
  (Get-DnsClientServerAddress -InterfaceIndex $i -AddressFamily IPv4).ServerAddresses | ForEach-Object { 'dns=' + $_ };
  'media=' + (Get-NetAdapter -InterfaceIndex $i).PhysicalMediaType;
  'profile=' + (Get-NetConnectionProfile -InterfaceIndex $i).Name;
};
exit 0;
PS
_NETID_PS=${_NETID_PS//$'\n'/ }

# ---------------------------------------------------------------- Windows

_netid_find_powershell() {   # -> REPLY
  if [[ -n ${YAZNET_POWERSHELL:-} ]]; then
    REPLY=$YAZNET_POWERSHELL
  else
    # Not on PATH when WSL is set not to append the Windows PATH.
    REPLY=$(command -v powershell.exe 2>/dev/null) ||
      REPLY=/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
  fi
  [[ -x $REPLY ]]
}

# Prints Windows' answer as key=value lines. Prints nothing on any failure.
_netid_ask_windows() {
  local out
  _netid_find_powershell || return 1
  command -v timeout >/dev/null 2>&1 || return 1
  # </dev/null: Windows programs would otherwise swallow our stdin.
  out=$(timeout -k 2 "${YAZNET_WIN_TIMEOUT:-8}" "$REPLY" -NoProfile -NonInteractive \
    -Command "$_NETID_PS" 2>/dev/null </dev/null)
  printf '%s\n' "${out//$'\r'/}"
}

# Fills NETID_NAME, NETID_MEDIA, NETID_DNS and the caller's local "gw".
_netid_parse_windows() {   # RAW
  local line value
  while IFS= read -r line; do
    [[ $line == *=* ]] || continue
    value=${line#*=}
    value=${value//[[:cntrl:]]/}   # a network name is untrusted text
    case ${line%%=*} in
      gateway) gw=$value ;;
      dns)     if [[ -n $value ]]; then NETID_DNS+=("$value"); fi ;;
      profile) NETID_NAME=$value ;;
      media)
        case $value in
          *802.11*) NETID_MEDIA=wifi ;;
          802.3)    NETID_MEDIA=wired ;;
        esac
        ;;
    esac
  done <<<"$1"
}

# ---------------------------------------------------------------- pure helpers

_netid_subnet() {   # IPV4 -> REPLY "a.b.c.0/24"
  REPLY=""
  [[ $1 =~ ^([0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3})\.[0-9]{1,3}$ && $1 != 0.0.0.0 ]] || return 1
  REPLY="${BASH_REMATCH[1]}.0/24"
}

_netid_fingerprint() {   # SUBNET DNS... -> REPLY
  local net=$1 list sum
  shift
  REPLY=""
  [[ -n $net && $# -gt 0 ]] || return 1
  command -v sha256sum >/dev/null 2>&1 || return 1
  list=$(printf '%s\n' "$@" | LC_ALL=C sort -u)
  sum=$(printf 'gw=%s;dns=%s' "$net" "${list//$'\n'/,}" | sha256sum)
  REPLY=${sum:0:12}
}

_netid_day() {   # Mon..Sun -> REPLY 1..7
  case ${1,,} in
    mon) REPLY=1 ;; tue) REPLY=2 ;; wed) REPLY=3 ;; thu) REPLY=4 ;;
    fri) REPLY=5 ;; sat) REPLY=6 ;; sun) REPLY=7 ;;
    *) return 1 ;;
  esac
}

# netid_hours SCHEDULE DAY(1=Mon..7) HHMM -> REPLY
netid_hours() {
  local schedule=$1 day=$2 now=$((10#$3))
  local entry first last from to inside=0
  local -a entries
  local re='^[[:space:]]*([A-Za-z]{3})(-([A-Za-z]{3}))?[[:space:]]+([0-2][0-9]):([0-5][0-9])-([0-2][0-9]):([0-5][0-9])[[:space:]]*$'

  REPLY=""
  [[ -n ${schedule//[[:space:]]/} ]] || return 0

  IFS=',' read -r -a entries <<<"$schedule"
  for entry in "${entries[@]}"; do
    if [[ ! $entry =~ $re ]]; then REPLY=invalid; return 0; fi
    from=$((10#${BASH_REMATCH[4]}${BASH_REMATCH[5]}))
    to=$((10#${BASH_REMATCH[6]}${BASH_REMATCH[7]}))
    _netid_day "${BASH_REMATCH[1]}" || { REPLY=invalid; return 0; }
    first=$REPLY
    last=$first
    if [[ -n ${BASH_REMATCH[3]} ]]; then
      _netid_day "${BASH_REMATCH[3]}" || { REPLY=invalid; return 0; }
      last=$REPLY
    fi
    if ((from >= to)); then REPLY=invalid; return 0; fi
    if ((first <= last ? (day >= first && day <= last) : (day >= first || day <= last))); then
      if ((now >= from && now < to)); then inside=1; fi
    fi
  done

  REPLY=off-hours
  if ((inside)); then REPLY=on-hours; fi
  return 0
}

# ---------------------------------------------------------------- collect

netid_collect() {   # [SCHEDULE]
  local raw="" gw="" day hhmm

  [[ $ENV_DETECTED == true ]] || detect_environment

  NETID_NAME="" NETID_MEDIA="" NETID_WSL_MODE="" NETID_GATEWAY_NET=""
  NETID_DNS=() NETID_FINGERPRINT="" NETID_SOURCE=none

  if [[ $ENV_IS_WSL == true ]]; then
    if command -v wslinfo >/dev/null 2>&1; then
      NETID_WSL_MODE=$(wslinfo --networking-mode 2>/dev/null </dev/null)
      NETID_WSL_MODE=${NETID_WSL_MODE//[[:space:]]/}
    fi
    raw=$(_netid_ask_windows)
    if [[ $'\n'$raw == *$'\n'gateway=* ]]; then
      NETID_SOURCE=windows
      _netid_parse_windows "$raw"
    fi
  else
    NETID_SOURCE=linux
    gw=$ENV_DEFAULT_GATEWAY
    NETID_DNS=("${ENV_DNS_SERVERS[@]}")
  fi

  if _netid_subnet "$gw"; then NETID_GATEWAY_NET=$REPLY; fi
  if _netid_fingerprint "$NETID_GATEWAY_NET" "${NETID_DNS[@]}"; then NETID_FINGERPRINT=$REPLY; fi

  NETID_TIME=$(date '+%Y-%m-%d %H:%M %z')
  read -r day hhmm <<<"$(date '+%u %H%M')"
  netid_hours "${1:-}" "$day" "$hhmm"
  NETID_HOURS=$REPLY
  return 0
}

# ---------------------------------------------------------------- display

_netid_line() { printf '  %-18s %s\n' "$1" "$2"; }

netid_display() {
  local label="Network name:"
  [[ $NETID_MEDIA == wifi ]] && label="SSID:"

  printf 'Network\n'
  if [[ -n $NETID_NAME ]]; then _netid_line "$label" "$NETID_NAME"; fi
  if [[ -n $NETID_WSL_MODE ]]; then _netid_line "WSL networking:" "$NETID_WSL_MODE"; fi

  if [[ -n $NETID_FINGERPRINT ]]; then
    _netid_line "Fingerprint:" "$NETID_FINGERPRINT"
  elif [[ $NETID_SOURCE == none ]]; then
    _netid_line "Fingerprint:" "unavailable (could not ask Windows for the real network)"
  else
    _netid_line "Fingerprint:" "unavailable"
  fi
  if [[ -n $NETID_GATEWAY_NET ]]; then _netid_line "Gateway network:" "$NETID_GATEWAY_NET"; fi
  if ((${#NETID_DNS[@]} > 0)); then _netid_line "Upstream DNS:" "${NETID_DNS[*]}"; fi

  _netid_line "Local time:" "$NETID_TIME"
  case $NETID_HOURS in
    on-hours|off-hours) _netid_line "Policy hours:" "$NETID_HOURS" ;;
    invalid) _netid_line "Policy hours:" "unknown (check ON_HOURS in targets.conf)" ;;
  esac
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  case ${1:-} in
    --raw)
      raw=$(_netid_ask_windows)
      printf '%s\n' "${raw:-(no answer: no powershell.exe, interop off, or timed out)}"
      ;;
    "")
      # shellcheck source=targets.sh
      source "$_NI_DIR/targets.sh"
      targets_load "$(targets_resolve_file)"
      netid_collect "${META[ON_HOURS]:-}"
      netid_display
      ;;
    *)
      echo "usage: bash scripts/network_id.sh [--raw]" >&2
      exit 2
      ;;
  esac
fi
