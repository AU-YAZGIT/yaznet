#!/usr/bin/env bash
# run_all.sh - run every test in one go.
#
# Usage
#   bash tests/run_all.sh [-v] [FILTER...]     run the tests
#   bash tests/run_all.sh --lint               syntax check (+ shellcheck if present)
#   bash tests/run_all.sh --all [-v]           lint, then tests
#
#   -v, --verbose   show the output of passing steps too
#   FILTER          only run steps whose name contains FILTER
#                   (e.g. "verdicts", "record")
#
# What counts as a test
#   - "record selftest"  : scripts/record.sh --selftest
#   - every tests/test_*.sh, run with bash, must exit 0 when all is well
#
# Environment
#   TEST_TIMEOUT   seconds allowed per step (default 120)
#   NO_COLOR       disable colour
#
# No set -e: a failing step is a result, not an error.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
cd "$ROOT" || { echo "cannot cd to $ROOT" >&2; exit 2; }

TEST_TIMEOUT=${TEST_TIMEOUT:-120}
VERBOSE=0
DO_LINT=0
DO_TESTS=1
FILTERS=()

for a in "$@"; do
  case $a in
    -v|--verbose) VERBOSE=1 ;;
    --lint)       DO_LINT=1; DO_TESTS=0 ;;
    --all)        DO_LINT=1; DO_TESTS=1 ;;
    -h|--help)    sed -n '2,19p' "${BASH_SOURCE[0]}"; exit 0 ;;
    -*)           echo "unknown option: $a (try --help)" >&2; exit 2 ;;
    *)            FILTERS+=("$a") ;;
  esac
done

if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-} != dumb ]]; then
  G=$'\e[32m' R=$'\e[31m' Y=$'\e[33m' D=$'\e[2m' B=$'\e[1m' Z=$'\e[0m'
else
  G="" R="" Y="" D="" B="" Z=""
fi

TMP=$(mktemp) || { echo "mktemp failed" >&2; exit 2; }
trap 'rm -f "$TMP"' EXIT

N_PASS=0 N_FAIL=0 N_SKIP=0
FAILED=()

_wanted() {   # LABEL -> 0 if it passes the filters
  local f
  ((${#FILTERS[@]} == 0)) && return 0
  for f in "${FILTERS[@]}"; do
    [[ $1 == *"$f"* ]] && return 0
  done
  return 1
}

_indent() { sed 's/^/      /' "$TMP"; }

run_step() {   # LABEL CMD...
  local label=$1 start=$SECONDS rc took
  shift
  _wanted "$label" || return 0

  if declare -F "$1" >/dev/null; then   # shell function: timeout can't run it
    "$@" >"$TMP" 2>&1 </dev/null
  else
    timeout "$TEST_TIMEOUT" "$@" >"$TMP" 2>&1 </dev/null
  fi
  rc=$?
  took=$((SECONDS - start))

  if ((rc == 0)); then
    N_PASS=$((N_PASS + 1))
    printf '  %sPASS%s  %-28s %s(%ss)%s\n' "$G" "$Z" "$label" "$D" "$took" "$Z"
    ((VERBOSE)) && _indent
  else
    N_FAIL=$((N_FAIL + 1))
    FAILED+=("$label")
    if ((rc == 124)); then
      printf '  %sFAIL%s  %-28s %s(timed out after %ss)%s\n' "$R" "$Z" "$label" "$D" "$TEST_TIMEOUT" "$Z"
    else
      printf '  %sFAIL%s  %-28s %s(exit %s, %ss)%s\n' "$R" "$Z" "$label" "$D" "$rc" "$took" "$Z"
    fi
    _indent
  fi
}

skip_step() {   # LABEL REASON
  _wanted "$1" || return 0
  N_SKIP=$((N_SKIP + 1))
  printf '  %sSKIP%s  %-28s %s%s%s\n' "$Y" "$Z" "$1" "$D" "$2" "$Z"
}

# ---------------------------------------------------------------- lint

_scripts() {
  local f
  for f in run.sh scripts/*.sh scripts/checks/*.sh tests/*.sh; do
    [[ -f $f ]] && printf '%s\n' "$f"
  done
}

_syntax_all() {
  local f bad=0
  while IFS= read -r f; do
    bash -n "$f" || bad=$((bad + 1))
  done < <(_scripts)
  ((bad == 0)) || { echo "$bad file(s) with syntax errors"; return 1; }
}

_shellcheck_all() {
  local -a files=()
  mapfile -t files < <(_scripts)
  shellcheck -x -S warning "${files[@]}"
}

if ((DO_LINT)); then
  printf '%sLint%s\n' "$B" "$Z"
  run_step "bash -n (all scripts)" _syntax_all
  if command -v shellcheck >/dev/null 2>&1; then
    run_step "shellcheck" _shellcheck_all
  else
    skip_step "shellcheck" "not installed"
  fi
  echo
fi

# ---------------------------------------------------------------- tests

if ((DO_TESTS)); then
  printf '%sTests%s\n' "$B" "$Z"
  if [[ -f scripts/record.sh ]]; then
    run_step "record selftest" bash scripts/record.sh --selftest
  fi
  shopt -s nullglob
  for t in tests/test_*.sh; do
    name=${t##*/}; name=${name%.sh}; name=${name#test_}
    run_step "$name" bash "$t"
  done
  shopt -u nullglob
fi

# ---------------------------------------------------------------- summary

echo
total=$((N_PASS + N_FAIL + N_SKIP))
if ((total == 0)); then
  echo "Nothing ran (no step matches: ${FILTERS[*]:-none})."
  exit 2
fi
if ((N_FAIL == 0)); then
  printf '%s%s%s: %s passed, %s skipped\n' "$G" "OK" "$Z" "$N_PASS" "$N_SKIP"
  exit 0
fi
printf '%sFAILED%s: %s passed, %s failed, %s skipped\n' "$R" "$Z" "$N_PASS" "$N_FAIL" "$N_SKIP"
printf '  failed: %s\n' "${FAILED[*]}"
exit 1
