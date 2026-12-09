#!/usr/bin/env bash
# targets.sh - parse targets.conf. The file is data: it is read line by line,
# never sourced and never eval'd.
#
# Library use (from main.sh):
#   source scripts/targets.sh
#   targets_load "$(targets_resolve_file)" || exit 2
#   for i in "${!T_NAME[@]}"; do ... "${T_TYPE[i]}" "${T_TARGET[i]}" ...; done
#
# Direct use (testing):
#   bash scripts/targets.sh                 parse the resolved file, print fields
#   bash scripts/targets.sh path/to/file    parse a specific file
#   bash scripts/targets.sh --selftest      run built-in edge-case checks
#
# Deliberately no `set -e` / `set -u`: this file is sourced, and a bad line is a
# warning, not a crash.

declare -gA META=()
declare -ga T_CATEGORY=() T_NAME=() T_TYPE=() T_TARGET=() T_CRITICAL=() T_HINT=() T_LINE=()
TARGETS_FILE=""
TARGETS_WARNINGS=0
_T_LINENO=0

_T_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
_T_SCRIPTS_DIR="$(dirname "$_T_SELF")"
_T_ROOT_DIR="$(dirname "$_T_SCRIPTS_DIR")"

_t_warn() {
  echo "yaznet: targets: ${TARGETS_FILE}:${_T_LINENO}: $*" >&2
  TARGETS_WARNINGS=$((TARGETS_WARNINGS + 1))
}

# Trim leading/trailing whitespace. Result in REPLY (no subshell).
_t_trim() {
  local s=$1
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  REPLY=$s
}

# Expand ${NAME} from META. Result in REPLY. Returns 1 if a variable is undefined.
_t_expand() {
  local s=$1 name val guard=0 ok=0
  while [[ $s =~ \$\{([A-Za-z_][A-Za-z0-9_]*)\} ]]; do
    name=${BASH_REMATCH[1]}
    if [[ -v "META[$name]" ]]; then
      val=${META[$name]}
    else
      _t_warn "undefined variable \${$name}"
      val=""
      ok=1
    fi
    s=${s/"${BASH_REMATCH[0]}"/$val}
    guard=$((guard + 1))
    if ((guard > 20)); then
      _t_warn "variable expansion too deep"
      ok=1
      break
    fi
  done
  REPLY=$s
  return $ok
}

# Where to read targets from. Order: explicit argument, $YAZNET_TARGETS
# (set by --targets), user override, shipped file.
targets_resolve_file() {
  local user="${XDG_CONFIG_HOME:-$HOME/.config}/yaznet/targets.conf"
  if [[ -n "${1:-}" ]]; then
    printf '%s\n' "$1"
  elif [[ -n "${YAZNET_TARGETS:-}" ]]; then
    printf '%s\n' "$YAZNET_TARGETS"
  elif [[ -r "$user" ]]; then
    printf '%s\n' "$user"
  else
    printf '%s\n' "$_T_ROOT_DIR/config/targets.conf"
  fi
}

# targets_load FILE  -> fills META and the T_* arrays. Returns 1 if unreadable.
targets_load() {
  local file=$1 line section=targets name key val n
  local c nm ty tg cr hint pipes

  META=()
  T_CATEGORY=(); T_NAME=(); T_TYPE=(); T_TARGET=(); T_CRITICAL=(); T_HINT=(); T_LINE=()
  TARGETS_FILE=$file
  TARGETS_WARNINGS=0
  _T_LINENO=0

  if [[ ! -r $file ]]; then
    echo "yaznet: cannot read targets file: $file" >&2
    return 1
  fi

  while IFS= read -r line || [[ -n $line ]]; do
    _T_LINENO=$((_T_LINENO + 1))
    line=${line%$'\r'}              # files edited on Windows have CRLF
    _t_trim "$line"; line=$REPLY
    [[ -z $line || $line == \#* ]] && continue

    # Section header
    if [[ $line == \[*\] ]]; then
      name=${line:1:${#line}-2}
      _t_trim "$name"; name=${REPLY,,}
      case $name in
        meta|targets) section=$name ;;
        *) _t_warn "unknown section [$name], ignoring its lines"; section=ignore ;;
      esac
      continue
    fi

    case $section in
      ignore) continue ;;

      meta)
        if [[ $line =~ ^([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=[[:space:]]*(.*)$ ]]; then
          key=${BASH_REMATCH[1]}
          val=${BASH_REMATCH[2]}
          _t_trim "$val"; val=$REPLY
          if _t_expand "$val"; then META[$key]=$REPLY; fi
        else
          _t_warn "bad [meta] line (expected KEY = value): $line"
        fi
        ;;

      targets)
        pipes=${line//[^|]/}
        if ((${#pipes} < 5)); then
          _t_warn "expected 6 pipe-separated fields, got $((${#pipes} + 1)); skipped"
          continue
        fi
        # The last field (hint) takes the remainder, so it may contain "|".
        IFS='|' read -r c nm ty tg cr hint <<<"$line"
        _t_trim "$c";    c=${REPLY,,}
        _t_trim "$nm";   nm=$REPLY
        _t_trim "$ty";   ty=${REPLY,,}
        _t_trim "$tg";   tg=$REPLY
        _t_trim "$cr";   cr=${REPLY,,}
        _t_trim "$hint"; hint=$REPLY

        if [[ -z $c || -z $nm || -z $ty || -z $tg ]]; then
          _t_warn "category, name, type and target must not be empty; skipped"
          continue
        fi
        if [[ $cr != yes && $cr != no ]]; then
          _t_warn "critical must be yes or no, got '$cr'; skipped"
          continue
        fi
        [[ $hint == "-" ]] && hint=""

        _t_expand "$nm"   && nm=$REPLY   || continue
        _t_expand "$tg"   && tg=$REPLY   || continue
        _t_expand "$hint" && hint=$REPLY || continue

        T_CATEGORY+=("$c"); T_NAME+=("$nm"); T_TYPE+=("$ty"); T_TARGET+=("$tg")
        T_CRITICAL+=("$cr"); T_HINT+=("$hint"); T_LINE+=("$_T_LINENO")
        ;;
    esac
  done <"$file"

  return 0
}

targets_count() { echo "${#T_NAME[@]}"; }

# Unique categories in file order, one per line.
targets_categories() {
  local c seen=" "
  for c in "${T_CATEGORY[@]}"; do
    if [[ $seen != *" $c "* ]]; then
      seen+="$c "
      echo "$c"
    fi
  done
}

# Indices (into the T_* arrays) of one category, one per line.
targets_indices_for_category() {
  local i
  for i in "${!T_CATEGORY[@]}"; do
    [[ ${T_CATEGORY[i]} == "$1" ]] && echo "$i"
  done
}

# ---------------------------------------------------------------- test modes

_targets_print() {
  local i k
  echo "file: $TARGETS_FILE"
  echo
  echo "[meta]"
  if ((${#META[@]} == 0)); then
    echo "  (empty)"
  else
    for k in "${!META[@]}"; do printf '  %s = [%s]\n' "$k" "${META[$k]}"; done | sort
  fi
  echo
  echo "[targets] brackets show exact field contents, to expose whitespace bugs"
  for i in "${!T_NAME[@]}"; do
    printf '#%-2s line %-3s cat=[%s] name=[%s] type=[%s] target=[%s] critical=[%s] hint=[%s]\n' \
      "$((i + 1))" "${T_LINE[i]}" "${T_CATEGORY[i]}" "${T_NAME[i]}" "${T_TYPE[i]}" \
      "${T_TARGET[i]}" "${T_CRITICAL[i]}" "${T_HINT[i]}"
  done
  echo
  echo "targets: $(targets_count)   warnings: $TARGETS_WARNINGS"
  echo "categories: $(targets_categories | tr '\n' ' ')"
}

_targets_selftest() {
  local tmp fails=0
  tmp=$(mktemp) || { echo "mktemp failed" >&2; return 2; }

  # Edge cases: variables, CRLF, "|" in hint, unknown type, and 4 bad lines
  # (bad critical, too few fields, undefined variable, unknown section).
  {
    printf '[meta]\n'
    printf 'HOST = example.org\n'
    printf 'PORT=80\n'
    printf 'ADDR = ${HOST}:${PORT}\n'
    printf '\n[targets]\n'
    printf 'a | Good one | tcp | ${ADDR} | yes | -\n'
    printf 'b | CRLF line | tcp | x:1 | no | -\r\n'
    printf 'c | Pipe in hint | http | http://x/ | no | use a | or b\n'
    printf 'd | Unknown type | wibble | foo | no | -\n'
    printf 'e | Bad critical | tcp | x:1 | maybe | -\n'
    printf 'f | Too few fields | tcp | x:1\n'
    printf 'g | Undefined var | tcp | ${NOPE}:1 | no | -\n'
    printf '[bogus]\n'
    printf 'ignored | line\n'
  } >"$tmp"

  echo "--- warnings below are EXPECTED (4 of them) ---"
  targets_load "$tmp" 2>&1
  echo "-----------------------------------------------"

  _check() {  # _check DESCRIPTION ACTUAL EXPECTED
    if [[ $2 == "$3" ]]; then
      echo "PASS  $1"
    else
      echo "FAIL  $1  (got [$2], want [$3])"
      fails=$((fails + 1))
    fi
  }

  _check "4 targets loaded"              "$(targets_count)"       "4"
  _check "4 warnings"                    "$TARGETS_WARNINGS"      "4"
  _check "meta chaining \${HOST}:\${PORT}" "${META[ADDR]:-}"      "example.org:80"
  _check "variable in target expanded"   "${T_TARGET[0]:-}"       "example.org:80"
  _check "CRLF stripped from last field" "${T_HINT[1]-MISSING}"   ""
  _check "CRLF stripped, target intact"  "${T_TARGET[1]:-}"       "x:1"
  _check "'|' kept inside hint"          "${T_HINT[2]:-}"         "use a | or b"
  _check "unknown type kept for runtime" "${T_TYPE[3]:-}"         "wibble"
  _check "categories"                    "$(targets_categories | tr '\n' ' ')" "a b c d "

  rm -f "$tmp"
  echo
  if ((fails == 0)); then echo "selftest: all passed"; return 0; fi
  echo "selftest: $fails failed"; return 1
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  case "${1:-}" in
    --selftest) _targets_selftest; exit $? ;;
    -h|--help)  sed -n '2,15p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)
      f=$(targets_resolve_file "${1:-}")
      targets_load "$f" || exit 2
      _targets_print
      ;;
  esac
fi
