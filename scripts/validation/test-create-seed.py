import base64
import gzip
import importlib.util
import io
import json
import pathlib
import subprocess
import sys
import types
import unittest

import pycdlib
from passlib.hash import sha512_crypt

path = pathlib.Path(__file__).resolve().parents[1] / "networking" / "create-seed.py"
spec = importlib.util.spec_from_file_location("nestedhv_seed", path)
seed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(seed)
FAKE_HASH = "$6$testsalt$" + "A" * 86


def files(encoded):
    image = pycdlib.PyCdlib()
    image.open_fp(io.BytesIO(gzip.decompress(base64.b64decode(encoded))))
    try:
        result = {}
        for name in ("user-data", "network-config", "meta-data"):
            output = io.BytesIO()
            image.get_file_from_iso_fp(output, joliet_path="/" + name)
            result[name] = output.getvalue().decode()
        return result
    finally:
        image.close()


class SeedTests(unittest.TestCase):
    def endpoint(self):
        return types.SimpleNamespace(
            role="endpoint", hostname="endpoint-01", username="adminuser",
            mac="00:15:5d:01:01:01", overlay_mac="00:15:5d:01:01:02",
            ip="192.168.241.2", gateway="192.168.241.1",
            peer=["10.10.0.12", "10.10.1.20"],
        )

    def test_endpoint_seed_has_peers_and_separate_networks(self):
        content = files(seed.make_seed(self.endpoint(), FAKE_HASH))
        network = json.loads(content["network-config"])
        config = json.loads(content["user-data"].removeprefix("#cloud-config\n"))
        self.assertEqual(network["ethernets"]["primary"]["addresses"], ["192.168.241.2/24"])
        self.assertEqual(network["ethernets"]["overlay"]["match"]["macaddress"], "00:15:5d:01:01:02")
        script = next(item["content"] for item in config["write_files"] if item["path"].endswith("nestedhv-vxlan"))
        self.assertIn("10.10.0.12 10.10.1.20", script)
        self.assertIn("iptables -A NESTEDHV_VXLAN -j DROP", script)
        self.assertIn("ensure-endpoint.sh underlay0", script)
        self.assertTrue(any(item["path"].endswith("ensure-endpoint.sh") for item in config["write_files"]))
        status = next(item["content"] for item in config["write_files"] if item["path"].endswith("nestedhv-status"))
        self.assertIn("systemctl is-active --quiet nestedhv-vxlan.service", status)
        self.assertIn("ensure-endpoint.sh underlay0", status)
        self.assertIn("NESTEDHV-VXLAN-READY", status)
        self.assertEqual(config["users"][0]["hashed_passwd"], FAKE_HASH)

    def test_guest_seed_uses_overlay_and_connectivity_probe(self):
        args = self.endpoint()
        args.role, args.overlay_mac, args.ip, args.gateway = "guest", None, "172.20.10.11", "172.20.10.1"
        args.peer = ["172.20.10.12"]
        content = files(seed.make_seed(args, FAKE_HASH))
        network = json.loads(content["network-config"])
        config = json.loads(content["user-data"].removeprefix("#cloud-config\n"))
        self.assertEqual(network["ethernets"]["primary"]["mtu"], 1450)
        probe = next(item["content"] for item in config["write_files"] if item["path"].endswith("nestedhv-probe"))
        self.assertIn("NESTEDHV-TCP 172.20.10.12", probe)
        self.assertIn("172.20.10.1 172.20.10.12", probe)

    def test_rejects_bad_hash_and_conflicting_addresses(self):
        args = self.endpoint()
        with self.assertRaises(ValueError):
            seed.make_seed(args, "plaintext")
        args.gateway = args.ip
        with self.assertRaises(ValueError):
            seed.make_seed(args, FAKE_HASH)
        args.gateway = "192.168.241.1"
        args.overlay_mac = args.mac
        with self.assertRaises(ValueError):
            seed.make_seed(args, FAKE_HASH)

    def test_no_login_seed_has_no_account_or_password(self):
        args = self.endpoint()
        args.no_login = True
        args.username = None
        content = files(seed.make_seed(args, ""))
        config = json.loads(content["user-data"].removeprefix("#cloud-config\n"))
        self.assertEqual(config["users"], [])
        self.assertFalse(config["ssh_pwauth"])
        self.assertTrue(config["disable_root"])
        self.assertNotIn("passwd", content["user-data"])
        with self.assertRaises(ValueError):
            seed.make_seed(args, FAKE_HASH)
        args.username = "adminuser"
        with self.assertRaises(ValueError):
            seed.make_seed(args, "")

    def test_no_login_cli_does_not_require_stdin(self):
        result = subprocess.run(
            [sys.executable, str(path), "guest", "--no-login", "--hostname", "guest-01",
             "--mac", "00:15:5d:01:01:01", "--ip", "172.20.10.11",
             "--gateway", "172.20.10.1", "--peer", "172.20.10.12"],
            input="", text=True, capture_output=True, check=True, timeout=10,
        )
        content = files(result.stdout)
        config = json.loads(content["user-data"].removeprefix("#cloud-config\n"))
        self.assertEqual(config["users"], [])
        self.assertFalse(config["ssh_pwauth"])

    def test_password_stdin_creates_console_account_for_both_roles(self):
        password = 'Example "password" \u00e9\nsecond line'
        for role, extra in (
            ("guest", ["--ip", "172.20.10.11", "--gateway", "172.20.10.1", "--peer", "172.20.10.12"]),
            ("endpoint", ["--overlay-mac", "00:15:5d:01:01:02",
                          "--ip", "192.168.241.2", "--gateway", "192.168.241.1",
                          "--peer", "10.10.0.12", "--peer", "10.10.1.20"]),
        ):
            with self.subTest(role=role):
                result = subprocess.run(
                    [sys.executable, str(path), role, "--hostname", "test-01",
                     "--mac", "00:15:5d:01:01:01", "--username", "adminuser",
                     "--password-stdin", "--console-only", *extra],
                    input=json.dumps(password), text=True, capture_output=True, check=True, timeout=30,
                )
                content = files(result.stdout)
                config = json.loads(content["user-data"].removeprefix("#cloud-config\n"))
                self.assertEqual(config["users"][0]["name"], "adminuser")
                self.assertTrue(sha512_crypt.verify(password, config["users"][0]["hashed_passwd"]))
                self.assertFalse(config["users"][0]["lock_passwd"])
                self.assertFalse(config["ssh_pwauth"])
                self.assertTrue(config["disable_root"])
                self.assertNotIn(password, content["user-data"])


if __name__ == "__main__":
    unittest.main()
