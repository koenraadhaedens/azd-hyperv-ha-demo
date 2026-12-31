#!/usr/bin/env python3
"""Build a compressed NoCloud seed with a password or hash supplied on stdin."""

import argparse
import base64
import gzip
import io
import ipaddress
import json
import re
import sys
from pathlib import Path

import pycdlib


def ipv4(value):
    return str(ipaddress.IPv4Address(value))


def mac(value):
    if not re.fullmatch(r"(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}", value):
        raise argparse.ArgumentTypeError("Expected a colon-separated MAC address.")
    if int(value[:2], 16) & 1 or value.lower() == "00:00:00:00:00:00":
        raise argparse.ArgumentTypeError("MAC address must be a nonzero unicast address.")
    return value.lower()


def make_seed(args, password_hash):
    no_login = getattr(args, "no_login", False)
    if no_login and (password_hash or args.username):
        raise ValueError("A no-login seed must not contain a username or password hash.")
    if not no_login and not re.fullmatch(r"\$6\$(?:rounds=\d+\$)?[./a-zA-Z0-9]{1,16}\$[./a-zA-Z0-9]{86}", password_hash):
        raise ValueError("Expected a complete SHA-512 crypt password hash on stdin.")
    subnet = ipaddress.IPv4Network(args.ip + "/24", strict=False)
    if (ipaddress.IPv4Address(args.gateway) not in subnet or
            args.ip == args.gateway or
            ipaddress.IPv4Address(args.ip) in (subnet.network_address, subnet.broadcast_address) or
            ipaddress.IPv4Address(args.gateway) in (subnet.network_address, subnet.broadcast_address)):
        raise ValueError("IP and gateway must be distinct usable addresses in the same /24.")
    network = {
        "version": 2,
        "ethernets": {
            "primary": {
                "match": {"macaddress": args.mac},
                "set-name": "underlay0" if args.role == "endpoint" else "overlay0",
                "addresses": [args.ip + "/24"],
                "gateway4": args.gateway,
            }
        },
    }
    if args.role == "endpoint":
        if not args.overlay_mac or len(args.peer) != 2 or len(set(args.peer)) != 2:
            raise ValueError("Endpoint requires a second MAC and two distinct peer IPs.")
        if args.overlay_mac == args.mac or args.ip in args.peer:
            raise ValueError("Endpoint MACs must differ, and peers must not use the endpoint IP.")
        network["ethernets"]["overlay"] = {
            "match": {"macaddress": args.overlay_mac},
            "set-name": "overlay0",
            "dhcp4": False,
            "dhcp6": False,
        }
        peers = " ".join(args.peer)
        vxlan_script = Path(__file__).with_name("configure-vxlan.sh").read_text(encoding="utf-8")
        ensure_script = Path(__file__).with_name("ensure-endpoint.sh").read_text(encoding="utf-8")
        script = """#!/bin/bash
set -euo pipefail
iptables -nL NESTEDHV_VXLAN >/dev/null 2>&1 || iptables -N NESTEDHV_VXLAN
iptables -F NESTEDHV_VXLAN
for peer in PEERS; do
  iptables -A NESTEDHV_VXLAN -s "$peer" -j ACCEPT
done
iptables -A NESTEDHV_VXLAN -j DROP
iptables -C INPUT -i underlay0 -p udp --dport 4789 -j NESTEDHV_VXLAN 2>/dev/null ||
  iptables -I INPUT 1 -i underlay0 -p udp --dport 4789 -j NESTEDHV_VXLAN
bash /usr/local/sbin/ensure-endpoint.sh underlay0 LOCAL_IP overlay0 PEERS
echo NESTEDHV-VXLAN-READY > /dev/ttyS0
""".replace("PEERS", peers).replace("LOCAL_IP", args.ip)
        unit = """[Unit]
Description=Nested Hyper-V VXLAN proof
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/nestedhv-vxlan
RemainAfterExit=yes
[Install]
WantedBy=multi-user.target
"""
        status_script = """#!/bin/bash
set -u
while true; do
  if systemctl is-active --quiet nestedhv-vxlan.service &&
      bash /usr/local/sbin/ensure-endpoint.sh underlay0 LOCAL_IP overlay0 PEERS >/dev/null 2>&1; then
    echo NESTEDHV-VXLAN-READY > /dev/ttyS0
  fi
  sleep 15
done
""".replace("PEERS", peers).replace("LOCAL_IP", args.ip)
        status_unit = """[Unit]
Description=Nested Hyper-V endpoint status
Requires=nestedhv-vxlan.service
After=nestedhv-vxlan.service
[Service]
ExecStart=/usr/local/sbin/nestedhv-status
Restart=on-failure
[Install]
WantedBy=multi-user.target
"""
        files = [
            ("/usr/local/sbin/configure-vxlan.sh", "0755", vxlan_script),
            ("/usr/local/sbin/ensure-endpoint.sh", "0755", ensure_script),
            ("/usr/local/sbin/nestedhv-vxlan", "0755", script),
            ("/usr/local/sbin/nestedhv-status", "0755", status_script),
            ("/etc/systemd/system/nestedhv-vxlan.service", "0644", unit),
            ("/etc/systemd/system/nestedhv-status.service", "0644", status_unit),
        ]
        services = ["nestedhv-vxlan.service", "nestedhv-status.service"]
    else:
        if args.overlay_mac or len(args.peer) != 1 or args.peer[0] == args.ip:
            raise ValueError("Guest requires one distinct peer IP and no second MAC.")
        if ipaddress.IPv4Address(args.peer[0]) not in subnet:
            raise ValueError("Guest peer must be in the same overlay /24.")
        network["ethernets"]["primary"]["mtu"] = 1450
        server = """#!/usr/bin/python3
from http.server import BaseHTTPRequestHandler, HTTPServer
class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'nestedhv-test-ok')
    def log_message(self, format, *args):
        pass
HTTPServer(('IP_ADDRESS', 18080), Handler).serve_forever()
""".replace("IP_ADDRESS", args.ip)
        probe = """#!/bin/bash
set -u
while true; do
  for item in GATEWAY PEER; do
    status=FAIL
    if ping -c 2 -W 2 "$item" >/dev/null 2>&1; then status=PASS; fi
    echo "NESTEDHV-PING $item $status" > /dev/ttyS0
  done
  status=FAIL
  if [ "$(curl -fsS --max-time 4 http://PEER:18080/ 2>/dev/null)" = nestedhv-test-ok ]; then status=PASS; fi
  echo "NESTEDHV-TCP PEER $status" > /dev/ttyS0
  sleep 15
done
""".replace("GATEWAY", args.gateway).replace("PEER", args.peer[0])
        unit = """[Unit]
Description=Nested Hyper-V connectivity proof
After=network-online.target
Wants=network-online.target
[Service]
ExecStart=EXECUTABLE
Restart=on-failure
[Install]
WantedBy=multi-user.target
"""
        files = [
            ("/usr/local/sbin/nestedhv-listener", "0755", server),
            ("/usr/local/sbin/nestedhv-probe", "0755", probe),
            ("/etc/systemd/system/nestedhv-listener.service", "0644", unit.replace("EXECUTABLE", "/usr/local/sbin/nestedhv-listener")),
            ("/etc/systemd/system/nestedhv-probe.service", "0644", unit.replace("EXECUTABLE", "/usr/local/sbin/nestedhv-probe")),
        ]
        services = ["nestedhv-listener.service", "nestedhv-probe.service"]

    config = {
        "hostname": args.hostname,
        "disable_root": True,
        "ssh_pwauth": not no_login and not getattr(args, "console_only", False),
        "users": [] if no_login else [{
            "name": args.username,
            "groups": ["sudo"],
            "shell": "/bin/bash",
            "lock_passwd": False,
            "hashed_passwd": password_hash,
        }],
        "write_files": [{"path": path, "permissions": permissions, "content": content}
                        for path, permissions, content in files],
        "runcmd": [["systemctl", "daemon-reload"], ["systemctl", "enable", "--now", *services]],
    }
    contents = [
        ("user-data", ("#cloud-config\n" + json.dumps(config)).encode()),
        ("meta-data", f"instance-id: {args.hostname}\nlocal-hostname: {args.hostname}\n".encode()),
        ("network-config", json.dumps(network).encode()),
    ]
    image = pycdlib.PyCdlib()
    image.new(interchange_level=3, joliet=3, vol_ident="CIDATA")
    try:
        for index, (name, data) in enumerate(contents):
            image.add_fp(io.BytesIO(data), len(data), joliet_path="/" + name,
                         iso_path=f"/DATA{index};1")
        output = io.BytesIO()
        image.write_fp(output)
    finally:
        image.close()
    return base64.b64encode(gzip.compress(output.getvalue(), mtime=0)).decode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("role", choices=("endpoint", "guest"))
    parser.add_argument("--hostname", required=True)
    parser.add_argument("--username")
    parser.add_argument("--no-login", action="store_true",
                        help="Create a proof VM without a cloud-init user or password login.")
    parser.add_argument("--password-stdin", action="store_true",
                        help="Read a JSON-encoded password from stdin and hash it.")
    parser.add_argument("--console-only", action="store_true",
                        help="Do not enable SSH password authentication.")
    parser.add_argument("--mac", required=True, type=mac)
    parser.add_argument("--overlay-mac", type=mac)
    parser.add_argument("--ip", required=True, type=ipv4)
    parser.add_argument("--gateway", required=True, type=ipv4)
    parser.add_argument("--peer", required=True, action="append", type=ipv4)
    args = parser.parse_args()
    if not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", args.hostname):
        parser.error("Hostname must be a lowercase DNS label.")
    if not args.no_login and (not args.username or not re.fullmatch(r"[a-z_][a-z0-9_-]{0,30}", args.username)):
        parser.error("Username must be a valid lowercase Linux account name.")
    if args.no_login and (args.password_stdin or args.console_only):
        parser.error("No-login cannot be combined with password options.")
    try:
        if args.no_login:
            password_hash = ""
        elif args.password_stdin:
            from passlib.hash import sha512_crypt
            password = json.load(sys.stdin)
            if not isinstance(password, str) or not password or "\0" in password:
                raise ValueError("Expected a nonempty JSON string password without null characters.")
            password_hash = sha512_crypt.using(rounds=656000).hash(password)
            password = None
        else:
            password_hash = sys.stdin.readline().strip()
        print(make_seed(args, password_hash))
    except (ValueError, json.JSONDecodeError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
