#!/usr/bin/env bash
# banner.sh - the startup banner (ASCII logo, a little colour).
#
# API
#   out_banner LABEL   prints the banner and returns 0, or prints nothing and
#                      returns 1 so the caller can fall back to a plain title:
#                          out_banner "v$YAZNET_VERSION" || out_title "yaznet $YAZNET_VERSION"
#
# When it is shown (YAZNET_BANNER):
#   auto (default)  only on a terminal, not with --quiet, not when piped
#   always          show it anyway (still skipped if the terminal is too narrow)
#   never           never show it
# Colour follows out_init: --no-color / NO_COLOR give a plain banner. On a
# 256-colour terminal the logo is a cyan-to-magenta gradient, otherwise cyan.
#
# Overrides (mainly for tests): YAZNET_COLS (terminal width).
#
# Direct use (preview):  bash scripts/banner.sh [--no-color]

_BN_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
# shellcheck source=output.sh
declare -F out_init >/dev/null || source "$_BN_DIR/output.sh"

_OUT_LOGO=(
'  ___    ___  ________   ________   ________    _______   _________'
' |\  \  /  /||\   __  \ |\_____  \ |\   ___  \ |\  ___ \ |\___   ___\'
' \ \  \/  / /\ \  \|\  \ \|___/  /|\ \  \\ \  \\ \   __/|\|___ \  \_|'
'  \ \    / /  \ \   __  \    /  / / \ \  \\ \  \\ \  \_|/__   \ \  \'
'   \/  /  /    \ \  \ \  \  /  /_/__ \ \  \\ \  \\ \  \_|\ \   \ \  \'
' __/  / /       \ \__\ \__\|\________\\ \__\\ \__\\ \_______\   \ \__\'
'|\___/ /         \|__|\|__| \|_______| \|__| \|__| \|_______|    \|__|'
'\|___|/'
)

# 256-colour codes, top to bottom (cyan -> blue -> magenta).
_OUT_GRAD=(51 45 39 33 63 99 135 171)

out_banner() {   # LABEL
  local label=${1:-} mode=${YAZNET_BANNER:-auto}
  local cols width=0 line i c rule gradient=0

  case $mode in
    never)  return 1 ;;
    always) ;;
    *)      [[ -t 1 && ${TERM:-} != dumb ]] || return 1
            ((OUT_QUIET)) && return 1 ;;
  esac

  cols=${YAZNET_COLS:-$(tput cols 2>/dev/null)}
  [[ $cols =~ ^[0-9]+$ ]] || cols=80
  for line in "${_OUT_LOGO[@]}"; do
    if ((${#line} > width)); then width=${#line}; fi
  done
  width=$((width + 2))
  ((cols >= width)) || return 1   # too narrow: the caller prints a plain title

  if ((OUT_COLOR)) && [[ ${TERM:-} == *256color* || -n ${COLORTERM:-} ]]; then
    gradient=1
  fi

  rule=$(printf '%*s' "$((width - 2))" '')
  rule=${rule// /=}

  printf '\n'
  i=0
  for line in "${_OUT_LOGO[@]}"; do
    if ((gradient)); then
      c=$'\e[1;38;5;'"${_OUT_GRAD[i % ${#_OUT_GRAD[@]}]}"m
    elif ((OUT_COLOR)); then
      c=$'\e[1;36m'
    else
      c=""
    fi
    printf '  %s%s%s\n' "$c" "$line" "$C_RESET"
    i=$((i + 1))
  done
  printf '\n  %s%s%s\n' "$C_DIM" "$rule" "$C_RESET"
  printf '  %syaznet%s %s\n' "$C_BOLD" "$C_RESET" "$label"
  printf '  %sCan I work on this network?%s\n' "$C_DIM" "$C_RESET"
  printf '  %s%s%s\n\n' "$C_DIM" "$rule" "$C_RESET"
  return 0
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  mode=auto
  [[ ${1:-} == --no-color ]] && mode=never
  out_init "$mode"
  YAZNET_BANNER=always out_banner "v0.1.0 (preview)"
fi
