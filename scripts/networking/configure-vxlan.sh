#!/usr/bin/env bash
set -euo pipefail

usage() {
  echo "Usage: $0 endpoint UNDERLAY LOCAL_IP OVERLAY_INTERFACE PEER_IP [PEER_IP ...]" >&2
  echo "   or: $0 gateway UNDERLAY LOCAL_IP GATEWAY_CIDR PEER_IP [PEER_IP ...]" >&2
}

if [[ ${1:-} == --help ]]; then usage; exit 0; fi
if (( $# < 5 )); then usage; exit 2; fi
role=$1
underlay=$2
local_ip=$3
attachment=$4
shift 4
peers=("$@")

if [[ $role != endpoint && $role != gateway ]]; then
  usage
  exit 2
fi
if [[ $(id -u) != 0 ]]; then
  echo 'Run as root on a dedicated, disposable test machine.' >&2
  exit 1
fi
for command in ip bridge sysctl; do
  command -v "$command" >/dev/null || { echo "Missing command: $command" >&2; exit 1; }
done
ip link show dev "$underlay" >/dev/null
if ! ip -o -4 addr show dev "$underlay" | awk -v addr="$local_ip" '{split($4, a, "/"); if (a[1] == addr) found=1} END {exit !found}'; then
  echo "LOCAL_IP must be an IPv4 address assigned to UNDERLAY: $local_ip" >&2
  exit 1
fi
for peer in "${peers[@]}"; do
  if [[ $peer == "$local_ip" ]]; then
    echo 'A peer cannot be the local underlay address.' >&2
    exit 1
  fi
  ip -4 route get "$peer" from "$local_ip" oif "$underlay" >/dev/null
done
if ip link show dev br-poc >/dev/null 2>&1 || ip link show dev vx-poc >/dev/null 2>&1; then
  echo 'br-poc or vx-poc already exists; inspect and remove the previous experiment first.' >&2
  exit 1
fi
if [[ $role == endpoint ]]; then
  if [[ $attachment == "$underlay" ]]; then
    echo 'The overlay attachment must not be the underlay interface.' >&2
    exit 1
  fi
  ip link show dev "$attachment" >/dev/null
  if [[ -n $(ip -o -4 addr show dev "$attachment") || -n $(ip -o -6 addr show dev "$attachment" scope global) ]]; then
    echo 'Overlay attachment must not have a global IPv4 or IPv6 address.' >&2
    exit 1
  fi
  if [[ -e /sys/class/net/$attachment/master ]]; then
    echo 'Overlay attachment already belongs to a master device.' >&2
    exit 1
  fi
fi
if (( $(cat "/sys/class/net/$underlay/mtu") < 1500 )); then
  echo 'Underlay MTU is below 1500; choose and validate a smaller overlay MTU before proceeding.' >&2
  exit 1
fi

created_bridge=0
created_vxlan=0
cleanup() {
  if (( created_vxlan )); then ip link del vx-poc || true; fi
  if (( created_bridge )); then ip link del br-poc || true; fi
}
trap cleanup ERR

ip link add br-poc type bridge
created_bridge=1
ip link set br-poc mtu 1450
ip link add vx-poc type vxlan id 100 local "$local_ip" dev "$underlay" dstport 4789
created_vxlan=1
ip link set vx-poc mtu 1450
ip link set vx-poc master br-poc
for peer in "${peers[@]}"; do
  bridge fdb append 00:00:00:00:00:00 dev vx-poc dst "$peer"
done
if [[ $role == endpoint ]]; then
  ip link set "$attachment" master br-poc
  ip link set "$attachment" up
else
  ip address add "$attachment" dev br-poc
fi
ip link set vx-poc up
ip link set br-poc up
if [[ $role == gateway ]]; then
  sysctl -w net.ipv4.ip_forward=1
fi
trap - ERR
echo 'Ephemeral VXLAN configured. Verify forwarding, MTU, routes, firewall and bidirectional traffic; configuration success is not a connectivity test.'
