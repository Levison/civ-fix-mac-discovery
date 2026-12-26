#!/bin/bash
# Set up a Mac so Civilization VI Local Network play can reach other
# clients on the same ZeroTier network.
#
# Usage:
#   ./setup-civ6-lan-mac.sh
#   ./setup-civ6-lan-mac.sh <network-id>
#   ./setup-civ6-lan-mac.sh --check
#   ./setup-civ6-lan-mac.sh --check <network-id>
#
# First-time setup asks the player to paste the network ID. Later runs
# reuse the saved ID. ZeroTier is left disabled at boot. Rerun this
# script to start it for a play session.

set -euo pipefail

ZT_PKG_URL="https://download.zerotier.com/dist/ZeroTier%20One.pkg"
ZT_HOME="/Library/Application Support/ZeroTier/One"
ZT_PLIST="/Library/LaunchDaemons/com.zerotier.one.plist"
ZT_LABEL="system/com.zerotier.one"
HELPER_PATH="/usr/local/libexec/civ6-lan-broadcast-route.sh"
PLIST_PATH="/Library/LaunchDaemons/com.civ6.lan.broadcast-route.plist"
STATE_DIR="/usr/local/etc/civ6-lan"
NWID_FILE="${STATE_DIR}/network-id"
CIV_APP_DEFAULT="${HOME}/Library/Application Support/Steam/steamapps/common/Sid Meier's Civilization VI/Civ6.app"
STEAM_APP="/Applications/Steam.app"
APP_JSON_REL="Contents/AspyrAssets/global/String/App.json"
FIREWALL="/usr/libexec/ApplicationFirewall/socketfilterfw"

CHECK_ONLY=0
NWID=""

usage() {
  cat <<'EOF'
Set up this Mac for Civilization VI LAN play over ZeroTier.

Usage:
  ./setup-civ6-lan-mac.sh
  ./setup-civ6-lan-mac.sh <network-id>
  ./setup-civ6-lan-mac.sh --check
  ./setup-civ6-lan-mac.sh --check <network-id>

On first-time setup, paste the ZeroTier network ID when asked. After that,
rerunning the script needs no ID. The script installs ZeroTier if needed,
starts it for this session, joins the network, keeps LAN broadcasts pointed
at the ZeroTier interface, and allows Civilization VI through the macOS
firewall when the game is already installed.

ZeroTier is configured not to load on boot. After a restart, rerun this
script to turn it on again.

Steam sign-in, the ZeroTier authorization click, the macOS Local Network
prompt, and the in-game Local Network lobby still have to be done by hand.
EOF
}

log() {
  printf '%s\n' "$*"
}

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

need_macos() {
  [ "$(uname -s)" = "Darwin" ] || die "this script is for macOS"
}

parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -h|--help)
        usage
        exit 0
        ;;
      --check)
        CHECK_ONLY=1
        ;;
      --)
        shift
        break
        ;;
      -*)
        die "unknown option: $1"
        ;;
      *)
        if [ -n "${NWID}" ]; then
          die "pass only one network id"
        fi
        NWID="$1"
        ;;
    esac
    shift
  done

  resolve_nwid
  validate_nwid
}

saved_nwid() {
  if [ -r "${NWID_FILE}" ]; then
    tr -d '[:space:]' < "${NWID_FILE}"
  elif [ -f "${NWID_FILE}" ]; then
    sudo cat "${NWID_FILE}" | tr -d '[:space:]'
  fi
}

resolve_nwid() {
  local saved=""
  if [ -n "${NWID}" ]; then
    return 0
  fi

  saved="$(saved_nwid || true)"
  if [ -n "${saved}" ]; then
    NWID="${saved}"
    log "Using saved ZeroTier network ID ${NWID}."
    return 0
  fi

  if [ -t 0 ]; then
    printf 'Paste the ZeroTier network ID: '
  fi
  if ! IFS= read -r NWID; then
    die "first-time setup needs the ZeroTier network ID"
  fi
  NWID="$(printf '%s' "${NWID}" | tr -d '[:space:]')"
  if [ -z "${NWID}" ]; then
    die "first-time setup needs the ZeroTier network ID"
  fi
}

validate_nwid() {
  case "${NWID}" in
    [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F])
      ;;
    *)
      die "network id must be 16 hex characters"
      ;;
  esac
  NWID="$(printf '%s' "${NWID}" | tr 'A-F' 'a-f')"
}

save_nwid() {
  sudo mkdir -p "${STATE_DIR}"
  printf '%s\n' "${NWID}" | sudo tee "${NWID_FILE}" >/dev/null
  sudo chmod 644 "${NWID_FILE}"
}

zt_cli() {
  if [ "$(id -u)" -eq 0 ]; then
    zerotier-cli "$@"
  else
    sudo zerotier-cli "$@"
  fi
}

find_civ_app() {
  if [ -d "${CIV_APP_DEFAULT}" ]; then
    printf '%s\n' "${CIV_APP_DEFAULT}"
    return 0
  fi
  return 1
}

civ_version() {
  local app="$1"
  local json="${app}/${APP_JSON_REL}"
  if [ -f "${json}" ]; then
    python3 - "${json}" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
version = re.search(r'"App\.WinFileVersion"\s*:\s*"([^"]+)"', text)
build = re.search(r'"App\.WinFileVersionStr"\s*:\s*"([^"]+)"', text)
print("%s %s" % (
    version.group(1) if version else "?",
    build.group(1) if build else "",
))
PY
  else
    printf 'unknown\n'
  fi
}

network_field() {
  local field="$1"
  zt_cli -j listnetworks | python3 -c '
import json, sys
nwid, field = sys.argv[1], sys.argv[2]
nets = json.load(sys.stdin)
for net in nets:
    if net.get("nwid") == nwid:
        value = net.get(field)
        if isinstance(value, bool):
            print("true" if value else "false")
        elif isinstance(value, list):
            print(",".join(str(item) for item in value))
        elif value is None:
            print("")
        else:
            print(value)
        break
' "${NWID}" "${field}"
}

broadcast_route_iface() {
  route -n get 255.255.255.255 2>/dev/null | awk '/interface:/{print $2; exit}'
}

zerotier_boot_disabled() {
  sudo launchctl print-disabled system 2>/dev/null | grep -q '"com.zerotier.one" => disabled'
}

print_check() {
  local civ_app=""
  log "Civilization VI LAN check"
  log "network id: ${NWID}"

  if command -v zerotier-cli >/dev/null 2>&1; then
    if zerotier_boot_disabled; then
      log "zerotier boot: disabled"
    else
      log "zerotier boot: enabled"
    fi
    log "zerotier: $(zt_cli info 2>/dev/null || echo 'cli present, service not running')"
  else
    log "zerotier: not installed"
  fi

  if command -v zerotier-cli >/dev/null 2>&1 && zt_cli info >/dev/null 2>&1; then
    local status iface addrs bcast
    status="$(network_field status || true)"
    iface="$(network_field portDeviceName || true)"
    addrs="$(network_field assignedAddresses || true)"
    bcast="$(network_field broadcastEnabled || true)"
    log "join status: ${status:-not joined}"
    log "zerotier interface: ${iface:-none}"
    log "zerotier address: ${addrs:-none}"
    log "network broadcastEnabled: ${bcast:-unknown}"
    log "route to 255.255.255.255: $(broadcast_route_iface || echo unknown)"
  fi

  if civ_app="$(find_civ_app)"; then
    log "civ app: ${civ_app}"
    log "civ version: $(civ_version "${civ_app}")"
  else
    log "civ app: not installed"
  fi

  if [ -d "${STEAM_APP}" ]; then
    log "steam: installed"
  else
    log "steam: not installed"
  fi

  log "firewall: $(${FIREWALL} --getglobalstate 2>/dev/null || echo unknown)"
}

install_zerotier() {
  if command -v zerotier-cli >/dev/null 2>&1 && [ -x /usr/local/bin/zerotier-cli ]; then
    log "ZeroTier is already installed."
    return 0
  fi

  log "Installing ZeroTier One..."
  local pkg
  pkg="$(mktemp -t ZeroTierOne).pkg"
  curl -fL --retry 4 --retry-delay 2 -o "${pkg}" "${ZT_PKG_URL}"
  sudo installer -pkg "${pkg}" -target /
  rm -f "${pkg}"

  if ! command -v zerotier-cli >/dev/null 2>&1; then
    die "ZeroTier installed, but zerotier-cli is not on PATH yet. Approve the system extension if macOS asked, then run this script again."
  fi
}

disable_zerotier_boot() {
  [ -f "${ZT_PLIST}" ] || die "ZeroTier launch daemon is missing"
  sudo launchctl disable "${ZT_LABEL}"
  log "ZeroTier will stay off after reboot until this script is run again."
}

start_zerotier_for_session() {
  [ -f "${ZT_PLIST}" ] || die "ZeroTier launch daemon is missing"

  # A disabled daemon cannot be bootstrapped, so enable it long enough to
  # start this session, then disable boot loading again.
  sudo launchctl enable "${ZT_LABEL}"
  sudo launchctl bootstrap system "${ZT_PLIST}" >/dev/null 2>&1 || true
  sudo launchctl kickstart "${ZT_LABEL}" >/dev/null 2>&1 || true
  sudo launchctl disable "${ZT_LABEL}"
}

wait_for_zerotier() {
  local i=0
  while [ "${i}" -lt 30 ]; do
    if zt_cli info >/dev/null 2>&1; then
      return 0
    fi
    i=$((i + 1))
    sleep 1
  done
  die "ZeroTier service did not come online. Open the ZeroTier app, approve any system-extension prompt, then run this script again."
}

join_network() {
  log "Joining ZeroTier network ${NWID}..."
  sudo mkdir -p "${ZT_HOME}/networks.d"
  sudo tee "${ZT_HOME}/networks.d/${NWID}.local.conf" >/dev/null <<'EOF'
allowManaged=1
allowGlobal=0
allowDefault=0
allowDNS=0
EOF
  zt_cli join "${NWID}" >/dev/null

  local node
  node="$(zt_cli info | awk '{print $3}')"
  log "This Mac's ZeroTier node id: ${node}"
  log "If the network is private, authorize that node in ZeroTier Central."

  local i=0
  local status=""
  while [ "${i}" -lt 90 ]; do
    status="$(network_field status || true)"
    if [ "${status}" = "OK" ]; then
      log "ZeroTier network status: OK"
      log "ZeroTier address: $(network_field assignedAddresses)"
      log "ZeroTier interface: $(network_field portDeviceName)"
      return 0
    fi
    if [ "${i}" -eq 0 ] || [ $((i % 10)) -eq 0 ]; then
      log "Waiting for authorization and an address (status: ${status:-unknown})..."
    fi
    i=$((i + 1))
    sleep 2
  done

  die "Network ${NWID} is still '${status:-unknown}'. Authorize node ${node}, then run this script again."
}

install_broadcast_route() {
  log "Installing the LAN broadcast route for this session..."
  sudo mkdir -p /usr/local/libexec "${STATE_DIR}"
  printf '%s\n' "${NWID}" | sudo tee "${NWID_FILE}" >/dev/null

  sudo tee "${HELPER_PATH}" >/dev/null <<'EOF'
#!/bin/bash
# Keep 255.255.255.255 pointed at the Civilization VI ZeroTier interface.
set -euo pipefail

NWID_FILE="/usr/local/etc/civ6-lan/network-id"
[ -f "${NWID_FILE}" ] || exit 0
NWID="$(tr -d '[:space:]' < "${NWID_FILE}")"
[ -n "${NWID}" ] || exit 0

IFACE="$(zerotier-cli -j listnetworks | /usr/bin/python3 -c '
import json, sys
nwid = sys.argv[1]
for net in json.load(sys.stdin):
    if net.get("nwid") == nwid and net.get("status") == "OK":
        print(net.get("portDeviceName") or "")
        break
' "${NWID}")"

[ -n "${IFACE}" ] || exit 0
ifconfig "${IFACE}" >/dev/null 2>&1 || exit 0

CURRENT="$(route -n get 255.255.255.255 2>/dev/null | awk '/interface:/{print $2; exit}')"
if [ "${CURRENT}" = "${IFACE}" ]; then
  exit 0
fi

# Add a static ZeroTier broadcast route. Leave the ordinary adapter's
# cloned broadcast route alone; deleting it does not come back by itself.
route -n add -host 255.255.255.255 -interface "${IFACE}" >/dev/null 2>&1 || true
EOF
  sudo chmod 755 "${HELPER_PATH}"

  sudo tee "${PLIST_PATH}" >/dev/null <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.civ6.lan.broadcast-route</string>
  <key>ProgramArguments</key>
  <array>
    <string>${HELPER_PATH}</string>
  </array>
  <key>RunAtLoad</key>
  <false/>
  <key>StartInterval</key>
  <integer>30</integer>
</dict>
</plist>
EOF
  sudo chmod 644 "${PLIST_PATH}"
  sudo launchctl bootout system "${PLIST_PATH}" >/dev/null 2>&1 || true
  sudo launchctl bootstrap system "${PLIST_PATH}"
  sudo launchctl kickstart system/com.civ6.lan.broadcast-route >/dev/null 2>&1 || true
  sudo "${HELPER_PATH}"

  local iface current
  iface="$(network_field portDeviceName)"
  current="$(broadcast_route_iface)"
  if [ "${current}" != "${iface}" ]; then
    die "broadcast route is on ${current:-unknown}, expected ${iface}"
  fi
  log "Broadcast route now uses ${iface}."
}

allow_civ_firewall() {
  local civ_app=""
  if ! civ_app="$(find_civ_app)"; then
    log "Civilization VI is not installed yet, so the firewall rule will be added on the next run."
    return 0
  fi

  log "Allowing Civilization VI through the application firewall..."
  sudo "${FIREWALL}" --add "${civ_app}" >/dev/null || true
  sudo "${FIREWALL}" --unblockapp "${civ_app}" >/dev/null || true
}

install_steam_if_possible() {
  if [ -d "${STEAM_APP}" ]; then
    log "Steam is already installed."
    return 0
  fi
  if command -v brew >/dev/null 2>&1; then
    log "Installing Steam with Homebrew..."
    brew install --cask steam
  else
    log "Steam is not installed. Install it from https://store.steampowered.com/about/ and sign in."
  fi
}

print_next_steps() {
  local civ_app=""
  local version="not installed"
  if civ_app="$(find_civ_app)"; then
    version="$(civ_version "${civ_app}")"
  fi

  cat <<EOF

Mac network setup is in place for this session.

ZeroTier network: ${NWID}
ZeroTier address: $(network_field assignedAddresses)
Broadcast enabled on this network: $(network_field broadcastEnabled)
Civilization VI version on this Mac: ${version}
ZeroTier boot: disabled

Finish these steps by hand:

1. Sign in to Steam and install Civilization VI if it is missing:
     open steam://install/289070
   Then run this script again so it can allow the game through the firewall.

2. On the first launch, allow Civilization VI to find devices on the local network.
   If the prompt was dismissed, open System Settings > Privacy & Security > Local Network
   and turn Civilization VI on.

3. Confirm every client is on the same ZeroTier network and shows the same
   in-game version.

4. In Civilization VI, open Multiplayer > Local Network.
   Host or refresh the lobby list. The other machine should appear there.

5. Keep an Internet connection up. LAN hosting still does the 2K account check.

Windows side, which this Mac script cannot do:
- Join and authorize the same ZeroTier network.
- Allow Civilization VI through Windows Firewall.
- If the Windows lobby list stays empty, install WinIPBroadcast so Windows
  sends the game's 255.255.255.255 discovery packets onto the ZeroTier adapter:
  https://github.com/dechamps/WinIPBroadcast

After a restart, turn ZeroTier on again with:
  ./setup-civ6-lan-mac.sh

Re-check later with:
  ./setup-civ6-lan-mac.sh --check
EOF
}

main() {
  need_macos
  parse_args "$@"

  if [ "${CHECK_ONLY}" -eq 1 ]; then
    print_check
    exit 0
  fi

  sudo -v
  save_nwid
  install_steam_if_possible
  install_zerotier
  start_zerotier_for_session
  wait_for_zerotier
  disable_zerotier_boot
  join_network

  local bcast
  bcast="$(network_field broadcastEnabled || true)"
  if [ "${bcast}" != "true" ]; then
    log "This ZeroTier network currently reports broadcastEnabled=${bcast:-unknown}."
    log "In ZeroTier Central, open the network and enable broadcast under Advanced."
  else
    log "ZeroTier broadcast is enabled on this network."
  fi

  install_broadcast_route
  allow_civ_firewall
  print_next_steps
}

main "$@"
