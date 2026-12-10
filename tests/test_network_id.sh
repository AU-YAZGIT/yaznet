#!/usr/bin/env bash
# tests/test_network_id.sh - network identity with fake Windows answers.
#
#   bash tests/test_network_id.sh
#
# No network and no real powershell.exe: a fake one is pointed to with
# YAZNET_POWERSHELL, a fake wslinfo is put on PATH, and the ENV_* values that
# environment.sh would collect are set by hand.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/network_id.sh
source "$ROOT/scripts/network_id.sh"

fails=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# t DESCRIPTION ACTUAL EXPECTED
t() {
  if [[ $2 == "$3" ]]; then
    echo "PASS  $1"
  else
    echo "FAIL  $1  (got [$2], want [$3])"
    fails=$((fails + 1))
  fi
}

# has DESCRIPTION TEXT NEEDLE yes|no
has() {
  local found=no
  [[ $2 == *"$3"* ]] && found=yes
  t "$1" "$found" "$4"
}

fake() {   # PATH, script body on stdin
  { echo '#!/usr/bin/env bash'; cat; } >"$1"
  chmod +x "$1"
}

mkdir -p "$TMP/bin"
fake "$TMP/bin/wslinfo" <<'EOF'
echo nat
EOF
PATH="$TMP/bin:$PATH"

fake "$TMP/ps_wifi" <<'EOF'
printf 'gateway=10.20.30.1\r\ndns=10.20.0.54\r\ndns=10.20.0.53\r\n'
printf 'media=Native 802.11\r\nprofile=Campus Net\r\n'
EOF
fake "$TMP/ps_wired" <<'EOF'
printf 'gateway=192.168.5.1\r\ndns=192.168.5.1\r\nmedia=802.3\r\nprofile=Network\r\n'
EOF
fake "$TMP/ps_hang" <<'EOF'
exec sleep 6
EOF
fake "$TMP/ps_error" <<'EOF'
echo "Something went wrong"
exit 1
EOF
fake "$TMP/ps_escape" <<'EOF'
printf 'gateway=10.0.0.1\r\ndns=10.0.0.1\r\nprofile=Bad\033[31mName\r\n'
EOF

as_wsl()   { ENV_DETECTED=true; ENV_IS_WSL=true;  ENV_DEFAULT_GATEWAY=172.30.80.1; ENV_DNS_SERVERS=(10.255.255.254); }
as_linux() { ENV_DETECTED=true; ENV_IS_WSL=false; ENV_DEFAULT_GATEWAY=192.168.1.1; ENV_DNS_SERVERS=(192.168.1.1); }

echo "== WSL on Wi-Fi =="
as_wsl; YAZNET_POWERSHELL="$TMP/ps_wifi"; netid_collect ""
t "name"                        "$NETID_NAME"        "Campus Net"
t "media"                       "$NETID_MEDIA"       "wifi"
t "WSL mode"                    "$NETID_WSL_MODE"    "nat"
t "gateway network is Windows'" "$NETID_GATEWAY_NET" "10.20.30.0/24"
t "DNS is Windows'"             "${NETID_DNS[*]}"    "10.20.0.54 10.20.0.53"
t "fingerprint is 12 hex"       "$([[ $NETID_FINGERPRINT =~ ^[0-9a-f]{12}$ ]] && echo yes || echo no)" "yes"
t "no schedule, no label"       "$NETID_HOURS"       ""
out=$(netid_display)
has "display says SSID"         "$out" "SSID:"          yes
has "display has no hours line" "$out" "Policy hours:"  no

echo
echo "== WSL on a cable =="
as_wsl; YAZNET_POWERSHELL="$TMP/ps_wired"; netid_collect ""
t "media"                       "$NETID_MEDIA" "wired"
out=$(netid_display)
has "display says Network name" "$out" "Network name:" yes
has "display does not say SSID" "$out" "SSID:"         no

echo
echo "== Windows cannot be asked =="
as_wsl; YAZNET_POWERSHELL="$TMP/missing"; netid_collect ""
t "interop off: source"         "$NETID_SOURCE"      "none"
t "interop off: no fingerprint" "$NETID_FINGERPRINT" ""
t "WSL gateway not substituted" "$NETID_GATEWAY_NET" ""
out=$(netid_display)
has "display explains why"      "$out" "could not ask Windows" yes

as_wsl; YAZNET_POWERSHELL="$TMP/ps_error"; netid_collect ""
t "error text: source"          "$NETID_SOURCE" "none"

as_wsl; YAZNET_POWERSHELL="$TMP/ps_hang"; t0=$SECONDS
YAZNET_WIN_TIMEOUT=1 netid_collect ""
t "hang: source"                "$NETID_SOURCE" "none"
t "hang: gave up in time"       "$(( SECONDS - t0 <= 4 ? 1 : 0 ))" "1"

echo
echo "== hostile network name =="
as_wsl; YAZNET_POWERSHELL="$TMP/ps_escape"; netid_collect ""
t "escape character removed"    "$NETID_NAME" "Bad[31mName"

echo
echo "== native Linux =="
as_linux; netid_collect ""
t "source"                      "$NETID_SOURCE"      "linux"
t "own gateway network"         "$NETID_GATEWAY_NET" "192.168.1.0/24"
t "no network name"             "$NETID_NAME"        ""
t "no WSL mode"                 "$NETID_WSL_MODE"    ""

echo
echo "== fingerprint =="
_netid_fingerprint 10.0.0.0/24 1.1.1.1 8.8.8.8; a=$REPLY
_netid_fingerprint 10.0.0.0/24 8.8.8.8 1.1.1.1; b=$REPLY
_netid_fingerprint 10.0.1.0/24 1.1.1.1 8.8.8.8; c=$REPLY
t "DNS order does not matter"   "$a" "$b"
t "another subnet differs"      "$([[ $a != "$c" ]] && echo differs || echo same)" "differs"
_netid_fingerprint "" 1.1.1.1
t "no subnet, no fingerprint"   "$REPLY" ""
_netid_fingerprint 10.0.0.0/24
t "no DNS, no fingerprint"      "$REPLY" ""
_netid_subnet 0.0.0.0
t "on-link gateway ignored"     "$REPLY" ""

echo
echo "== schedule (day 1 = Monday) =="
W="Mon-Fri 08:30-17:30"
netid_hours "$W" 4 0900; t "Thursday morning"      "$REPLY" "on-hours"
netid_hours "$W" 4 0830; t "start is included"     "$REPLY" "on-hours"
netid_hours "$W" 4 1730; t "end is excluded"       "$REPLY" "off-hours"
netid_hours "$W" 4 0009; t "just after midnight"   "$REPLY" "off-hours"
netid_hours "$W" 6 1000; t "Saturday"              "$REPLY" "off-hours"
netid_hours "$W, Sat 09:00-13:00" 6 1000; t "second entry"      "$REPLY" "on-hours"
netid_hours "Fri-Mon 10:00-12:00" 7 1100; t "range over weekend" "$REPLY" "on-hours"
netid_hours "Fri-Mon 10:00-12:00" 3 1100; t "outside that range" "$REPLY" "off-hours"
netid_hours "weekdays 9 to 5"     3 1100; t "unreadable"         "$REPLY" "invalid"
netid_hours "Mon-Fri 17:00-09:00" 3 1100; t "backwards times"    "$REPLY" "invalid"
netid_hours ""                    3 1100; t "empty"              "$REPLY" ""

echo
if ((fails == 0)); then echo "test_network_id: all passed"; exit 0; fi
echo "test_network_id: $fails failed"
exit 1
