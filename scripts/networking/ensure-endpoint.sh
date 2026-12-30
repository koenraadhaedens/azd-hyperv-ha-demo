#!/usr/bin/env bash
set -euo pipefail

if (( $# < 5 )); then
  echo "Usage: $0 UNDERLAY LOCAL_IP OVERLAY_INTERFACE PEER_IP PEER_IP [PEER_IP ...]" >&2
  exit 2
fi

underlay=$1
local_ip=$2
overlay=$3
shift 3
peers=("$@")
script_dir=$(cd -- "$(dirname -- "$0")" && pwd)

if [[ $underlay == "$overlay" ]]; then
  echo 'The overlay attachment must not be the underlay interface.' >&2
  exit 1
fi
for ((i = 0; i < ${#peers[@]}; i++)); do
  if [[ ${peers[i]} == "$local_ip" ]]; then
    echo 'A peer cannot be the local underlay address.' >&2
    exit 1
  fi
  for ((j = 0; j < i; j++)); do
    if [[ ${peers[i]} == "${peers[j]}" ]]; then
      echo 'Endpoint peers must be distinct.' >&2
      exit 1
    fi
  done
done

has_bridge=0
has_vxlan=0
ip link show dev br-poc >/dev/null 2>&1 && has_bridge=1
ip link show dev vx-poc >/dev/null 2>&1 && has_vxlan=1
if (( !has_bridge && !has_vxlan )); then
  exec bash "$script_dir/configure-vxlan.sh" endpoint "$underlay" "$local_ip" "$overlay" "${peers[@]}"
fi
if (( !has_bridge || !has_vxlan )); then
  echo 'Only one VXLAN device exists; inspect the endpoint before resuming.' >&2
  exit 1
fi

python3 - "$underlay" "$local_ip" "$overlay" "${peers[@]}" <<'PY'
import ipaddress
import json
import subprocess
import sys

underlay, local_ip, overlay, *peers = sys.argv[1:]
local_ip = str(ipaddress.IPv4Address(local_ip))
peers = {str(ipaddress.IPv4Address(peer)) for peer in peers}
if len(peers) < 2 or local_ip in peers or overlay == underlay:
    raise SystemExit("Invalid endpoint interfaces or peer addresses.")

def read(*command):
    return json.loads(subprocess.check_output(command, text=True))

bridge = read("ip", "-d", "-j", "link", "show", "dev", "br-poc")[0]
vxlan = read("ip", "-d", "-j", "link", "show", "dev", "vx-poc")[0]
attachment = read("ip", "-d", "-j", "link", "show", "dev", overlay)[0]
info = vxlan.get("linkinfo", {}).get("info_data", {})
underlay_addresses = read("ip", "-j", "addr", "show", "dev", underlay)[0]["addr_info"]
overlay_addresses = read("ip", "-j", "addr", "show", "dev", overlay)[0]["addr_info"]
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
    and any(address.get("family") == "inet" and address.get("local") == local_ip
            for address in underlay_addresses)
    and attachment.get("master") == "br-poc" and "UP" in attachment.get("flags", [])
    and not any(address.get("family") == "inet" or
                (address.get("family") == "inet6" and address.get("scope") == "global")
                for address in overlay_addresses)
    and flood_peers == peers
)
if not valid:
    raise SystemExit("Existing endpoint VXLAN configuration differs from the requested configuration.")
PY

echo 'Existing endpoint VXLAN configuration matches the requested settings.'
