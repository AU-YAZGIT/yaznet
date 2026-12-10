<div align="center">

# yaznet

```text
  ___    ___  ________   ________   ________    _______   _________
 |\  \  /  /||\   __  \ |\_____  \ |\   ___  \ |\  ___ \ |\___   ___\
  \ \  \/  / /\ \  \|\  \ \|___/  /|\ \  \\ \  \\ \   __/|\|___ \  \_|
   \ \    / /  \ \   __  \    /  / / \ \  \\ \  \\ \  \_|/__   \ \  \
    \/  /  /    \ \  \ \  \  /  /_/__ \ \  \\ \  \\ \  \_|\ \   \ \  \
  __/  / /       \ \__\ \__\|\________\\ \__\\ \__\\ \_______\   \ \__\
 |\___/ /         \|__|\|__| \|_______| \|__| \|__| \|_______|    \|__|
 \|___|/                                                                
```

**Know whether this network is ready for YAZGIT Hackathon 2026.**

A lightweight network-readiness checker for GitHub, APT and Cordatus services.

[English](README.md) · [Türkçe](README.tr.md)

</div>

---

Campus and event networks can quietly block the services developers depend on: SSH, package mirrors, or UDP-based connections. A port being open does not necessarily mean the service behind it is usable.

**yaznet checks the actual protocol response**, explains what failed, and suggests a workaround when one is known.

- **Lightweight:** pure Bash, `curl`, and standard system utilities.
- **No root required:** no daemon, background service, or telemetry.
- **Configurable:** targets live in a plain-text configuration file.
- **Privacy-conscious:** nothing is uploaded automatically.

## Quick start

### Install

```bash
bash scripts/install.sh
```

The installer copies yaznet to `~/.local/share/yaznet` and creates a command link at `~/.local/bin/yaznet`. If that directory is not in your `PATH`, it prints the line you need to add. It does not edit your shell configuration.

### Run

```bash
yaznet
```

Prefer not to install it? Run it directly from the repository:

```bash
bash run.sh
```

**Requirements:** Bash 4.3+, `curl`, `getent`, and standard coreutils. Optional checks are skipped with an explanation when their required tools are unavailable. yaznet does not ask you to install packages: the package manager may be the very thing you are testing.

## What yaznet checks

| Area | Probe | What it verifies |
|---|---|---|
| Git | GitHub HTTPS | A complete HTTPS request, HTTP status, and TLS certificate issuer |
| Git | GitHub SSH (22) | An actual `SSH-2.0-` server banner |
| Git | GitHub SSH (443) | SSH over `ssh.github.com:443`, a common alternative when port 22 is filtered |
| APT | Ubuntu mirror (80 / 443) | Whether the mirror's `Release` file can be retrieved |
| Cordatus | Main website | HTTPS connectivity to the site |
| Cordatus | STUN/TURN | A UDP STUN binding request and response |
| Cordatus | Server TCP 1035 | Whether a TCP connection can be established |
| Cordatus | Model download | Throughput measurement — **not implemented yet** |

Targets are defined in [`config/targets.conf`](config/targets.conf).

## Example output

The following is a representative run. Hostname, SSID, certificate details, and private addresses have been redacted.

```text
yaznet 0.1.0
  Targets:       ~/.local/share/yaznet/config/targets.conf
  Timeout:       5s per probe, 60s total

Environment
  OS:                Ubuntu
  OS version:        24.04
  WSL:               Yes (WSL2)
  Hostname:          my-laptop
  Interface:         eth0
  Local IP:          <private-ip>
  Default gateway:   <private-ip>
  DNS servers:       <private-ip>

Network
  SSID:              Example-WiFi
  WSL networking:    nat
  Fingerprint:       abcdef012345
  Gateway network:   <private-ip>/24
  Upstream DNS:      <private-ip>
  Local time:        2026-12-10 07:20 +0300

Git
  PASS  GitHub HTTPS               694 ms  HTTP 200
  PASS  GitHub SSH                 482 ms  banner: SSH-2.0-53fa68c0
  PASS  GitHub SSH (443)           374 ms  banner: SSH-2.0-53fa68c0

APT
  PASS  Ubuntu mirror 80          1159 ms  HTTP 200
  PASS  Ubuntu mirror 443          604 ms  HTTP 200

Cordatus
  PASS  Main site                  369 ms  HTTP 200
  PASS  STUN/TURN                   92 ms  STUN binding success
  PASS  Server TCP 1035             90 ms  connected
  SKIP  Model download                     no check implemented

Summary: 8 passed, 0 warnings, 0 failed, 1 skipped

Verdicts
  Git        OK         HTTPS works. SSH on port 22 works. SSH on port 443 works too.
  Apt        OK         Mirror reachable on port 80 and over HTTPS.
  Cordatus   INCOMPLETE All checks that ran passed. Model download was not checked.
```

`INCOMPLETE` is not the same as `FAIL`: all executed checks may have passed, while a critical check remains unimplemented or could not run.

## Understanding the results

### Check statuses

| Status | Meaning |
|---|---|
| `PASS` | The check succeeded. |
| `WARN` | The check works, but with a caveat (for example, it is slow). |
| `FAIL` | The check failed. A critical failure makes the run exit with code `1`. |
| `SKIP` | The check did not run: it may be unimplemented, missing a required tool, or outside the time budget. |

### Failure reason codes

A failure includes a reason code to help distinguish a network restriction from another kind of problem.

| Code | Meaning |
|---|---|
| `DNS_NXDOMAIN` / `DNS_TIMEOUT` | The name does not exist, or the DNS resolver did not respond in time. |
| `TCP_TIMEOUT` | The connection timed out; packets may be silently dropped. |
| `TCP_REFUSED` | The connection was actively refused. |
| `TCP_ERROR` | The connection failed for another reason; check the accompanying detail. |
| `TLS_INTERCEPT` | The certificate issuer was unexpected, which may indicate proxying or TLS inspection. |
| `HTTP_4XX` / `HTTP_5XX` | The server returned an HTTP error. This alone does not prove the network is blocked. |
| `BANNER_MISSING` | The port accepted a connection, but the server disconnected before sending its expected banner. |
| `UDP_NO_REPLY` | No UDP response arrived in time; UDP may be filtered, or no service may be listening. |
| `SLOW` | The service works, but below the configured speed threshold. |
| `TOOL_MISSING` | A tool required by the check is not installed. |
| `CONFIG_ERROR` | The target configuration line could not be used. |

### Category verdicts

A verdict combines the checks in a category into an overall conclusion. When possible, it also provides a workaround. For example, if SSH on port 22 fails but SSH on port 443 works, yaznet prints the corresponding `~/.ssh/config` configuration.

| Verdict | Meaning |
|---|---|
| `OK` | Every check that ran passed. |
| `PARTIAL` | A check failed but an alternative works, only non-critical checks failed, or warnings were reported. |
| `FAIL` | A critical check failed and no working alternative was found. |
| `INCOMPLETE` | Every check that ran passed, but a critical check did not run. |
| `UNKNOWN` | No checks could be completed. |

yaznet avoids overstating what a probe proves. A failed connection alone does not establish that a firewall is responsible. It points to port filtering only when there is supporting evidence, such as the same service responding on an alternative port.

## Usage

```bash
yaznet                       # Run all checks
yaznet check <category>      # Run one category (git, apt, cordatus, ...)
yaznet list                 # List categories and targets
yaznet env                  # Show environment and network information
yaznet uninstall            # Uninstall; keep saved results
yaznet --version
yaznet --help
```

### Command-line options

| Option | Description |
|---|---|
| `--timeout N` | Seconds allowed per probe (default: `5`). |
| `--targets FILE` | Use a specific targets file. |
| `--json` | Print one JSON document instead of the human-readable report (`run` and `check`). |
| `--no-color` / `--color` | Disable or force terminal colours. |
| `--quiet` | Show only checks that did not pass. |
| `--verbose` | Include each check's target. |
| `--skip-throughput` | Skip the throughput check. |
| `--purge` | With `uninstall`, also delete saved results. |

### Environment variables

| Variable | Description |
|---|---|
| `YAZNET_TIMEOUT` | Default timeout in seconds per probe. |
| `YAZNET_BUDGET` | Total run budget in seconds (default: `60`). Checks that cannot start within the budget are skipped. |
| `YAZNET_BANNER` | Banner display: `auto` (default; only in a terminal), `always`, or `never`. |
| `NO_COLOR` | Disable colour output. |

**Exit codes**

- `0` — all critical checks passed.
- `1` — at least one critical check failed.
- `2` — usage or internal error.

These exit codes make yaznet suitable for scripts and automated setup checks.

## JSON output

Use `--json` to emit exactly one JSON document on standard output. The human-readable report is suppressed, and `--quiet` does not change JSON output.

```bash
yaznet --json > run.json
yaznet --json | python3 -m json.tool
yaznet check git --json
```

A shortened example:

```json
{
  "yaznet": "0.1.0",
  "generated": "2026-12-10T07:18:34+03:00",
  "scope": "all",
  "environment": {
    "os": "Ubuntu",
    "os_version": "24.04",
    "wsl": "2",
    "interface": "eth0"
  },
  "summary": {
    "pass": 8,
    "warn": 0,
    "fail": 0,
    "skip": 1,
    "critical_failed": 0
  },
  "records": [
    {
      "status": "PASS",
      "category": "git",
      "name": "GitHub HTTPS",
      "type": "http",
      "target": "https://github.com/",
      "critical": true,
      "detail": "HTTP 200",
      "reason": "",
      "hint": "",
      "elapsed_ms": 623
    }
  ],
  "verdicts": [
    {
      "category": "git",
      "status": "OK",
      "summary": "HTTPS works. SSH on port 22 works. SSH on port 443 works too.",
      "advice": []
    }
  ],
  "exit_code": 0
}
```

Unknown values are represented as `null`. JSON output does not include your hostname, local IP, username, or raw gateway and DNS addresses. It does include the network name (SSID). The network fingerprint is a hash derived from the gateway subnet and DNS servers; it is intended as a grouping hint, not proof that two devices are on the same physical network.

## Network identity

On WSL, the gateway and DNS addresses visible inside Linux belong to WSL's virtual network. They do not identify the Wi-Fi network your computer is connected to.

To avoid reporting misleading network information, yaznet queries Windows through `powershell.exe` for the actual default gateway, DNS servers, connection type, and connection profile name (usually the SSID). If Windows cannot be queried, yaznet leaves the network name and fingerprint empty rather than substituting WSL's virtual values.

On native Linux, yaznet uses the system's own gateway and DNS information. A network name is not available through this method.

The fingerprint is only a grouping hint: different networks can share the same address layout, and a large campus network can contain multiple subnets.

## Targets and configuration

Targets are stored in [`config/targets.conf`](config/targets.conf). Each non-comment line follows this format:

```text
category | name | type | target | critical | hint
```

- **`type`** — `dns`, `tcp`, `http`, `ssh`, `stun`, or `throughput`. An unknown type is reported as `SKIP` rather than causing a crash.
- **`critical`** — `yes` or `no`. Only critical failures cause exit code `1`.
- **`hint`** — a suggested workaround, or `-` if there is none. It is shown when the check fails.
- Blank lines and lines beginning with `#` are ignored.
- A `[meta]` section contains reusable values, such as the Cordatus server address. `${NAME}` references in a name, target, or hint are replaced using values from this section.

Pass a different configuration file for a single run:

```bash
yaznet --targets ./my-targets.conf
```

Your personal configuration at `~/.config/yaznet/targets.conf` is preserved when yaznet is reinstalled.

## Install, update and uninstall

```bash
bash scripts/install.sh       # Install or reinstall
yaznet uninstall              # Remove yaznet, keep saved results
yaznet uninstall --purge      # Remove yaznet and saved results
```

| Item | Location |
|---|---|
| Application files | `~/.local/share/yaznet/` |
| Command | `~/.local/bin/yaznet` (symlink) |
| Saved results | `~/.local/state/yaznet/` |
| Personal configuration | `~/.config/yaznet/` |

Installing or reinstalling does not overwrite saved results or personal configuration. The installer works offline, so a copy from a USB drive or a source archive is sufficient.

The uninstaller removes only files yaznet can identify as its own. A directory without its marker file, or a symlink pointing somewhere else, is left untouched. To update yaznet, run the installer again from a newer copy.

## Privacy

yaznet contacts only the targets defined in your configuration. It does not upload results or store them by default.

Keep in mind:

- The terminal report includes your hostname and local network addresses. Redact these before sharing it publicly.
- JSON output omits your hostname, local IP, username, and raw gateway and DNS addresses.
- JSON output **does include your network name (SSID)**.

## Development

Tests use local fake servers to simulate open connections, closed ports, silent drops, and servers that disconnect before sending a banner. No external network connection is required. The test listeners require `python3`.

```bash
just test                 # Run all tests
just test -v verdicts     # Verbose tests matching "verdicts"
just lint                 # bash -n; shellcheck when installed
just check                # Lint + tests
just demo                 # Render example output with fake data
```

`just` is optional shorthand. The test runner can also be called directly:

```bash
bash tests/run_all.sh
bash tests/run_all.sh -v verdicts
```

Every `tests/test_*.sh` file is discovered automatically and must return a non-zero exit code when a test fails.

### Repository layout

```text
run.sh                  Entry point (installed as `yaznet`)
config/targets.conf     Probe targets and configuration
scripts/                Main logic, output, environment, network identity,
                        installer, verdicts, JSON, and protocol checks
tests/                  Module tests and test runner
docs/ARCHITECTURE.md    Architecture and design notes
results/                Development runs (git-ignored)
```

For implementation details, see [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), which documents the record format, failure taxonomy, and verdict rules.

## Project status

### Implemented

- DNS, TCP, HTTP (including TLS issuer), SSH banner, and STUN checks
- Git and APT category verdicts
- Environment and network identity reporting
- JSON output
- Installation and uninstallation

### Not implemented yet

- **Throughput / model download:** the check is not implemented and its download URL is not configured (`THROUGHPUT_URL = URL_TBD` in `targets.conf`). The Cordatus model-download probe is therefore skipped, and the Cordatus verdict is `INCOMPLETE`.
- **`export`, `history`, and `update`:** these commands are part of the design but currently report that they are unavailable.

---

<sub>Built for developers who need to know whether the network is ready before the event starts.</sub>
