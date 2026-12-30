#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
mkdir "$work/bin"
cleanup() {
  rm -f -- "$work/ensure-router.sh" "$work/configure-vxlan.sh" "$work/created" \
    "$work/bin/ip" "$work/bin/bridge" "$work/bin/sysctl"
  rmdir -- "$work/bin" "$work"
}
trap cleanup EXIT
cp "$root/networking/ensure-router.sh" "$work/ensure-router.sh"
cat > "$work/configure-vxlan.sh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$MOCK_WORK/created"
EOF
cat > "$work/bin/ip" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == link ]]; then
  if [[ ${MOCK_EMPTY:-0} == 1 || (${MOCK_PARTIAL:-0} == 1 && $4 == vx-poc) ]]; then exit 1; fi
  exit 0
fi
if [[ $1 == -d && $* == *br-poc ]]; then
  echo '[{"linkinfo":{"info_kind":"bridge"},"mtu":1450,"flags":["UP"]}]'
elif [[ $1 == -d && $* == *vx-poc ]]; then
  printf '[{"linkinfo":{"info_kind":"vxlan","info_data":{"id":%s,"local":"10.10.1.20","link":"eth0","port":4789}},"mtu":1450,"flags":["UP"],"master":"br-poc"}]\n' "${MOCK_VNI:-100}"
elif [[ $1 == -j ]]; then
  echo '[{"addr_info":[{"family":"inet","local":"172.20.10.1","prefixlen":24}]}]'
else
  exit 1
fi
EOF
cat > "$work/bin/bridge" <<'EOF'
#!/usr/bin/env bash
echo '[{"mac":"00:00:00:00:00:00","dst":"10.10.0.11","state":"permanent"},{"mac":"00:00:00:00:00:00","dst":"10.10.0.12","state":"permanent"}]'
EOF
cat > "$work/bin/sysctl" <<'EOF'
#!/usr/bin/env bash
echo 1
EOF
chmod +x "$work/bin/ip" "$work/bin/bridge" "$work/bin/sysctl"
export PATH="$work/bin:$PATH" MOCK_WORK="$work"
args=(eth0 10.10.1.20 172.20.10.1/24 10.10.0.11 10.10.0.12)
bash "$work/ensure-router.sh" "${args[@]}" >/dev/null
if MOCK_VNI=101 bash "$work/ensure-router.sh" "${args[@]}" >/dev/null 2>&1; then
  echo 'A mismatched VNI was accepted.' >&2
  exit 1
fi
if MOCK_PARTIAL=1 bash "$work/ensure-router.sh" "${args[@]}" >/dev/null 2>&1; then
  echo 'A partially configured router was accepted.' >&2
  exit 1
fi
MOCK_EMPTY=1 bash "$work/ensure-router.sh" "${args[@]}" >/dev/null
if [[ $(< "$work/created") != "gateway ${args[*]}" ]]; then
  echo 'Missing router devices did not trigger the requested setup.' >&2
  exit 1
fi
echo 'Router ensure checks passed.'
