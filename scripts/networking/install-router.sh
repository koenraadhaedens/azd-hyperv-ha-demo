#!/usr/bin/env bash
set -euo pipefail

if (( $# < 5 )); then
  echo "Usage: $0 UNDERLAY LOCAL_IP GATEWAY_CIDR PEER_IP PEER_IP [PEER_IP ...]" >&2
  exit 2
fi
if [[ $(id -u) != 0 ]]; then
  echo 'Run as root on the dedicated lab router.' >&2
  exit 1
fi
python3 - "$@" <<'PY'
import ipaddress
import re
import sys

underlay, local_ip, gateway, *peers = sys.argv[1:]
if not re.fullmatch(r"[a-zA-Z0-9_.-]{1,15}", underlay):
    raise SystemExit("Invalid underlay interface name.")
local_ip = ipaddress.IPv4Address(local_ip)
ipaddress.IPv4Interface(gateway)
peers = [ipaddress.IPv4Address(peer) for peer in peers]
if len(set(peers)) != len(peers) or local_ip in peers:
    raise SystemExit("Peers must be distinct and different from the local address.")
PY

script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
target_dir=/usr/local/lib/nestedhv
unit=/etc/systemd/system/nestedhv-vxlan.service
if [[ -L $target_dir || -L $unit ]]; then
  echo 'Refusing to overwrite a symbolic link.' >&2
  exit 1
fi
install -d -m 0755 "$target_dir"
unit_temp=$(mktemp)
trap 'rm -f -- "$unit_temp"' EXIT
cat > "$unit_temp" <<EOF
[Unit]
Description=Nested Hyper-V VXLAN lab gateway
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$target_dir/ensure-router.sh $*
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

for name in configure-vxlan.sh ensure-router.sh; do
  if [[ -L $target_dir/$name ]]; then
    echo "Refusing to overwrite symbolic link $target_dir/$name." >&2
    exit 1
  fi
  if [[ -e $target_dir/$name ]] && ! cmp -s "$script_dir/$name" "$target_dir/$name"; then
    echo "Existing $target_dir/$name differs; inspect it before updating." >&2
    exit 1
  fi
done
if [[ -e $unit ]] && ! cmp -s "$unit_temp" "$unit"; then
  echo "Existing $unit differs; inspect it before updating." >&2
  exit 1
fi
for name in configure-vxlan.sh ensure-router.sh; do
  install -m 0755 "$script_dir/$name" "$target_dir/$name"
done
install -m 0644 "$unit_temp" "$unit"
systemctl daemon-reload
systemctl enable --now nestedhv-vxlan.service 2>&1
systemctl is-active --quiet nestedhv-vxlan.service
echo 'Persistent router service is active; verify guest connectivity separately.'
