#!/usr/bin/env bash
set -euo pipefail

if (( $# < 2 || $# > 3 )); then
  echo "Usage: $0 OVERLAY_INTERFACE REMOTE_IPV4 [TCP_PORT]" >&2
  exit 2
fi
interface=$1
peer=$2
tcp_port=${3:-}
if [[ -n $tcp_port ]] && { [[ ! $tcp_port =~ ^[0-9]{1,5}$ ]] || (( 10#$tcp_port < 1 || 10#$tcp_port > 65535 )); }; then
  echo 'TCP_PORT must be between 1 and 65535.' >&2
  exit 2
fi
command -v ip >/dev/null
command -v ping >/dev/null
ip link show dev "$interface" >/dev/null
echo "Testing $peer over $interface with IPv4 packets at 1450-byte MTU"
ping -I "$interface" -c 3 -W 3 "$peer"
ping -I "$interface" -M 'do' -s 1422 -c 3 -W 3 "$peer"
if [[ -n $tcp_port ]]; then
  command -v python3 >/dev/null
  mapfile -t addresses < <(ip -o -4 addr show dev "$interface" | awk '{split($4, a, "/"); print a[1]}')
  if (( ${#addresses[@]} != 1 )); then
    echo 'TCP testing requires exactly one IPv4 address on the selected interface.' >&2
    exit 1
  fi
  python3 - "${addresses[0]}" "$peer" "$tcp_port" <<'PY'
import socket
import sys

source, peer, port = sys.argv[1:]
with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as connection:
    connection.settimeout(5)
    connection.bind((source, 0))
    connection.connect((peer, int(port)))
print(f"TCP connection from {source} to {peer}:{port} succeeded.")
PY
fi
echo 'Neighbour table:'
ip -4 neigh show to "$peer" dev "$interface"
echo 'This one-way test is not proof of reverse initiation, VXLAN transport, Azure routing, or migration.'
