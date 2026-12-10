#!/usr/bin/env bash
# tests/test_install.sh - installer and uninstaller, in throwaway home directories.
#
#   bash tests/test_install.sh
#
# Never touches your real ~/.local: every case runs with HOME pointing into a
# temp dir. The first home deliberately contains a space to catch quoting bugs.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
INSTALL=(bash "$ROOT/scripts/install.sh")

fails=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

CUR_H=""
# inh CMD...  -> run CMD with HOME=$CUR_H and no XDG overrides
inh() { env -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CONFIG_HOME HOME="$CUR_H" "$@"; }

# ck DESCRIPTION CMD...  -> PASS if CMD exits 0
ck() {
  local d=$1; shift
  if "$@" >/dev/null 2>&1; then
    echo "PASS  $d"
  else
    echo "FAIL  $d"
    fails=$((fails + 1))
  fi
}

# has TEXT  -> succeeds if $OUT contains TEXT
has() { [[ $OUT == *"$1"* ]]; }

newhome() { CUR_H="$TMP/$1"; mkdir -p "$CUR_H"; }

# ---------------------------------------------------------------- fresh install
echo "== fresh install =="
newhome "home with space"
H=$CUR_H
DATA="$H/.local/share/yaznet"
BIN="$H/.local/bin/yaznet"
STATE="$H/.local/state/yaznet"

OUT=$(inh "${INSTALL[@]}" 2>&1); rc=$?
ck "install exits 0"                    test "$rc" -eq 0
ck "code directory created"             test -d "$DATA"
ck "run.sh is executable"               test -x "$DATA/run.sh"
ck "command is a symlink"               test -L "$BIN"
ck "symlink points at installed run.sh" test "$(readlink "$BIN")" = "$DATA/run.sh"
ck "marker file written"                test -f "$DATA/.yaznet-install"
ck "scripts and config copied"          test -f "$DATA/scripts/main.sh" -a -f "$DATA/config/targets.conf" -a -f "$DATA/scripts/checks/tcp.sh"
ck "tests are not copied"               test ! -e "$DATA/tests"
ck "install output mentions PATH hint when needed" has "Installed yaznet"

echo
echo "== installed command =="
OUT=$(cd / && inh "$BIN" --version 2>&1); rc=$?
ck "--version via symlink, other cwd"   test "$rc" -eq 0 -a "${OUT#yaznet }" != "$OUT"
OUT=$(cd / && inh "$BIN" list --no-color 2>&1); rc=$?
ck "list works from the installed copy" test "$rc" -eq 0
ck "list shows the shipped targets"     has "GitHub"
OUT=$(cd / && inh "$BIN" env 2>&1); rc=$?
ck "env works from the installed copy"  test "$rc" -eq 0

# ---------------------------------------------------------------- PATH hint
echo
echo "== PATH hint =="
newhome "home path"
OUT=$(inh env PATH=/usr/bin:/bin bash "$ROOT/scripts/install.sh" 2>&1); rc=$?
ck "install succeeds without ~/.local/bin in PATH" test "$rc" -eq 0
ck "prints a PATH hint"                 has "PATH"

# ---------------------------------------------------------------- reinstall
echo
echo "== reinstall =="
CUR_H=$H
mkdir -p "$STATE/runs"; echo keepme >"$STATE/runs/old.jsonl"
echo "# local damage" >>"$DATA/scripts/main.sh"
OUT=$(inh "${INSTALL[@]}" 2>&1); rc=$?
ck "reinstall exits 0"                  test "$rc" -eq 0
ck "code refreshed from source"         cmp -s "$ROOT/scripts/main.sh" "$DATA/scripts/main.sh"
ck "saved results survive reinstall"    test "$(cat "$STATE/runs/old.jsonl")" = "keepme"

echo
echo "== installer run from the installed copy =="
OUT=$(inh bash "$DATA/scripts/install.sh" 2>&1); rc=$?
ck "in-place install exits 0"           test "$rc" -eq 0
OUT=$(inh "$BIN" --version 2>&1); rc=$?
ck "command still works afterwards"     test "$rc" -eq 0

# ---------------------------------------------------------------- refusals
echo
echo "== refuses to damage things it does not own =="
newhome "home clobber"
mkdir -p "$CUR_H/.local/bin"; echo "mine" >"$CUR_H/.local/bin/yaznet"
OUT=$(inh "${INSTALL[@]}" 2>&1); rc=$?
ck "regular file at command path: install fails"  test "$rc" -ne 0
ck "regular file left untouched"        test "$(cat "$CUR_H/.local/bin/yaznet")" = "mine"

newhome "home foreign"
mkdir -p "$CUR_H/.local/share/yaznet"; echo "theirs" >"$CUR_H/.local/share/yaznet/data.txt"
OUT=$(inh "${INSTALL[@]}" 2>&1); rc=$?
ck "foreign data dir: install fails"    test "$rc" -ne 0
ck "foreign data dir left untouched"    test "$(cat "$CUR_H/.local/share/yaznet/data.txt")" = "theirs"
OUT=$(inh "${INSTALL[@]}" --uninstall 2>&1); rc=$?
ck "foreign data dir: uninstall exits 0" test "$rc" -eq 0
ck "foreign data dir survives uninstall" test -f "$CUR_H/.local/share/yaznet/data.txt"

newhome "home otherlink"
mkdir -p "$CUR_H/.local/bin"; ln -s /bin/true "$CUR_H/.local/bin/yaznet"
OUT=$(inh "${INSTALL[@]}" --uninstall 2>&1); rc=$?
ck "uninstall exits 0"                  test "$rc" -eq 0
ck "symlink to something else is kept"  test -L "$CUR_H/.local/bin/yaznet"
ck "says it left it alone"              has "alone"

# ---------------------------------------------------------------- uninstall
echo
echo "== yaznet uninstall (through the installed command) =="
CUR_H=$H
mkdir -p "$CUR_H/.config/yaznet"; echo "# mine" >"$CUR_H/.config/yaznet/targets.conf"
OUT=$(cd / && inh "$BIN" uninstall 2>&1); rc=$?
ck "uninstall exits 0"                  test "$rc" -eq 0
ck "symlink removed"                    test ! -e "$BIN" -a ! -L "$BIN"
ck "code directory removed"             test ! -e "$DATA"
ck "saved results kept by default"      test -f "$STATE/runs/old.jsonl"
ck "config override kept"               test -f "$CUR_H/.config/yaznet/targets.conf"
ck "tells you about --purge"            has "--purge"

OUT=$(inh "${INSTALL[@]}" --uninstall 2>&1); rc=$?
ck "uninstall when not installed exits 0" test "$rc" -eq 0
ck "says nothing is installed"          has "not installed"

echo
echo "== uninstall --purge =="
OUT=$(inh "${INSTALL[@]}" 2>&1)
OUT=$(cd / && inh "$BIN" uninstall --purge 2>&1); rc=$?
ck "uninstall --purge exits 0"          test "$rc" -eq 0
ck "code removed"                       test ! -e "$DATA"
ck "saved results removed"              test ! -e "$STATE"
ck "config override still kept"         test -f "$CUR_H/.config/yaznet/targets.conf"

# ---------------------------------------------------------------- misc
echo
echo "== XDG_DATA_HOME and usage errors =="
newhome "home xdg"
OUT=$(env HOME="$CUR_H" XDG_DATA_HOME="$CUR_H/xdgdata" bash "$ROOT/scripts/install.sh" 2>&1); rc=$?
ck "install honours XDG_DATA_HOME"      test "$rc" -eq 0 -a -x "$CUR_H/xdgdata/yaznet/run.sh"
ck "symlink points into XDG location"   test "$(readlink "$CUR_H/.local/bin/yaznet")" = "$CUR_H/xdgdata/yaznet/run.sh"

OUT=$(inh "${INSTALL[@]}" --bogus 2>&1); rc=$?
ck "unknown argument exits 2"           test "$rc" -eq 2
OUT=$(inh "${INSTALL[@]}" --purge 2>&1); rc=$?
ck "--purge without --uninstall exits 2" test "$rc" -eq 2
OUT=$(inh bash "$ROOT/run.sh" --purge 2>&1); rc=$?
ck "yaznet --purge without uninstall exits 2" test "$rc" -eq 2
OUT=$(inh bash "$ROOT/run.sh" uninstall extra 2>&1); rc=$?
ck "yaznet uninstall extra exits 2"     test "$rc" -eq 2

echo
if ((fails == 0)); then echo "test_install: all passed"; exit 0; fi
echo "test_install: $fails failed"
exit 1
