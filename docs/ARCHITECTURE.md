# yaznet: Architecture

## 1. Purpose

yaznet is a network reachability tool for hackathon participants. A participant runs one command in a WSL or Ubuntu terminal and learns, in under a minute, whether the things they need for the event are reachable from the network they are on, and if not, what to do about it.

It started as a Cordatus AI connectivity check. Cordatus AI is now one category among several. The tool answers "can I work here?", not "is Cordatus up?".

### Why it exists

- The university network (AUWifiNet) is known to filter SSH and `apt`, and its policy changes between on-hours and off-hours.
- Visiting students may use eduroam, which the organizers cannot test.
- Participants who have not pre-downloaded Cordatus (about 35 GB) must download it on the spot.
- IT has not committed to a hackathon-friendly network. Aggregated evidence from participants is the lever for changing that.

### Goals

1. One command, zero setup, works on a broken network.
2. Check the real thing (an SSH banner, an apt `Release` file, a STUN reply), not just "port open".
3. Explain failures in plain language and offer a workaround where one exists.
4. Produce a shareable summary so organizers can see who is affected.
5. Easy install and uninstall, no root required.
6. Targets live in a config file, so the list can change without code changes.

### Non-goals

- Not a general network scanner or security tool. It only probes the listed targets.
- Not a fixer. It suggests fixes and does not edit the user's system config.
- Not a bandwidth benchmark. Throughput is a sample, not a speed test.
- No daemon, no background service, no telemetry. Nothing leaves the machine unless the user exports it.

## 2. Users and environments

| User | Environment | Notes |
|---|---|---|
| Participant (typical) | WSL2 Ubuntu on Windows | NAT networking, WSL DNS proxy at 10.255.255.254 |
| Participant | Native Ubuntu | systemd-resolved stub at 127.0.0.53 |
| Participant (visiting) | Either, on eduroam | Network policy unknown |
| Organizer | Any | Reads exported summaries, edits targets |

Supported shell: bash 4+. Required tools: bash, `getent`, `curl`. Everything else is optional and must degrade gracefully with a clear "SKIP: X not installed" message. The tool never tells the user to `apt install` something, because apt may be the broken part.

## 3. Design principles

1. **No dependency on blocked things.** Pure bash plus coreutils plus curl. `/dev/tcp` and `/dev/udp` as fallbacks.
2. **Failure is a result, not an error.** No `set -e` in the runner. Checks always return a record.
3. **Parse, never source, the target list.** `targets.conf` is data.
4. **One record format** feeds the terminal, JSON, and summary outputs.
5. **Never block forever.** Every check has a timeout, and the whole run has a global budget.
6. **Honest verdicts.** Say what was proven and what was not. A failed probe is not proof of filtering unless a comparison supports it.
7. **No root.** Anything that would need root (tcpdump) is out of scope for the default run.

## 4. Command-line interface

```
yaznet                    run all checks, print report
yaznet check <category>   run one category (git, apt, cordatus, ...)
yaznet list               list categories and targets
yaznet env                show environment and network info only
yaznet --json             machine-readable output
yaznet export             write a shareable summary file (opt-in, shows contents first)
yaznet history            list past runs
yaznet update             update targets (and code, if a source is configured)
yaznet uninstall [--purge]
yaznet --version | --help
```

Flags: `--timeout N`, `--no-color`, `--quiet`, `--verbose`, `--targets FILE`, `--skip-throughput`.

Exit codes: `0` all critical checks passed, `1` at least one critical check failed, `2` usage or internal error. This lets organizers script it.

## 5. Repository layout

```
[TO BE ADDED]
```

Installed layout: code in `~/.local/share/yaznet/`, symlink in `~/.local/bin/yaznet`, results in `~/.local/state/yaznet/` (so reinstalling never deletes history).

## 6. Core concepts

### 6.1 Target

A line in `targets.conf`, pipe-separated and parsed:

```
# category | name | type | target | critical | hint
git      | GitHub HTTPS      | http  | https://github.com/                 | yes | -
git      | GitHub SSH        | ssh   | github.com:22                       | yes | Use ssh.github.com:443
git      | GitHub SSH (443)  | ssh   | ssh.github.com:443                  | no  | -
apt      | Ubuntu mirror 80  | http  | http://archive.ubuntu.com/ubuntu/dists/noble/Release  | yes | Try an HTTPS mirror
apt      | Ubuntu mirror 443 | http  | https://archive.ubuntu.com/ubuntu/dists/noble/Release | no  | -
cordatus | Main site         | http  | https://cordatus.ai/                | yes | -
cordatus | STUN/TURN         | stun  | 51.12.248.128:3478                  | yes | -
cordatus | Server TCP 1035   | tcp   | 51.12.248.128:1035                  | no  | Purpose unknown
cordatus | Model download    | throughput | URL_TBD                        | yes | -
```

Lines starting with `#` and blank lines are ignored. Unknown types produce a SKIP, not a crash. A `[meta]` section at the top can hold variables such as the Cordatus server address, so it is still changed in one place.

### 6.2 Check types

| Type | What it proves | Method | Fallback |
|---|---|---|---|
| `dns` | The system resolver resolves the name | `getent hosts` | `curl --resolve` free path, `/dev/tcp` after resolve |
| `tcp` | A TCP connection completes | `/dev/tcp` with `timeout` | `curl telnet://` |
| `http` | A full HTTP(S) request returns, plus status code and TLS issuer | `curl -sS -o /dev/null -w` | none (curl is required) |
| `ssh` | The server answers with an `SSH-2.0-` banner (not only an open port) | read first line over `/dev/tcp` | `nc` |
| `stun` | A UDP packet gets a reply | 20-byte STUN Binding Request, any reply counts **[ASSUMPTION]** | `python3` socket, `nc -u` |
| `throughput` | Sustained download works and how fast | `curl -r 0-N` for a few MB, extrapolate | none |

The STUN assumption comes from the original report (20-byte packets out, 80-byte replies in on port 3478). It must be verified against the real server before it is trusted.

### 6.3 Record

Every check emits exactly one record:

```
status     PASS | WARN | FAIL | SKIP
category   git, apt, cordatus, ...
name       human label
type       dns, tcp, http, ...
target     what was probed
critical   yes | no
detail     measured facts (status code, banner, latency, issuer)
reason     taxonomy code, see 6.4
hint       suggested workaround, if any
elapsed_ms how long it took
```

Stored one-per-line (tab-separated or JSON lines) so output renderers and exports are trivial.

### 6.4 Failure taxonomy

Failures are classified, because each means something different:

| Code | Meaning | Typical cause |
|---|---|---|
| `DNS_NXDOMAIN` | Name does not exist | Real absence, or DNS filtering |
| `DNS_TIMEOUT` | Resolver did not answer | Resolver problem |
| `TCP_TIMEOUT` | Packets silently dropped | Firewall drop |
| `TCP_REFUSED` | Port actively closed | Firewall reject or no service |
| `TLS_INTERCEPT` | Certificate issuer is unexpected | Proxy or inspection |
| `HTTP_4XX` / `HTTP_5XX` | Server answered | Not a network block by itself |
| `BANNER_MISSING` | TCP opens, then the connection is dropped | Protocol-aware filtering |
| `UDP_NO_REPLY` | No UDP response in time | UDP filtering, or no service |
| `SLOW` | Works but below threshold | Throttling or congestion |
| `TOOL_MISSING` | Optional tool absent | Environment |

The taxonomy is what turns "failed" into "port 22 is silently dropped, use SSH over 443."

### 6.5 Verdicts

`verdicts.sh` combines records into per-category conclusions, which is what the user actually reads:

```
Git        PARTIAL  HTTPS works. SSH on port 22 blocked. SSH on 443 works.
                    -> add to ~/.ssh/config:  Host github.com / HostName ssh.github.com / Port 443
APT        FAIL     Port 80 mirrors blocked. HTTPS mirror works.
                    -> switch sources to https mirrors
Cordatus   OK       Site, STUN and server reachable.
Download   SLOW     ~4 MB/s sampled. 35 GB would take about 2.4 h.
```

Rules live in one file, so they can be tuned as real data comes in.

## 7. Environment and network identity

`environment.sh` (already written) collects OS, WSL version, interface, IP, gateway, and DNS servers.

`network_id.sh` adds:

- **SSID (WSL only, best-effort):** `netsh.exe wlan show interfaces` through Windows interop. Skipped silently if interop is disabled.
- **WSL networking mode:** `wslinfo --networking-mode` where available (NAT vs mirrored).
- **Network fingerprint:** DNS servers plus gateway subnet, used to group results from participants on the same network without needing the SSID.
- **Time context:** local timestamp and an optional `mode` label (`on-hours` / `off-hours`) computed from a schedule in config. The real switchover times are unknown until IT provides them.

The SSID and fingerprint are the key to comparing eduroam against AUWifiNet.

## 8. Output

1. **Terminal (default):** environment block, one line per check with status, then the verdict block. Color if a TTY, plain otherwise.
2. **JSON (`--json`):** environment, network ID, records, verdicts.
3. **Summary (`export`):** a small text or JSON file with environment, network fingerprint, SSID, timestamp, and verdicts. The tool prints exactly what will be in it and asks before writing. It does not upload anything. The participant sends it themselves.

**Privacy:** exports exclude hostname, local IP, and username by default. The public IP is not collected unless the user opts in.

## 9. Storage

- Results: `~/.local/state/yaznet/runs/<timestamp>.jsonl`
- Latest run symlink: `~/.local/state/yaznet/latest`
- Config override: `~/.config/yaznet/targets.conf` (if present, it wins over the shipped one)

## 10. Install, update, uninstall

- **Install:** `bash scripts/install.sh`. Copies `run.sh`, `scripts/`, `config/` to `~/.local/share/yaznet/` and symlinks `~/.local/bin/yaznet`. No root. Works from a USB stick or tarball.
- **Update:** `yaznet update` refreshes `targets.conf` (and optionally code) from a configured source. It must fail gracefully, since the network may be what is broken. Offline update is a re-run of `install.sh` from a new copy.
- **Uninstall:** `yaznet uninstall` removes the symlink and the data directory. `--purge` also removes saved results.

## 11. Testing

- **Unit tests** for parsers (`targets.conf`, the hex route parser, record format).
- **Fake targets:** local `nc` or Python listeners to simulate open, closed, silent-drop, and banner-then-drop behavior, so each failure code can be tested without the university network.
- **Environment matrix:** native Ubuntu, WSL2 NAT, WSL2 mirrored, systemd-resolved on and off.
- **ShellCheck** in CI or pre-commit.
- **Field test:** run on AUWifiNet in on-hours and off-hours, on a hotspot as a baseline, and on eduroam via a visiting student.

## 12. Risks and open questions

| # | Item | Impact |
|---|---|---|
| 1 | Exact host(s) serving the 35 GB Cordatus download | Decides the most important check and the allowlist request |
| 2 | On-hours/off-hours switchover times | Needed for the mode label and for warning mid-download |
| 3 | STUN request validity against the real server **[ASSUMPTION]** | The UDP check may need a different probe |
| 4 | Purpose of TCP 1035 | Marked non-critical until known |
| 5 | eduroam policy for visitors | Unknown. Needs a test account or a visiting student |
| 6 | Whether bash `/dev/udp` can receive replies | It can send but not read easily, so the fallback chain matters |
| 7 | Time budget of a full run | Many timeouts add up, so we need parallel checks or short per-check limits |
| 8 | How participants return exports | Chat form, shared sheet, or on-site check-in |

## 13. Milestones

1. **Skeleton:** `run.sh`, `main.sh`, record format, terminal output, install and uninstall.
2. **Basic checks:** DNS, TCP, HTTP/TLS with the new `targets.conf`.
3. **Protocol checks:** SSH banner, STUN.
4. **Throughput check** and the 35 GB estimate.
5. **Verdicts and hints**, then JSON and export.
6. **Field test** on both networks, in both modes. Adjust targets and thresholds.
7. **Polish:** README, printed cheat sheet or QR code, USB distribution copy.
