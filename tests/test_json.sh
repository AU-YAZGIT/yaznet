#!/usr/bin/env bash
# test_json.sh - the JSON document: shape, escaping, privacy, and --json end to end.
# Needs python3 to parse the output (the parse is the point of the test).

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"

if ! command -v python3 >/dev/null 2>&1; then
  echo "SKIP  python3 not found, cannot parse JSON"
  exit 0
fi

# shellcheck source=../scripts/json.sh
source "$ROOT/scripts/json.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

FAILS=0
ok()  { echo "PASS  $1"; }
bad() { echo "FAIL  $1"; FAILS=$((FAILS + 1)); }

DOC=""
py() {   # DESCRIPTION PYTHON_EXPRESSION   (d = the parsed document DOC)
  if printf '%s' "$DOC" | python3 -c 'import json,sys; d=json.load(sys.stdin); sys.exit(0 if ('"$2"') else 1)' 2>/dev/null; then
    ok "$1"
  else
    bad "$1"
  fi
}

# ---------------------------------------------------------------- synthetic run

YAZNET_VERSION=0.0.0-test
RUN_RECORDS=(
  "$(record_emit PASS git 'GitHub HTTPS' http https://github.com/ yes 'HTTP 200' '' '' 118)"
  "$(record_emit FAIL git 'GitHub SSH' ssh github.com:22 yes 'no response' TCP_TIMEOUT 'Use 443' 5003)"
  "$(record_emit PASS git 'GitHub SSH (443)' ssh ssh.github.com:443 no 'banner SSH-2.0-x' '' '' 142)"
  "$(record_emit WARN apt 'Mirror' http http://archive.ubuntu.com/ no 'x"y\z' SLOW '' 4210)"
)
verdicts_compute

ENV_OS_NAME=Ubuntu ENV_OS_VERSION=24.04 ENV_WSL_VERSION=2 ENV_NETWORK_INTERFACE=eth0
ENV_HOSTNAME=SECRET-HOST ENV_LOCAL_IP=10.9.8.7 ENV_DEFAULT_GATEWAY=10.9.8.1
ENV_DNS_SERVERS=(10.9.8.2)
NETID_NAME="Test Net" NETID_MEDIA=wifi NETID_WSL_MODE=nat NETID_FINGERPRINT=abc123def456
NETID_SOURCE=windows NETID_TIME='2026-12-10 06:36 +0300' NETID_HOURS=on-hours
NETID_GATEWAY_NET=10.9.8.0/24
NETID_DNS=(10.9.8.2)

echo "== document from synthetic records =="
DOC=$(json_document 2 1 1 0 1 1 all)

py "valid JSON" "True"
py "top-level keys" "sorted(d) == sorted(['yaznet','generated','scope','environment','network','summary','records','verdicts','exit_code'])"
py "version and scope" "d['yaznet'] == '0.0.0-test' and d['scope'] == 'all'"
py "generated looks like ISO 8601 with offset" "len(d['generated']) >= 20 and d['generated'][10] == 'T' and d['generated'][-3] == ':'"
py "environment values" "d['environment'] == {'os':'Ubuntu','os_version':'24.04','wsl':'2','interface':'eth0'}"
py "network values" "d['network']['name'] == 'Test Net' and d['network']['fingerprint'] == 'abc123def456' and d['network']['policy_hours'] == 'on-hours'"
py "summary counts" "d['summary'] == {'pass':2,'warn':1,'fail':1,'skip':0,'critical_failed':1}"
py "exit_code" "d['exit_code'] == 1"
py "records: count and order" "[r['name'] for r in d['records']] == ['GitHub HTTPS','GitHub SSH','GitHub SSH (443)','Mirror']"
py "records: critical is a boolean" "d['records'][0]['critical'] is True and d['records'][2]['critical'] is False"
py "records: elapsed_ms is an integer" "d['records'][1]['elapsed_ms'] == 5003"
py "records: reason and hint kept on FAIL" "d['records'][1]['reason'] == 'TCP_TIMEOUT' and d['records'][1]['hint'] == 'Use 443'"
py "records: quote and backslash survive" "d['records'][3]['detail'] == 'x' + chr(34) + 'y' + chr(92) + 'z'"
py "verdicts: one per category, run order" "[v['category'] for v in d['verdicts']] == ['git','apt']"
py "verdicts: advice is a list" "isinstance(d['verdicts'][0]['advice'], list) and len(d['verdicts'][0]['advice']) > 0"

echo
echo "== privacy =="
for s in SECRET-HOST 10.9.8; do
  if [[ $DOC == *"$s"* ]]; then bad "document does not contain '$s'"; else ok "document does not contain '$s'"; fi
done

echo
echo "== unknown values become null =="
ENV_NETWORK_INTERFACE="" NETID_NAME="" NETID_FINGERPRINT="" NETID_HOURS=""
DOC=$(json_document 2 1 1 0 1 1 git)
py "empty values are null" "d['environment']['interface'] is None and d['network']['name'] is None and d['network']['fingerprint'] is None and d['network']['policy_hours'] is None"
py "scope is the category" "d['scope'] == 'git'"

echo
echo "== no records =="
RUN_RECORDS=()
verdicts_compute
DOC=$(json_document 0 0 0 0 0 0 all)
py "empty run is still valid JSON" "d['records'] == [] and d['verdicts'] == []"

# ---------------------------------------------------------------- end to end

echo
echo "== run.sh --json =="
export YAZNET_POWERSHELL=/nonexistent   # do not wait for Windows

printf '%s\n' 'lab | Closed port | tcp | 127.0.0.1:1 | no | -' >"$TMP/noncritical.conf"
printf '%s\n' 'lab | Closed port | tcp | 127.0.0.1:1 | yes | -' >"$TMP/critical.conf"

DOC=$(bash "$ROOT/run.sh" --json --targets "$TMP/noncritical.conf" 2>/dev/null); rc=$?
py "stdout is exactly one JSON document" "True"
py "one record, a failed non-critical check" "len(d['records']) == 1 and d['records'][0]['status'] == 'FAIL'"
[[ $rc -eq 0 ]] && ok "exit code 0 when no critical check failed" || bad "exit code 0 when no critical check failed (got $rc)"
py "exit_code in the document matches" "d['exit_code'] == 0"

DOC=$(bash "$ROOT/run.sh" --json --targets "$TMP/critical.conf" 2>/dev/null); rc=$?
[[ $rc -eq 1 ]] && ok "exit code 1 when a critical check failed" || bad "exit code 1 when a critical check failed (got $rc)"
py "exit_code in the document matches" "d['exit_code'] == 1 and d['summary']['critical_failed'] == 1"

DOC=$(bash "$ROOT/run.sh" check lab --json --targets "$TMP/critical.conf" 2>/dev/null)
py "check <category> sets the scope" "d['scope'] == 'lab'"

DOC=$(bash "$ROOT/run.sh" --json --quiet --targets "$TMP/critical.conf" 2>/dev/null)
py "--quiet does not change the JSON" "len(d['records']) == 1"

bash "$ROOT/run.sh" --json list >/dev/null 2>&1; rc=$?
[[ $rc -eq 2 ]] && ok "--json with 'list' is a usage error (2)" || bad "--json with 'list' is a usage error (got $rc)"

echo
if ((FAILS == 0)); then echo "test_json: all passed"; exit 0; fi
echo "test_json: $FAILS failed"
exit 1
