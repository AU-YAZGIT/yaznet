# shellcheck shell=bash
# scripts/environment.sh
#
# Collects information about the participant's environment and network setup.
# This file is meant to be sourced (by scripts/main.sh), not executed.
# Sourcing it only defines functions; nothing runs until a function is called.
#
# Conventions
#   - Every get_* function prints ONE value (or one value per line) to stdout
#     and returns 0 on success. If the information is unavailable it prints
#     nothing and returns 1. Use it as:  value=$(get_local_ip) || value=""
#   - detect_environment calls all collectors and stores the results in the
#     ENV_* variables below, so other modules never need to parse display output.
#   - Missing values are stored as empty strings (or an empty array).
#   - This file does not change shell options (no set -e/-u) and uses no root.

# --- Results populated by detect_environment ------------------------------
ENV_DETECTED="false"          # "true" once detect_environment has run
ENV_OS_NAME=""                # e.g. "Ubuntu", "Fedora Linux"
ENV_OS_VERSION=""             # e.g. "22.04"
ENV_IS_WSL="false"            # "true" or "false"
ENV_WSL_VERSION="none"        # "none", "1", "2" or "unknown"
ENV_HOSTNAME=""
ENV_NETWORK_INTERFACE=""      # e.g. "eth0", "enp3s0", "wlp2s0"
ENV_LOCAL_IP=""
ENV_DEFAULT_GATEWAY=""
ENV_DNS_SERVERS=()            # array, one DNS server per element

# --- Internal helpers -------------------------------------------------------

# Succeeds if the given command is available.
_env_have() {
  command -v "$1" >/dev/null 2>&1
}

# Reads a value from /etc/os-release in a subshell so that its variables
# (NAME, VERSION_ID, ...) never leak into the caller's environment.
_env_os_release_value() {
  local key="$1"
  [[ -r /etc/os-release ]] || return 1
  ( . /etc/os-release 2>/dev/null; printf '%s' "${!key:-}" )
}

# Converts a little-endian hex IPv4 address (as used in /proc/net/route)
# to dotted notation. Example: 0102A8C0 -> 192.168.2.1
_env_hex_to_ip() {
  local hex="$1"
  [[ ${#hex} -eq 8 ]] || return 1
  printf '%d.%d.%d.%d\n' \
    "0x${hex:6:2}" "0x${hex:4:2}" "0x${hex:2:2}" "0x${hex:0:2}" 2>/dev/null
}

# Prints "<interface> <gateway>" for the first default route listed in
# /proc/net/route. Used as a fallback when the `ip` command is missing.
_env_proc_default_route() {
  local iface dest gw flags _rest gw_ip
  [[ -r /proc/net/route ]] || return 1
  while read -r iface dest gw flags _rest; do
    # Skip the header line; default route has destination 00000000 and the
    # RTF_GATEWAY flag (0x2) set.
    [[ $dest == "00000000" ]] || continue
    (( (0x${flags} & 0x2) != 0 )) 2>/dev/null || continue
    gw_ip=$(_env_hex_to_ip "$gw") || continue
    printf '%s %s\n' "$iface" "$gw_ip"
    return 0
  done < /proc/net/route
  return 1
}

# Succeeds if the first argument is already an element of the remaining ones.
_env_in_list() {
  local needle="$1" item
  shift
  for item in "$@"; do
    [[ $item == "$needle" ]] && return 0
  done
  return 1
}

# --- Operating system -------------------------------------------------------

# Prints the OS/distribution name, e.g. "Ubuntu".
get_os_name() {
  local name=""
  name=$(_env_os_release_value NAME) || name=""
  if [[ -z $name ]] && _env_have lsb_release; then
    name=$(lsb_release -si 2>/dev/null) || name=""
  fi
  if [[ -z $name ]] && _env_have uname; then
    name=$(uname -s 2>/dev/null) || name=""
  fi
  [[ -n $name ]] || return 1
  printf '%s\n' "$name"
}

# Prints the distribution version, e.g. "22.04".
# Rolling distributions (Arch, etc.) may not define one.
get_os_version() {
  local version=""
  version=$(_env_os_release_value VERSION_ID) || version=""
  if [[ -z $version ]]; then
    version=$(_env_os_release_value BUILD_ID) || version=""
  fi
  if [[ -z $version ]] && _env_have lsb_release; then
    version=$(lsb_release -sr 2>/dev/null) || version=""
  fi
  [[ -n $version ]] || return 1
  printf '%s\n' "$version"
}

# --- WSL --------------------------------------------------------------------

# Prints "none" (native Linux), "1", "2" or "unknown" (WSL detected but the
# version could not be determined). Always returns 0.
#
# Reasoning:
#   - WSL2 kernels report e.g. "5.15.x-microsoft-standard-WSL2" (lowercase).
#   - WSL1 reports e.g. "4.4.0-19041-Microsoft" (capital M).
get_wsl_version() {
  local osrelease="" proc_version=""
  [[ -r /proc/sys/kernel/osrelease ]] && read -r osrelease < /proc/sys/kernel/osrelease
  [[ -r /proc/version ]] && read -r proc_version < /proc/version

  case "$osrelease" in
    *WSL2*|*microsoft-standard*) printf '2\n'; return 0 ;;
    *Microsoft*)                 printf '1\n'; return 0 ;;
    *microsoft*)                 printf '2\n'; return 0 ;;
  esac

  # Version string indicates WSL, or WSL environment variables are present,
  # but the kernel release did not tell us which version it is.
  case "$proc_version" in
    *icrosoft*|*WSL*) printf 'unknown\n'; return 0 ;;
  esac
  if [[ -n ${WSL_DISTRO_NAME:-} || -n ${WSL_INTEROP:-} ]]; then
    printf 'unknown\n'
    return 0
  fi

  printf 'none\n'
}

# Succeeds if running under any version of WSL.
is_wsl() {
  [[ $(get_wsl_version) != "none" ]]
}

# --- Host and network -------------------------------------------------------

# Prints the hostname.
get_hostname() {
  local name=""
  if _env_have hostname; then
    name=$(hostname 2>/dev/null) || name=""
  fi
  if [[ -z $name ]] && _env_have uname; then
    name=$(uname -n 2>/dev/null) || name=""
  fi
  if [[ -z $name && -r /proc/sys/kernel/hostname ]]; then
    read -r name < /proc/sys/kernel/hostname
  fi
  [[ -n $name ]] || return 1
  printf '%s\n' "$name"
}

# Prints the interface used for outbound traffic, without assuming its name.
# `ip route get` only performs a local routing-table lookup; no packet is sent.
# The address 1.1.1.1 is just an arbitrary public address used for that lookup.
get_network_interface() {
  local iface="" route
  if _env_have ip; then
    iface=$(ip -4 route get 1.1.1.1 2>/dev/null \
      | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}') || iface=""
    if [[ -z $iface ]]; then
      iface=$(ip -4 route show default 2>/dev/null \
        | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") { print $(i + 1); exit }}') || iface=""
    fi
  fi
  if [[ -z $iface ]]; then
    route=$(_env_proc_default_route) && iface="${route%% *}"
  fi
  [[ -n $iface ]] || return 1
  printf '%s\n' "$iface"
}

# Prints the IPv4 address of an interface. Uses the active interface when no
# argument is given.
get_local_ip() {
  local iface="${1:-}" addr=""
  if [[ -z $iface ]]; then
    iface=$(get_network_interface) || return 1
  fi

  if _env_have ip; then
    addr=$(ip -4 -o addr show dev "$iface" scope global 2>/dev/null \
      | awk '{ split($4, a, "/"); print a[1]; exit }') || addr=""
  fi
  if [[ -z $addr ]] && _env_have ifconfig; then
    addr=$(ifconfig "$iface" 2>/dev/null \
      | awk '/inet / { sub(/^addr:/, "", $2); print $2; exit }') || addr=""
  fi
  [[ -n $addr ]] || return 1
  printf '%s\n' "$addr"
}

# Prints the default gateway IPv4 address.
get_default_gateway() {
  local gw="" route
  if _env_have ip; then
    gw=$(ip -4 route show default 2>/dev/null \
      | awk '{for (i = 1; i <= NF; i++) if ($i == "via") { print $(i + 1); exit }}') || gw=""
  fi
  if [[ -z $gw ]]; then
    route=$(_env_proc_default_route) && gw="${route#* }"
  fi
  [[ -n $gw ]] || return 1
  printf '%s\n' "$gw"
}

# Prints the configured DNS servers, one per line (duplicates removed).
#
# Reads /etc/resolv.conf. On systemd-resolved systems that file usually only
# lists the local stub resolver (127.0.0.53), so the real upstream servers are
# looked up with `resolvectl` when available. If that fails, the stub address
# is reported as-is.
get_dns_servers() {
  local -a servers=() upstream=()
  local key value _rest addr

  if [[ -r /etc/resolv.conf ]]; then
    while read -r key value _rest; do
      [[ $key == "nameserver" && -n $value ]] || continue
      _env_in_list "$value" "${servers[@]}" || servers+=("$value")
    done < /etc/resolv.conf
  fi

  # Only loopback resolvers listed -> try to find the real upstream servers.
  local only_loopback="true"
  for addr in "${servers[@]}"; do
    [[ $addr == 127.* || $addr == "::1" ]] || only_loopback="false"
  done
  if [[ ${#servers[@]} -eq 0 || $only_loopback == "true" ]] && _env_have resolvectl; then
    while read -r addr; do
      [[ -n $addr ]] || continue
      _env_in_list "$addr" "${upstream[@]}" || upstream+=("$addr")
    done < <(resolvectl dns 2>/dev/null \
      | awk '{ sub(/^[^:]*:/, ""); for (i = 1; i <= NF; i++) print $i }')
    if [[ ${#upstream[@]} -gt 0 ]]; then
      servers=("${upstream[@]}")
    fi
  fi

  [[ ${#servers[@]} -gt 0 ]] || return 1
  printf '%s\n' "${servers[@]}"
}

# --- Aggregation and display ------------------------------------------------

# Runs every collector and stores the results in the ENV_* variables.
# Never fails: unavailable values are left empty.
detect_environment() {
  local line

  ENV_OS_NAME=$(get_os_name) || ENV_OS_NAME=""
  ENV_OS_VERSION=$(get_os_version) || ENV_OS_VERSION=""
  ENV_WSL_VERSION=$(get_wsl_version) || ENV_WSL_VERSION="none"
  if [[ $ENV_WSL_VERSION == "none" ]]; then
    ENV_IS_WSL="false"
  else
    ENV_IS_WSL="true"
  fi
  ENV_HOSTNAME=$(get_hostname) || ENV_HOSTNAME=""
  ENV_NETWORK_INTERFACE=$(get_network_interface) || ENV_NETWORK_INTERFACE=""
  if [[ -n $ENV_NETWORK_INTERFACE ]]; then
    ENV_LOCAL_IP=$(get_local_ip "$ENV_NETWORK_INTERFACE") || ENV_LOCAL_IP=""
  else
    ENV_LOCAL_IP=""
  fi
  ENV_DEFAULT_GATEWAY=$(get_default_gateway) || ENV_DEFAULT_GATEWAY=""

  ENV_DNS_SERVERS=()
  while read -r line; do
    [[ -n $line ]] && ENV_DNS_SERVERS+=("$line")
  done < <(get_dns_servers)

  ENV_DETECTED="true"
  return 0
}

# Prints a human-readable summary. Runs detect_environment first if needed.
display_environment() {
  local unavailable="unavailable"
  local wsl_text dns_text

  [[ $ENV_DETECTED == "true" ]] || detect_environment

  if [[ $ENV_IS_WSL == "true" ]]; then
    case "$ENV_WSL_VERSION" in
      1|2) wsl_text="Yes (WSL${ENV_WSL_VERSION})" ;;
      *)   wsl_text="Yes (version unknown)" ;;
    esac
  else
    wsl_text="No (native Linux)"
  fi

  if [[ ${#ENV_DNS_SERVERS[@]} -gt 0 ]]; then
    dns_text="${ENV_DNS_SERVERS[*]}"
  else
    dns_text="$unavailable"
  fi

  printf 'Environment\n'
  printf '  %-18s %s\n' "OS:"              "${ENV_OS_NAME:-$unavailable}"
  printf '  %-18s %s\n' "OS version:"      "${ENV_OS_VERSION:-$unavailable}"
  printf '  %-18s %s\n' "WSL:"             "$wsl_text"
  printf '  %-18s %s\n' "Hostname:"        "${ENV_HOSTNAME:-$unavailable}"
  printf '  %-18s %s\n' "Interface:"       "${ENV_NETWORK_INTERFACE:-$unavailable}"
  printf '  %-18s %s\n' "Local IP:"        "${ENV_LOCAL_IP:-$unavailable}"
  printf '  %-18s %s\n' "Default gateway:" "${ENV_DEFAULT_GATEWAY:-$unavailable}"
  printf '  %-18s %s\n' "DNS servers:"     "$dns_text"
}
