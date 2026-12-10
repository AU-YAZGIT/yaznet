# shellcheck shell=bash
# scripts/main.sh - argument parsing, orchestration, exit codes.
#
# Meant to be sourced by run.sh, which then calls `yaznet_main "$@"`.
# Sourcing only defines functions and loads the other modules.
# Functions here `return` codes; only run.sh calls `exit`.
#
# Exit codes: 0 all critical checks passed
#             1 at least one critical check failed
#             2 usage or internal error

YAZNET_VERSION="0.1.0"
_M_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
YAZNET_ROOT="$(dirname "$_M_DIR")"

# shellcheck source=record.sh
source "$_M_DIR/record.sh"
# shellcheck source=targets.sh
source "$_M_DIR/targets.sh"
# shellcheck source=output.sh
source "$_M_DIR/output.sh"
# shellcheck source=banner.sh
source "$_M_DIR/banner.sh"
# shellcheck source=environment.sh
source "$_M_DIR/environment.sh"
# shellcheck source=install.sh
source "$_M_DIR/install.sh"
# shellcheck source=verdicts.sh
source "$_M_DIR/verdicts.sh"
# shellcheck source=network_id.sh
source "$_M_DIR/network_id.sh"
# shellcheck source=json.sh
source "$_M_DIR/json.sh"

# Every file in checks/ defines one check_<type> function.
for _m_f in "$_M_DIR"/checks/*.sh; do
  [[ -e $_m_f ]] && source "$_m_f"
done
unset _m_f

YAZNET_TIMEOUT="${YAZNET_TIMEOUT:-5}"     # seconds per probe
YAZNET_BUDGET="${YAZNET_BUDGET:-60}"      # seconds for the whole run
YAZNET_SKIP_THROUGHPUT=0
OUT_JSON=0

# Records of the current run, in order (verdicts and export will read these).
RUN_RECORDS=()

_usage() {
  cat <<EOF
yaznet $YAZNET_VERSION - can I work on this network?

Usage:
  yaznet                    run all checks
  yaznet check <category>   run one category (see 'yaznet list')
  yaznet list               list categories and targets
  yaznet env                show environment and network info only
  yaznet uninstall          remove yaznet (keeps saved results)
  yaznet --version | --help

Options:
  --timeout N         seconds per probe (default 5)
  --targets FILE      use this targets file
  --no-color          plain output
  --quiet             only show checks that did not pass
  --verbose           also show each check's target
  --skip-throughput   do not run the throughput check
  --purge             with 'uninstall': also delete saved results
  --json              print one JSON document instead of the report (run, check)

Environment:
  YAZNET_BUDGET       total seconds for a run (default 60); checks that would
                      start after that are skipped
  YAZNET_BANNER       auto (default: only on a terminal), always, or never

Exit codes: 0 all critical checks passed, 1 a critical check failed,
            2 usage or internal error.

Not available yet: export, history, update.
EOF
}

_usage_error() {
  echo "yaznet: $*" >&2
  echo "Try 'yaznet --help'." >&2
}

# A check must return exactly one well-formed record. If it did not, turn that
# into a FAIL record instead of corrupting the output.
_checked_record() {   # REC INDEX
  local rec=$1 i=$2 seps
  seps=${rec//[^$REC_SEP]/}
  if [[ -n $rec && $rec != *$'\n'* && ${#seps} -eq 9 ]]; then
    printf '%s\n' "$rec"
  else
    record_emit FAIL "${T_CATEGORY[i]}" "${T_NAME[i]}" "${T_TYPE[i]}" "${T_TARGET[i]}" \
      "${T_CRITICAL[i]}" "internal error: check '${T_TYPE[i]}' did not return exactly one record" \
      "" "" 0
  fi
}

# Run the check for target index $1; prints one record.
_exec_target() {
  local i=$1 fn
  local type=${T_TYPE[i]}
  fn="check_$type"

  if [[ $type == throughput && $YAZNET_SKIP_THROUGHPUT == 1 ]]; then
    record_emit SKIP "${T_CATEGORY[i]}" "${T_NAME[i]}" "$type" "${T_TARGET[i]}" \
      "${T_CRITICAL[i]}" "skipped by --skip-throughput" "" "" 0
    return 0
  fi

  if [[ $type =~ ^[a-z0-9_]+$ ]] && declare -F "$fn" >/dev/null; then
    "$fn" "${T_CATEGORY[i]}" "${T_NAME[i]}" "${T_TARGET[i]}" "${T_CRITICAL[i]}" "${T_HINT[i]}"
  else
    record_emit SKIP "${T_CATEGORY[i]}" "${T_NAME[i]}" "$type" "${T_TARGET[i]}" \
      "${T_CRITICAL[i]}" "no check implemented for type '$type'" CONFIG_ERROR "" 0
  fi
}

_load_targets() {
  local f
  f=$(targets_resolve_file)
  targets_load "$f" || return 2
  if ((${#T_NAME[@]} == 0)); then
    echo "yaznet: no usable targets in $f" >&2
    return 2
  fi
  return 0
}

_cmd_env() {
  display_environment
  echo
  _load_targets >/dev/null 2>&1   # only needed for ON_HOURS
  netid_collect "${META[ON_HOURS]:-}"
  netid_display
  return 0
}

_cmd_list() {
  local -a cats idx
  local c i crit
  _load_targets || return 2
  out_title "Targets ($TARGETS_FILE)"
  mapfile -t cats < <(targets_categories)
  for c in "${cats[@]}"; do
    out_section "$c"
    mapfile -t idx < <(targets_indices_for_category "$c")
    for i in "${idx[@]}"; do
      crit=""
      [[ ${T_CRITICAL[i]} == yes ]] && crit="critical"
      printf '  %-24s %-11s %-46s %s\n' "${T_NAME[i]}" "${T_TYPE[i]}" "${T_TARGET[i]}" "$crit"
    done
  done
  return 0
}

# _cmd_run [CATEGORY]
_cmd_run() {
  local only=${1:-}
  local -a cats idx
  local c i rec known=0 rc=0
  local n_pass=0 n_warn=0 n_fail=0 n_skip=0 crit_fail=0

  _load_targets || return 2
  mapfile -t cats < <(targets_categories)

  if [[ -n $only ]]; then
    for c in "${cats[@]}"; do [[ $c == "$only" ]] && known=1; done
    if ((!known)); then
      echo "yaznet: unknown category '$only'. Known: ${cats[*]}" >&2
      return 2
    fi
  fi

  trap 'echo; echo "yaznet: interrupted." >&2; exit 130' INT

  if ((OUT_JSON)); then
    netid_collect "${META[ON_HOURS]:-}"   # also runs detect_environment
  elif ((!OUT_QUIET)); then
    out_banner "v$YAZNET_VERSION" || out_title "yaznet $YAZNET_VERSION"
    out_kv "Targets:" "$TARGETS_FILE"
    out_kv "Timeout:" "${YAZNET_TIMEOUT}s per probe, ${YAZNET_BUDGET}s total"
    echo
    display_environment
    echo
    netid_collect "${META[ON_HOURS]:-}"
    netid_display
  fi

  SECONDS=0
  RUN_RECORDS=()
  for c in "${cats[@]}"; do
    [[ -n $only && $c != "$only" ]] && continue
    mapfile -t idx < <(targets_indices_for_category "$c")
    for i in "${idx[@]}"; do
      if ((SECONDS >= YAZNET_BUDGET)); then
        rec=$(record_emit SKIP "${T_CATEGORY[i]}" "${T_NAME[i]}" "${T_TYPE[i]}" "${T_TARGET[i]}" \
          "${T_CRITICAL[i]}" "not run: the ${YAZNET_BUDGET}s time budget was used up" "" "" 0)
      else
        rec=$(_exec_target "$i")
        rec=$(_checked_record "$rec" "$i")
      fi
      RUN_RECORDS+=("$rec")
      ((OUT_JSON)) || out_record "$rec"

      record_parse "$rec"
      case $REC_STATUS in
        PASS) n_pass=$((n_pass + 1)) ;;
        WARN) n_warn=$((n_warn + 1)) ;;
        FAIL) n_fail=$((n_fail + 1))
              [[ $REC_CRITICAL == yes ]] && crit_fail=$((crit_fail + 1)) ;;
        *)    n_skip=$((n_skip + 1)) ;;
      esac
    done
  done

  verdicts_compute
  ((crit_fail > 0)) && rc=1

  if ((OUT_JSON)); then
    json_document "$n_pass" "$n_warn" "$n_fail" "$n_skip" "$crit_fail" "$rc" "${only:-all}"
    return "$rc"
  fi

  out_totals "$n_pass" "$n_warn" "$n_fail" "$n_skip"
  verdicts_render
  if ((crit_fail > 0)); then
    printf '%d critical check(s) failed.\n' "$crit_fail"
  fi
  return "$rc"
}

yaznet_main() {
  local color=auto json=0 purge=0 cmd="" i
  local -a pos=()

  while (($#)); do
    case $1 in
      -h|--help)  _usage; return 0 ;;
      --version)  echo "yaznet $YAZNET_VERSION"; return 0 ;;
      --json)     json=1 ;;
      --no-color) color=never ;;
      --color)    color=always ;;
      --quiet)    OUT_QUIET=1 ;;
      --verbose)  OUT_VERBOSE=1 ;;
      --skip-throughput) YAZNET_SKIP_THROUGHPUT=1 ;;
      --purge)    purge=1 ;;
      --timeout)
        if [[ ${2:-} =~ ^[0-9]+([.][0-9]+)?$ && ${2:-} =~ [1-9] ]]; then
          YAZNET_TIMEOUT=$2; shift
        else
          _usage_error "--timeout needs a positive number of seconds"; return 2
        fi
        ;;
      --targets)
        if [[ -n ${2:-} && ${2:-} != -* ]]; then
          YAZNET_TARGETS=$2; shift
        else
          _usage_error "--targets needs a file path"; return 2
        fi
        ;;
      --) shift; pos+=("$@"); break ;;
      -*) _usage_error "unknown option: $1"; return 2 ;;
      *)  pos+=("$1") ;;
    esac
    shift
  done

  # The budget is user-settable through the environment: validate it.
  if [[ ! $YAZNET_BUDGET =~ ^[0-9]+$ ]]; then
    _usage_error "YAZNET_BUDGET must be a whole number of seconds"; return 2
  fi

  cmd=${pos[0]:-run}
  case $cmd in
    run|list|env)
      if ((${#pos[@]} > 1)); then _usage_error "unexpected argument: ${pos[1]}"; return 2; fi ;;
    check)
      if ((${#pos[@]} != 2)); then _usage_error "usage: yaznet check <category>"; return 2; fi ;;
    uninstall)
      if ((${#pos[@]} > 1)); then _usage_error "unexpected argument: ${pos[1]}"; return 2; fi ;;
    export|history|update)
      echo "yaznet: '$cmd' is not available yet." >&2; return 2 ;;
    *)
      _usage_error "unknown command: $cmd"; return 2 ;;
  esac
  if ((purge)) && [[ $cmd != uninstall ]]; then
    _usage_error "--purge only applies to 'uninstall'"
    return 2
  fi
  if ((json)) && [[ $cmd != run && $cmd != check ]]; then
    _usage_error "--json only applies to 'run' and 'check'"
    return 2
  fi
  OUT_JSON=$json

  out_init "$color"

  case $cmd in
    uninstall) yaznet_uninstall "$purge" ;;
    env)   _cmd_env ;;
    list)  _cmd_list ;;
    check) _cmd_run "${pos[1],,}" ;;
    run)   _cmd_run "" ;;
  esac
}
