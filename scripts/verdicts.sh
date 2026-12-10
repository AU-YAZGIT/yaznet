#!/usr/bin/env bash
# verdicts.sh - turn a run's records into per-category conclusions and hints.
#
# Library use (from main.sh, after the run):
#   verdicts_compute          reads RUN_RECORDS, fills V_CATEGORY V_STATUS
#                             V_SUMMARY V_ADVICE (parallel arrays, run order)
#   verdicts_render           prints the verdict block (plain text)
#   verdict_to_json INDEX     one JSON object (for --json / export later)
#
# Statuses
#   OK        everything that ran passed
#   PARTIAL   something fails, but a workaround that works is known, or only
#             non-critical checks failed, or checks passed with warnings
#   FAIL      a critical check fails and no working alternative was found
#   UNKNOWN   nothing could be checked (all skipped)
#
# Honesty rule (architecture 3.6): a failed probe is not proof of filtering.
# Specific rules (git, apt) only say "points to filtering" when a comparison
# supports it, i.e. the same service answers on another port or scheme. Every
# other case gets a plain statement of what failed, and nothing more.
#
# Rules are keyed on what a record measured (type + port or scheme), never on
# its display name, so renaming a target in targets.conf does not break them.
# All rules live in this one file so they can be tuned as real data comes in.

if [[ -n ${_YAZNET_VERDICTS_LOADED:-} ]]; then return 0; fi
_YAZNET_VERDICTS_LOADED=1

_V_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=record.sh
source "$_V_DIR/record.sh"

declare -ga V_CATEGORY=() V_STATUS=() V_SUMMARY=() V_ADVICE=()

# Parsed copy of the records being judged (parallel arrays).
declare -ga VR_STATUS=() VR_CATEGORY=() VR_NAME=() VR_TYPE=() VR_TARGET=() \
            VR_CRIT=() VR_DETAIL=() VR_REASON=() VR_HINT=()

# Working variables shared by the rule functions (bash dynamic scope).
CI=()                  # indices into VR_* for the category being judged
G_STATUS="" G_SUMMARY="" G_ADVICE="" G_SKIP=""

# ---------------------------------------------------------------- helpers

_v_host() {   # TARGET -> REPLY: host part of host:port or scheme://host[:port]/...
  local s=$1
  s=${s#*://}; s=${s%%[/?#]*}; s=${s%%:*}
  REPLY=$s
}

_v_port() {   # TARGET -> REPLY: explicit port, else the scheme default, else ""
  local s=$1 scheme=""
  if [[ $s == *://* ]]; then scheme=${s%%://*}; s=${s#*://}; fi
  s=${s%%[/?#]*}
  if [[ $s == *:* ]]; then REPLY=${s##*:}
  elif [[ $scheme == https ]]; then REPLY=443
  elif [[ $scheme == http ]]; then REPLY=80
  else REPLY=""
  fi
}

# ---------------------------------------------------------------- generic rule

# Works for any category. Always runs first; specific rules may override.
_v_generic() {
  local i r total=${#CI[@]}
  local n_pass=0 n_warn=0 n_fail=0 n_skip=0 crit_fail=0
  local fails="" warns="" skips="" advice=""

  for i in "${CI[@]}"; do
    r=${VR_REASON[i]}
    case ${VR_STATUS[i]} in
      PASS) n_pass=$((n_pass + 1)) ;;
      WARN) n_warn=$((n_warn + 1)); warns+="${VR_NAME[i]}${r:+ ($r)}, " ;;
      FAIL)
        n_fail=$((n_fail + 1))
        fails+="${VR_NAME[i]}${r:+ ($r)}, "
        [[ ${VR_CRIT[i]} == yes ]] && crit_fail=$((crit_fail + 1))
        [[ -n ${VR_HINT[i]} ]] && advice+="${VR_NAME[i]}: ${VR_HINT[i]}"$'\n'
        ;;
      *) n_skip=$((n_skip + 1)); skips+="${VR_NAME[i]}, " ;;
    esac
  done
  fails=${fails%, }; warns=${warns%, }; skips=${skips%, }

  G_ADVICE=${advice%$'\n'}
  G_SKIP=""
  ((n_skip > 0)) && G_SKIP="Not checked: $skips."

  if ((n_pass + n_warn + n_fail == 0)); then
    G_STATUS=UNKNOWN
    G_SUMMARY="Nothing could be checked."
  elif ((n_fail > 0)); then
    G_STATUS=PARTIAL
    ((crit_fail > 0)) && G_STATUS=FAIL
    G_SUMMARY="$n_pass of $((n_pass + n_warn + n_fail)) checks passed. Failed: $fails."
  elif ((n_warn > 0)); then
    G_STATUS=PARTIAL
    G_SUMMARY="Works, with warnings: $warns."
  else
    G_STATUS=OK
    G_SUMMARY="All checks passed ($n_pass)."
    ((n_skip > 0)) && G_SUMMARY="All checks that ran passed ($n_pass)."
  fi
  : "$total"
}

# ---------------------------------------------------------------- git rule

# Needs an SSH check on port 22 and one on port 443 (HTTPS is used if present).
# Returns 1 (leaving the generic verdict) when it does not apply.
_v_git() {
  local i port h="" s22="" s443=""
  for i in "${CI[@]}"; do
    _v_port "${VR_TARGET[i]}"; port=$REPLY
    if [[ ${VR_TYPE[i]} == http && ${VR_TARGET[i]} == https://* && -z $h ]]; then h=$i
    elif [[ ${VR_TYPE[i]} == ssh && $port == 22 && -z $s22 ]]; then s22=$i
    elif [[ ${VR_TYPE[i]} == ssh && $port == 443 && -z $s443 ]]; then s443=$i
    fi
  done
  [[ -n $s22 && -n $s443 ]] || return 1

  local st22=${VR_STATUS[s22]} st443=${VR_STATUS[s443]} sth=""
  local r22=${VR_REASON[s22]:-error} r443=${VR_REASON[s443]:-error}
  [[ $st22 == PASS || $st22 == FAIL ]] || return 1
  [[ $st443 == PASS || $st443 == FAIL ]] || return 1
  [[ -n $h ]] && sth=${VR_STATUS[h]}

  local https_txt=""
  case $sth in
    PASS) https_txt="HTTPS works. " ;;
    FAIL) https_txt="HTTPS failed (${VR_REASON[h]:-error}). " ;;
  esac

  local h22 h443 why pts
  _v_host "${VR_TARGET[s22]}";  h22=$REPLY
  _v_host "${VR_TARGET[s443]}"; h443=$REPLY

  if [[ $st22 == PASS ]]; then
    G_STATUS=OK
    [[ $sth == FAIL ]] && G_STATUS=PARTIAL
    G_SUMMARY="${https_txt}SSH on port 22 works."
    [[ $st443 == PASS ]] && G_SUMMARY+=" SSH on port 443 works too."
    return 0
  fi

  if [[ $st443 == PASS ]]; then
    G_STATUS=PARTIAL
    if [[ $r22 == DNS_* ]]; then
      G_SUMMARY="${https_txt}SSH to $h22 failed at name resolution ($r22), so this is not a port problem. SSH to $h443 on port 443 works."
      G_ADVICE="Check this network's DNS (see the environment block), or use $h443 directly."
      return 0
    fi
    pts="a problem specific to port 22"
    case $r22 in
      TCP_TIMEOUT)    why="gets no answer (packets are silently dropped)"; pts="port-22 filtering" ;;
      TCP_REFUSED)    why="is actively rejected"; pts="port-22 filtering" ;;
      BANNER_MISSING) why="opens but is dropped before the SSH banner"; pts="protocol-aware filtering of SSH on port 22" ;;
      *)              why="failed ($r22)" ;;
    esac
    G_SUMMARY="${https_txt}SSH on port 22 $why, but SSH on port 443 works. This points to $pts."
    G_ADVICE="Make git use SSH over port 443. Add this to ~/.ssh/config:"$'\n'
    G_ADVICE+="  Host $h22"$'\n'"    HostName $h443"$'\n'"    Port 443"$'\n'"    User git"
    return 0
  fi

  # Both SSH checks failed.
  if [[ $sth == PASS ]]; then
    G_STATUS=PARTIAL
    G_SUMMARY="HTTPS works, but SSH failed on both port 22 ($r22) and port 443 ($r443). That is not enough to say what is blocking SSH."
    G_ADVICE="Use HTTPS remotes instead: git remote set-url origin https://$h22/OWNER/REPO.git"$'\n'
    G_ADVICE+="(GitHub needs a personal access token over HTTPS, not a password.)"
  elif [[ $sth == FAIL ]]; then
    G_STATUS=FAIL
    G_SUMMARY="Nothing about this Git host is reachable: HTTPS, SSH on port 22 and SSH on port 443 all failed. That looks like a general connectivity or DNS problem, not selective filtering."
    G_ADVICE="Check basic connectivity and DNS first (yaznet env)."
  else
    G_STATUS=FAIL
    G_SUMMARY="SSH failed on both port 22 ($r22) and port 443 ($r443)."
  fi
  return 0
}

# ---------------------------------------------------------------- apt rule

# Needs an http:// and an https:// check (the mirror on port 80 and over TLS).
_v_apt() {
  local i p="" s=""
  for i in "${CI[@]}"; do
    [[ ${VR_TYPE[i]} == http ]] || continue
    if [[ ${VR_TARGET[i]} == http://* && -z $p ]]; then p=$i
    elif [[ ${VR_TARGET[i]} == https://* && -z $s ]]; then s=$i
    fi
  done
  [[ -n $p && -n $s ]] || return 1

  local stp=${VR_STATUS[p]} sts=${VR_STATUS[s]}
  local rp=${VR_REASON[p]:-error} rs=${VR_REASON[s]:-error}
  [[ $stp == PASS || $stp == FAIL ]] || return 1
  [[ $sts == PASS || $sts == FAIL ]] || return 1

  local hp hs why note
  _v_host "${VR_TARGET[p]}"; hp=$REPLY
  _v_host "${VR_TARGET[s]}"; hs=$REPLY

  if [[ $stp == PASS && $sts == PASS ]]; then
    G_STATUS=OK
    G_SUMMARY="Mirror reachable on port 80 and over HTTPS."

  elif [[ $stp == FAIL && $sts == PASS ]]; then
    G_STATUS=PARTIAL
    case $rp in
      TCP_TIMEOUT)    why="gets no answer on port 80 (packets are silently dropped)" ;;
      TCP_REFUSED)    why="is actively rejected on port 80" ;;
      BANNER_MISSING) why="connects on port 80 but the request is dropped" ;;
      DNS_*)          why="failed at name resolution ($rp)" ;;
      *)              why="failed on port 80 ($rp)" ;;
    esac
    if [[ $rp == DNS_* ]]; then
      note="A DNS failure says nothing about port 80, so this comparison is not conclusive."
    elif [[ $hp == "$hs" ]]; then
      note="Same host, only the scheme and port differ: this points to port-80 filtering."
    else
      note="These are different hostnames ($hp and $hs), so this does not prove port 80 is filtered."
    fi
    G_SUMMARY="$hp $why, but the HTTPS mirror works. $note"
    G_ADVICE="Switch apt to HTTPS mirrors (yaznet changes nothing for you):"$'\n'
    G_ADVICE+="  in /etc/apt/sources.list.d/ubuntu.sources (or /etc/apt/sources.list)"$'\n'
    G_ADVICE+="  replace  http://$hp  with  https://$hp"

  elif [[ $stp == PASS && $sts == FAIL ]]; then
    G_STATUS=PARTIAL
    if [[ $rs == TLS_INTERCEPT ]]; then
      G_SUMMARY="HTTP on port 80 works, but HTTPS shows an unexpected certificate issuer. This suggests TLS interception; see the check detail."
    else
      G_SUMMARY="HTTP on port 80 works, but HTTPS fails ($rs)."
    fi
    G_ADVICE="apt can keep using HTTP, because it verifies package signatures itself."$'\n'
    G_ADVICE+="Tools that need HTTPS (git, curl, pip) may be affected."

  else
    G_STATUS=FAIL
    if [[ $rp == DNS_* && $rs == DNS_* ]]; then
      G_SUMMARY="Name resolution failed for the Ubuntu mirror ($rp / $rs). This looks like a DNS problem, not port filtering."
      G_ADVICE="Check this network's DNS (see the environment block)."
    else
      G_SUMMARY="No Ubuntu mirror answered on port 80 ($rp) or over HTTPS ($rs)."
      G_ADVICE="Ask the organizers whether a local mirror or an offline package set is available."
    fi
  fi
  return 0
}

# ---------------------------------------------------------------- compute

verdicts_compute() {
  local rec i c seen=" "
  local -a cats=()

  V_CATEGORY=(); V_STATUS=(); V_SUMMARY=(); V_ADVICE=()
  VR_STATUS=(); VR_CATEGORY=(); VR_NAME=(); VR_TYPE=(); VR_TARGET=()
  VR_CRIT=(); VR_DETAIL=(); VR_REASON=(); VR_HINT=()

  for rec in "${RUN_RECORDS[@]}"; do
    record_parse "$rec"
    VR_STATUS+=("$REC_STATUS");     VR_CATEGORY+=("$REC_CATEGORY")
    VR_NAME+=("$REC_NAME");         VR_TYPE+=("$REC_TYPE")
    VR_TARGET+=("$REC_TARGET");     VR_CRIT+=("$REC_CRITICAL")
    VR_DETAIL+=("$REC_DETAIL");     VR_REASON+=("$REC_REASON")
    VR_HINT+=("$REC_HINT")
  done

  for i in "${!VR_CATEGORY[@]}"; do
    c=${VR_CATEGORY[i]}
    if [[ $seen != *" $c "* ]]; then seen+="$c "; cats+=("$c"); fi
  done

  for c in "${cats[@]}"; do
    CI=()
    for i in "${!VR_CATEGORY[@]}"; do
      [[ ${VR_CATEGORY[i]} == "$c" ]] && CI+=("$i")
    done
    _v_generic
    case $c in
      git) _v_git ;;
      apt) _v_apt ;;
    esac
    if [[ $G_STATUS == OK ]]; then   # not OK if a critical check never ran
      for i in "${CI[@]}"; do
        [[ ${VR_STATUS[i]} == SKIP && ${VR_CRIT[i]} == yes ]] && G_STATUS=INCOMPLETE
      done
    fi
    V_CATEGORY+=("$c")
    V_STATUS+=("$G_STATUS")
    V_SUMMARY+=("$G_SUMMARY${G_SKIP:+ $G_SKIP}")
    V_ADVICE+=("$G_ADVICE")
  done
}

# ---------------------------------------------------------------- output

verdicts_render() {
  local i line label first
  ((${#V_CATEGORY[@]} > 0)) || return 0
  echo
  echo "Verdicts"
  for i in "${!V_CATEGORY[@]}"; do
    label=${V_CATEGORY[i]^}
    first=1
    while IFS= read -r line; do
      if ((first)); then
        printf '  %-10s %-10s %s\n' "$label" "${V_STATUS[i]}" "$line"
        first=0
      else
        printf '  %-10s %-10s %s\n' "" "" "$line"
      fi
    done < <(printf '%s\n' "${V_SUMMARY[i]}" | fold -s -w 64)
    while IFS= read -r line; do
      [[ -z $line ]] && continue
      if [[ $line == " "* ]]; then
        printf '  %-10s %-10s %s\n' "" "" "$line"
      else
        printf '  %-10s %-10s -> %s\n' "" "" "$line"
      fi
    done <<<"${V_ADVICE[i]}"
  done
}

verdict_to_json() {   # INDEX
  local i=$1 line out first=1
  _rec_jstr "${V_CATEGORY[i]}"; out="{\"category\":$REPLY"
  _rec_jstr "${V_STATUS[i]}";   out+=",\"status\":$REPLY"
  _rec_jstr "${V_SUMMARY[i]}";  out+=",\"summary\":$REPLY"
  out+=",\"advice\":["
  while IFS= read -r line; do
    [[ -z $line ]] && continue
    ((first)) || out+=","
    first=0
    _rec_jstr "$line"; out+=$REPLY
  done <<<"${V_ADVICE[i]}"
  out+="]}"
  printf '%s\n' "$out"
}
