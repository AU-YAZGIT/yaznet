# shellcheck shell=bash
# scripts/install.sh - install and uninstall yaznet for the current user. No root.
#
#   bash scripts/install.sh                    install (or reinstall) from this copy
#   bash scripts/install.sh --uninstall        remove the installed copy and command
#   bash scripts/install.sh --uninstall --purge   ... and delete saved results too
#
# `yaznet uninstall [--purge]` calls yaznet_uninstall from here (main.sh sources
# this file; sourcing only defines functions).
#
# Layout (XDG variables are honoured):
#   code     ~/.local/share/yaznet/       copied from run.sh, scripts/, config/
#   command  ~/.local/bin/yaznet          symlink to the installed run.sh
#   results  ~/.local/state/yaznet/       never touched by install or reinstall
#   config   ~/.config/yaznet/            your targets.conf override; never touched
#
# Safety rules:
#   - the installed directory carries a marker file; anything without it is
#     "not ours" and is never deleted or overwritten
#   - a regular file at ~/.local/bin/yaznet is never replaced
#   - a symlink at ~/.local/bin/yaznet that points somewhere else is never removed
#   - shell startup files are never edited (a PATH hint is printed instead)
#
# Exit codes: 0 success, 1 failed (nothing was damaged), 2 usage error.

_I_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
_I_SRC_DIR="$(dirname "$(dirname "$_I_SELF")")"   # the repo (or installed) root

_inst_err() { echo "yaznet: $*" >&2; }

# Resolved when called, so a changed $HOME or XDG_* variable is respected.
_inst_paths() {
  if [[ -z ${HOME:-} || $HOME != /* ]]; then
    _inst_err "\$HOME is not set to an absolute path; cannot continue."
    return 1
  fi
  INST_DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/yaznet"
  INST_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/yaznet"
  INST_CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/yaznet"
  INST_BIN_DIR="$HOME/.local/bin"
  INST_LINK="$INST_BIN_DIR/yaznet"
  INST_MARKER="$INST_DATA_DIR/.yaznet-install"
}

# Only ever delete or replace an absolute path whose last component is "yaznet".
_inst_is_safe_dir() {
  local d=$1
  [[ $d == /* && ${d##*/} == yaznet && $d != "$HOME" ]]
}

# Show a path with $HOME shortened to ~ (display only).
_inst_tilde() {
  local p=$1
  if [[ $p == "$HOME"/* ]]; then p="~${p#"$HOME"}"; fi
  printf '%s' "$p"
}

yaznet_install() {
  local src=$_I_SRC_DIR f stage in_place=0 ver
  _inst_paths || return 1

  for f in run.sh scripts/main.sh scripts/install.sh config/targets.conf; do
    if [[ ! -f $src/$f ]]; then
      _inst_err "this copy is incomplete (missing $f in $src)"
      return 1
    fi
  done
  if ! _inst_is_safe_dir "$INST_DATA_DIR"; then
    _inst_err "refusing to use unexpected install path: $INST_DATA_DIR"
    return 1
  fi
  if [[ -e $INST_LINK && ! -L $INST_LINK ]]; then
    _inst_err "$INST_LINK exists and is not a symlink; not touching it."
    return 1
  fi

  if [[ $src -ef $INST_DATA_DIR ]]; then
    in_place=1     # running the installer from the installed copy itself
  elif [[ ( -e $INST_DATA_DIR || -L $INST_DATA_DIR ) && ! -f $INST_MARKER ]]; then
    _inst_err "$INST_DATA_DIR already exists and was not created by the yaznet installer; not touching it."
    return 1
  fi

  if ((!in_place)); then
    mkdir -p "$(dirname "$INST_DATA_DIR")" || { _inst_err "cannot create $(dirname "$INST_DATA_DIR")"; return 1; }
    stage=$(mktemp -d "${INST_DATA_DIR}.new.XXXXXX") || { _inst_err "cannot create a staging directory"; return 1; }
    chmod 755 "$stage"
    if ! cp -R "$src/run.sh" "$src/scripts" "$src/config" "$stage/"; then
      rm -rf "$stage"
      _inst_err "copy failed; the previous install (if any) is untouched."
      return 1
    fi
    chmod +x "$stage/run.sh"
    printf 'installed from %s on %s\n' "$src" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$stage/.yaznet-install"

    # Swap in the new copy. The marker check above makes this rm safe.
    if [[ -e $INST_DATA_DIR || -L $INST_DATA_DIR ]]; then
      rm -rf "$INST_DATA_DIR"
    fi
    if ! mv "$stage" "$INST_DATA_DIR"; then
      rm -rf "$stage"
      _inst_err "could not move the new copy into place."
      return 1
    fi
  fi

  mkdir -p "$INST_BIN_DIR" || { _inst_err "cannot create $INST_BIN_DIR"; return 1; }
  if ! ln -sfn "$INST_DATA_DIR/run.sh" "$INST_LINK"; then
    _inst_err "could not create the symlink $INST_LINK"
    return 1
  fi

  # Test the real thing: the installed command, through the symlink.
  if ! ver=$("$INST_LINK" --version 2>&1); then
    _inst_err "installed, but '$INST_LINK --version' failed:"
    printf '%s\n' "$ver" >&2
    return 1
  fi

  echo "Installed yaznet ($ver)."
  printf '  %-9s %s\n' "code:"    "$(_inst_tilde "$INST_DATA_DIR")"
  printf '  %-9s %s\n' "command:" "$(_inst_tilde "$INST_LINK")"
  printf '  %-9s %s\n' "results:" "$(_inst_tilde "$INST_STATE_DIR") (kept across reinstalls)"

  case ":$PATH:" in
    *":$INST_BIN_DIR:"*) ;;
    *)
      echo
      echo "$(_inst_tilde "$INST_BIN_DIR") is not in your PATH yet. Open a new terminal, or run:"
      # shellcheck disable=SC2016
      echo '  export PATH="$HOME/.local/bin:$PATH"'
      # shellcheck disable=SC2016
      echo 'and add that line to ~/.bashrc to keep it.'
      ;;
  esac
  return 0
}

# yaznet_uninstall [PURGE]   PURGE=1 also deletes saved results.
yaznet_uninstall() {
  local purge=${1:-0} removed=0 target
  _inst_paths || return 1

  # 1. the command (only if it is ours)
  if [[ -L $INST_LINK ]]; then
    target=$(readlink "$INST_LINK")
    if [[ $target == "$INST_DATA_DIR/run.sh" || $INST_LINK -ef $INST_DATA_DIR/run.sh ]]; then
      rm -f "$INST_LINK"
      echo "Removed $(_inst_tilde "$INST_LINK")"
      removed=1
    else
      echo "Left $(_inst_tilde "$INST_LINK") alone: it points to $target, not to this install."
    fi
  elif [[ -e $INST_LINK ]]; then
    echo "Left $(_inst_tilde "$INST_LINK") alone: it is not a symlink."
  fi

  # 2. the code (only if the installer made it)
  if [[ -d $INST_DATA_DIR && ! -L $INST_DATA_DIR ]]; then
    if [[ -f $INST_MARKER ]] && _inst_is_safe_dir "$INST_DATA_DIR"; then
      rm -rf "$INST_DATA_DIR"
      echo "Removed $(_inst_tilde "$INST_DATA_DIR")"
      removed=1
    else
      echo "Left $(_inst_tilde "$INST_DATA_DIR") alone: it was not created by the yaznet installer."
    fi
  fi

  # 3. saved results
  if [[ -e $INST_STATE_DIR ]]; then
    if ((purge)); then
      if _inst_is_safe_dir "$INST_STATE_DIR"; then
        rm -rf "$INST_STATE_DIR"
        echo "Removed saved results in $(_inst_tilde "$INST_STATE_DIR")"
        removed=1
      fi
    else
      echo "Kept saved results in $(_inst_tilde "$INST_STATE_DIR") (use 'uninstall --purge' to delete them)."
    fi
  fi

  # 4. config override is yours: never removed
  if [[ -e $INST_CONFIG_DIR ]]; then
    echo "Kept your config in $(_inst_tilde "$INST_CONFIG_DIR")."
  fi

  if ((!removed)); then
    echo "yaznet is not installed; nothing was removed."
  fi
  return 0
}

_inst_usage() {
  cat <<'EOF'
Usage:
  bash scripts/install.sh                      install or reinstall yaznet
  bash scripts/install.sh --uninstall          remove yaznet (keeps saved results)
  bash scripts/install.sh --uninstall --purge  remove yaznet and saved results
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  _action=install
  _purge=0
  for _a in "$@"; do
    case $_a in
      --uninstall) _action=uninstall ;;
      --purge)     _purge=1 ;;
      -h|--help)   _inst_usage; exit 0 ;;
      *) _inst_err "unknown argument: $_a"; _inst_usage >&2; exit 2 ;;
    esac
  done
  if ((_purge)) && [[ $_action != uninstall ]]; then
    _inst_err "--purge only applies together with --uninstall"
    exit 2
  fi
  if [[ $_action == install ]]; then
    yaznet_install
  else
    yaznet_uninstall "$_purge"
  fi
  exit $?
fi
