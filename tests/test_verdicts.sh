#!/usr/bin/env bash
# tests/test_verdicts.sh - exercises the verdict rules with synthetic records.
#
#   bash tests/test_verdicts.sh
#
# No network and no fake servers: verdicts are pure logic over records, so the
# records are built with record_emit and fed in through RUN_RECORDS.

ROOT="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=../scripts/verdicts.sh
source "$ROOT/scripts/verdicts.sh"

fails=0
RUN_RECORDS=()

reset() { RUN_RECORDS=(); }

# add STATUS CATEGORY NAME TYPE TARGET CRITICAL DETAIL REASON
add() {
  RUN_RECORDS+=("$(record_emit "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" "a hint" 10)")
}

# t DESCRIPTION CATEGORY WANT_STATUS WANT_SUMMARY_REGEX WANT_ADVICE_REGEX
# Both regexes are always present; "" means "do not check that text".
t() {
  local desc=$1 cat=$2 want_status=$3 want_sum=$4 want_adv=$5 i idx=-1 ok=1
  verdicts_compute
  for i in "${!V_CATEGORY[@]}"; do [[ ${V_CATEGORY[i]} == "$cat" ]] && idx=$i; done
  if ((idx < 0)); then
    printf 'FAIL  %-44s -> no verdict for category %s\n' "$desc" "$cat"
    fails=$((fails + 1)); return
  fi
  [[ ${V_STATUS[idx]} == "$want_status" ]] || ok=0
  [[ -z $want_sum || ${V_SUMMARY[idx]} =~ $want_sum ]] || ok=0
  [[ -z $want_adv || ${V_ADVICE[idx]} =~ $want_adv ]] || ok=0
  if ((ok)); then
    printf 'PASS  %-44s -> %s\n' "$desc" "${V_STATUS[idx]}"
  else
    printf 'FAIL  %-44s -> got %s\n      summary=[%s]\n      advice=[%s]\n      want %s sum=[%s] adv=[%s]\n' \
      "$desc" "${V_STATUS[idx]}" "${V_SUMMARY[idx]}" "${V_ADVICE[idx]}" \
      "$want_status" "$want_sum" "$want_adv"
    fails=$((fails + 1))
  fi
}

st() { if [[ -n $1 ]]; then echo FAIL; else echo PASS; fi; }

# git_set SSH22_REASON SSH443_REASON HTTPS_REASON   ("" = that check passed)
git_set() {
  reset
  add "$(st "$3")" git "GitHub HTTPS"     http https://github.com/ yes "d" "$3"
  add "$(st "$1")" git "GitHub SSH"       ssh  github.com:22       yes "d" "$1"
  add "$(st "$2")" git "GitHub SSH (443)" ssh  ssh.github.com:443  no  "d" "$2"
}

# apt_set HTTP_REASON HTTPS_REASON [HTTPS_HOST]
apt_set() {
  reset
  add "$(st "$1")" apt "Mirror 80"  http "http://archive.ubuntu.com/ubuntu/dists/noble/Release" yes "d" "$1"
  add "$(st "$2")" apt "Mirror 443" http "https://${3:-archive.ubuntu.com}/ubuntu/dists/noble/Release" no "d" "$2"
}

echo "== git =="
git_set "" "" ""
t "all pass"                          git OK      'SSH on port 22 works' ''
git_set TCP_TIMEOUT "" ""
t "22 dropped, 443 works"             git PARTIAL 'no answer.*port-22 filtering' 'HostName ssh\.github\.com'
t "advice has the Host/Port block"    git PARTIAL '' 'Host github\.com.*Port 443'
git_set TCP_REFUSED "" ""
t "22 refused, 443 works"             git PARTIAL 'actively rejected.*port-22 filtering' ''
git_set BANNER_MISSING "" ""
t "22 banner dropped, 443 works"      git PARTIAL 'protocol-aware filtering' ''
git_set DNS_NXDOMAIN "" ""
t "22 fails at DNS: not a port issue" git PARTIAL 'not a port problem' ''
git_set TCP_ERROR "" ""
t "22 odd error: no filtering claim"  git PARTIAL 'failed \(TCP_ERROR\).*problem specific to port 22' ''
git_set TCP_TIMEOUT TCP_TIMEOUT ""
t "both ssh fail, https ok"           git PARTIAL 'not enough to say' 'set-url origin https://github\.com'
git_set TCP_TIMEOUT TCP_TIMEOUT TCP_TIMEOUT
t "everything fails"                  git FAIL    'general connectivity' 'yaznet env'
git_set "" TCP_TIMEOUT ""
t "22 ok, 443 down: still OK"         git OK      'SSH on port 22 works' ''
git_set "" "" TCP_TIMEOUT
t "ssh ok, https down"                git PARTIAL 'HTTPS failed \(TCP_TIMEOUT\)' ''
reset
add PASS git "GitHub SSH" ssh github.com:22 yes d ""
t "no 443 check: generic rule"        git OK      'All checks passed' ''

echo
echo "== apt =="
apt_set "" ""
t "both pass"                         apt OK      'reachable on port 80 and over HTTPS' ''
apt_set TCP_TIMEOUT ""
t "80 dropped, https ok, same host"   apt PARTIAL 'archive\.ubuntu\.com.*points to port-80 filtering' 'https://archive\.ubuntu\.com'
apt_set TCP_TIMEOUT "" mirror.example.org
t "different hosts: not conclusive"   apt PARTIAL 'does not prove port 80 is filtered' ''
apt_set DNS_NXDOMAIN ""
t "80 fails at DNS: not conclusive"   apt PARTIAL 'not conclusive' ''
apt_set "" TLS_INTERCEPT
t "https shows interception"          apt PARTIAL 'TLS interception' 'keep using HTTP'
apt_set TCP_TIMEOUT TCP_TIMEOUT
t "both fail"                         apt FAIL    'No Ubuntu mirror answered' 'local mirror'
apt_set DNS_NXDOMAIN DNS_NXDOMAIN
t "both fail at DNS"                  apt FAIL    'DNS problem, not port filtering' ''
reset
add WARN apt "Mirror 80"  http "http://archive.ubuntu.com/x" yes d HTTP_4XX
add PASS apt "Mirror 443" http "https://archive.ubuntu.com/x" no d ""
t "4xx on port 80 is not a block"     apt PARTIAL 'Works, with warnings' ''

echo
echo "== generic rule =="
reset
add PASS cordatus "Main site" http https://cordatus.ai/ yes d ""
add PASS cordatus "Server"    tcp  1.2.3.4:1035         no  d ""
t "all pass"                          cordatus OK      'All checks passed \(2\)' ''
reset
add PASS cordatus "Main site" http https://cordatus.ai/ yes d ""
add FAIL cordatus "Server"    tcp  1.2.3.4:1035         yes d TCP_TIMEOUT
t "critical failure"                  cordatus FAIL    '1 of 2.*Failed: Server \(TCP_TIMEOUT\)' 'Server: a hint'
reset
add PASS cordatus "Main site" http https://cordatus.ai/ yes d ""
add FAIL cordatus "Server"    tcp  1.2.3.4:1035         no  d TCP_TIMEOUT
t "non-critical failure only"         cordatus PARTIAL 'Failed: Server' ''
reset
add PASS cordatus "Main site" http https://cordatus.ai/ yes d ""
add WARN cordatus "Download"  throughput http://x/f      yes d SLOW
t "warning only"                      cordatus PARTIAL 'warnings: Download \(SLOW\)' ''
reset
add SKIP cordatus "Main site" http https://cordatus.ai/ yes d CONFIG_ERROR
add SKIP cordatus "Server"    tcp  1.2.3.4:1035         no  d ""
t "all skipped"                       cordatus UNKNOWN 'Nothing could be checked' ''
reset
add PASS cordatus "Main site" http https://cordatus.ai/ yes d ""
add SKIP cordatus "Model download" throughput URL_TBD    yes d ""
t "critical skip: not OK"        cordatus INCOMPLETE 'All checks that ran passed \(1\).*Not checked: Model download' ''
reset
add PASS cordatus "Main site" http https://cordatus.ai/ yes d ""
add SKIP cordatus "Server"    tcp  1.2.3.4:1035         no  d ""
t "non-critical skip: still OK"  cordatus OK 'All checks that ran passed.*Not checked: Server' ''
reset
add SKIP git "GitHub HTTPS"     http https://github.com/ yes d ""
add PASS git "GitHub SSH"       ssh  github.com:22       yes d ""
add PASS git "GitHub SSH (443)" ssh  ssh.github.com:443  no  d ""
t "git rule, critical skip"      git INCOMPLETE 'SSH on port 22 works.*Not checked: GitHub HTTPS' ''

echo
echo "== several categories, order, json =="
reset
add PASS zeta  "A" tcp h:1 no d ""
add FAIL alpha "B" tcp h:2 no d TCP_TIMEOUT
verdicts_compute
order="${V_CATEGORY[*]}"
if [[ $order == "zeta alpha" ]]; then echo "PASS  categories keep run order -> $order"
else echo "FAIL  categories keep run order -> got [$order]"; fails=$((fails + 1)); fi

reset
add PASS x "n" tcp h:1 yes d ""
verdicts_compute
got=$(verdict_to_json 0)
want='{"category":"x","status":"OK","summary":"All checks passed (1).","advice":[]}'
if [[ $got == "$want" ]]; then echo "PASS  json for a simple verdict"
else echo "FAIL  json for a simple verdict"; echo "      got  $got"; echo "      want $want"; fails=$((fails + 1)); fi

git_set TCP_TIMEOUT "" ""
verdicts_compute
got=$(verdict_to_json 0)
if [[ $got == *'"advice":["Make git use SSH over port 443.'*'"  Host github.com"'* ]]; then
  echo "PASS  json advice is an array of lines"
else
  echo "FAIL  json advice is an array of lines"; echo "      got $got"; fails=$((fails + 1))
fi

echo
echo "== render (look at it) =="
git_set TCP_TIMEOUT "" ""
verdicts_compute
verdicts_render

echo
if ((fails == 0)); then echo "test_verdicts: all passed"; exit 0; fi
echo "test_verdicts: $fails failed"
exit 1
