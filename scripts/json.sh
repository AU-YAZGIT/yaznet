#!/usr/bin/env bash
# json.sh - the machine-readable run report (--json now, export later).
#
# API
#   json_document PASS WARN FAIL SKIP CRIT_FAILED EXIT_CODE [SCOPE]
#       Prints ONE JSON document on stdout. SCOPE is "all" or a category name.
#       It reads RUN_RECORDS, the V_* verdict arrays, ENV_* and NETID_*, so
#       verdicts_compute and netid_collect must have run before it.
#
# Shape
#   {
#     "yaznet": "0.1.0", "generated": "2026-12-10T06:36:16+03:00", "scope": "all",
#     "environment": {os, os_version, wsl, interface},
#     "network":     {name, media, wsl_mode, fingerprint, source,
#                     local_time, policy_hours},
#     "summary":     {pass, warn, fail, skip, critical_failed},
#     "records":  [ one object per check, in run order ],
#     "verdicts": [ one object per category ],
#     "exit_code": 0
#   }
#   Values that are not known are null.
#
# Privacy: hostname, local IP and username are never written. Neither are the
# raw gateway and DNS addresses or the gateway subnet: the fingerprint (a hash
# of them) is what lets results from the same network be grouped.
# The network name (SSID) IS included, as in the architecture's export list.
#
# The document is valid JSON laid out for reading: one record per line.

if [[ -n ${_YAZNET_JSON_LOADED:-} ]]; then return 0; fi
_YAZNET_JSON_LOADED=1

_J_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=record.sh
source "$_J_DIR/record.sh"
# shellcheck source=verdicts.sh
source "$_J_DIR/verdicts.sh"

# ---------------------------------------------------------------- helpers

_j_str() {   # VALUE -> REPLY: JSON string; control characters become spaces
  local s=${1//[[:cntrl:]]/ }
  _rec_jstr "$s"
}

_j_strn() {   # VALUE -> REPLY: JSON string, or null when empty
  if [[ -z $1 ]]; then REPLY=null; else _j_str "$1"; fi
}

_j_now() {   # -> REPLY: ISO 8601 local time with a +hh:mm offset
  REPLY=$(date -Iseconds 2>/dev/null)
  [[ -n $REPLY ]] && return 0
  local t
  t=$(date '+%Y-%m-%dT%H:%M:%S%z')
  REPLY="${t:0:${#t}-2}:${t: -2}"
}

# ---------------------------------------------------------------- document

json_document() {
  local pass=${1:-0} warn=${2:-0} fail=${3:-0} skip=${4:-0} crit=${5:-0} rc=${6:-0}
  local scope=${7:-all}
  local i last e

  printf '{\n'
  _j_str "${YAZNET_VERSION:-unknown}"; printf '  "yaznet": %s,\n' "$REPLY"
  _j_now; _j_str "$REPLY";             printf '  "generated": %s,\n' "$REPLY"
  _j_str "$scope";                     printf '  "scope": %s,\n' "$REPLY"

  _j_strn "${ENV_OS_NAME:-}";           e="\"os\": $REPLY"
  _j_strn "${ENV_OS_VERSION:-}";        e+=", \"os_version\": $REPLY"
  _j_strn "${ENV_WSL_VERSION:-}";       e+=", \"wsl\": $REPLY"
  _j_strn "${ENV_NETWORK_INTERFACE:-}"; e+=", \"interface\": $REPLY"
  printf '  "environment": {%s},\n' "$e"

  _j_strn "${NETID_NAME:-}";        e="\"name\": $REPLY"
  _j_strn "${NETID_MEDIA:-}";       e+=", \"media\": $REPLY"
  _j_strn "${NETID_WSL_MODE:-}";    e+=", \"wsl_mode\": $REPLY"
  _j_strn "${NETID_FINGERPRINT:-}"; e+=", \"fingerprint\": $REPLY"
  _j_strn "${NETID_SOURCE:-}";      e+=", \"source\": $REPLY"
  _j_strn "${NETID_TIME:-}";        e+=", \"local_time\": $REPLY"
  _j_strn "${NETID_HOURS:-}";       e+=", \"policy_hours\": $REPLY"
  printf '  "network": {%s},\n' "$e"

  printf '  "summary": {"pass": %d, "warn": %d, "fail": %d, "skip": %d, "critical_failed": %d},\n' \
    "$pass" "$warn" "$fail" "$skip" "$crit"

  printf '  "records": [\n'
  last=$((${#RUN_RECORDS[@]} - 1))
  for i in "${!RUN_RECORDS[@]}"; do
    e=$(record_to_json "${RUN_RECORDS[i]}")
    if ((i < last)); then printf '    %s,\n' "$e"; else printf '    %s\n' "$e"; fi
  done
  printf '  ],\n'

  printf '  "verdicts": [\n'
  last=$((${#V_CATEGORY[@]} - 1))
  for i in "${!V_CATEGORY[@]}"; do
    e=$(verdict_to_json "$i")
    if ((i < last)); then printf '    %s,\n' "$e"; else printf '    %s\n' "$e"; fi
  done
  printf '  ],\n'

  printf '  "exit_code": %d\n}\n' "$rc"
}
