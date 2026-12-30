#!/usr/bin/env bash
set -euo pipefail

if (( $# < 5 )); then
  echo "Usage: $0 UNDERLAY LOCAL_IP GATEWAY_CIDR PEER_IP PEER_IP [PEER_IP ...]" >&2
  exit 2
fi

underlay=$1
local_ip=$2
gateway=$3
shift 3
peers=("$@")
script_dir=$(cd -- "$(dirname -- "$0")" && pwd)

has_bridge=0
has_vxlan=0
ip link show dev br-poc >/dev/null 2>&1 && has_bridge=1
ip link show dev vx-poc >/dev/null 2>&1 && has_vxlan=1
if (( !has_bridge && !has_vxlan )); then
  exec bash "$script_dir/configure-vxlan.sh" gateway "$underlay" "$local_ip" "$gateway" "${peers[@]}"
fi
if (( !has_bridge || !has_vxlan )); then
  echo 'Only one VXLAN device exists; inspect the router before resuming.' >&2
  exit 1
fi

python3 - "$underlay" "$local_ip" "$gateway" "${peers[@]}" <<'PY'
import ipaddress
import json
import subprocess
import sys

underlay, local_ip, gateway, *peers = sys.argv[1:]
gateway = ipaddress.IPv4Interface(gateway)
peers = {str(ipaddress.IPv4Address(peer)) for peer in peers}
local_ip = str(ipaddress.IPv4Address(local_ip))

def read(*command):
    return json.loads(subprocess.check_output(command, text=True))

bridge = read("ip", "-d", "-j", "link", "show", "dev", "br-poc")[0]
vxlan = read("ip", "-d", "-j", "link", "show", "dev", "vx-poc")[0]
info = vxlan.get("linkinfo", {}).get("info_data", {})
addresses = read("ip", "-j", "-4", "addr", "show", "dev", "br-poc")[0]["addr_info"]
ipv4 = {f"{address['local']}/{address['prefixlen']}" for address in addresses if address["family"] == "inet"}
fdb = read("bridge", "-j", "fdb", "show", "dev", "vx-poc")
flood_peers = {entry.get("dst") for entry in fdb
               if entry.get("mac") == "00:00:00:00:00:00" and entry.get("state") == "permanent"}
valid = (
    bridge.get("linkinfo", {}).get("info_kind") == "bridge"
    and bridge.get("mtu") == 1450 and "UP" in bridge.get("flags", [])
    and vxlan.get("linkinfo", {}).get("info_kind") == "vxlan"
    and vxlan.get("mtu") == 1450 and "UP" in vxlan.get("flags", [])
    and vxlan.get("master") == "br-poc"
    and info.get("id") == 100 and info.get("local") == local_ip
    and info.get("link") == underlay and info.get("port") == 4789
    and ipv4 == {str(gateway)} and flood_peers == peers
)
if not valid:
    raise SystemExit("Existing router VXLAN configuration differs from the requested configuration.")
PY

if [[ $(sysctl -n net.ipv4.ip_forward) != 1 ]]; then
  sysctl -w net.ipv4.ip_forward=1
fi
echo 'Existing router VXLAN configuration matches the requested settings.'
