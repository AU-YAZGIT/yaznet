#!/usr/bin/env bash
# run.sh - entry point. Installed as `yaznet` (a symlink to this file), so it
# resolves its own real location before loading anything.

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 3))); then
  echo "yaznet: bash 4.3 or newer is required (this is bash ${BASH_VERSION})." >&2
  exit 2
fi

_YAZNET_SELF="$(readlink -f "${BASH_SOURCE[0]}")"
_YAZNET_HOME="$(dirname "$_YAZNET_SELF")"

# shellcheck source=scripts/main.sh
source "$_YAZNET_HOME/scripts/main.sh"

yaznet_main "$@"
exit $?
