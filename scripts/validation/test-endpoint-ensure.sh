#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
mkdir "$work/bin"
cleanup() {
  rm -f -- "$work/ensure-endpoint.sh" "$work/configure-vxlan.sh" "$work/created" \
    "$work/bin/ip" "$work/bin/bridge"
  rmdir -- "$work/bin" "$work"
}
trap cleanup EXIT
cp "$root/networking/ensure-endpoint.sh" "$work/ensure-endpoint.sh"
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
  printf '[{"linkinfo":{"info_kind":"vxlan","info_data":{"id":%s,"local":"192.168.241.2","link":"underlay0","port":4789}},"mtu":1450,"flags":["UP"],"master":"br-poc"}]\n' "${MOCK_VNI:-100}"
elif [[ $1 == -d && $* == *overlay0 ]]; then
  printf '[{"master":"%s","flags":["UP"]}]\n' "${MOCK_MASTER:-br-poc}"
elif [[ $1 == -j && $* == *underlay0 ]]; then
  echo '[{"addr_info":[{"family":"inet","local":"192.168.241.2"}]}]'
elif [[ $1 == -j && $* == *overlay0 ]]; then
  printf '[{"addr_info":%s}]\n' "${MOCK_OVERLAY_ADDR:-[]}"
else
  exit 1
fi
EOF
cat > "$work/bin/bridge" <<'EOF'
#!/usr/bin/env bash
echo '[{"mac":"00:00:00:00:00:00","dst":"10.10.0.12","state":"permanent"},{"mac":"00:00:00:00:00:00","dst":"10.10.1.20","state":"permanent"}]'
EOF
chmod +x "$work/bin/ip" "$work/bin/bridge"
export PATH="$work/bin:$PATH" MOCK_WORK="$work"
args=(underlay0 192.168.241.2 overlay0 10.10.0.12 10.10.1.20)
bash "$work/ensure-endpoint.sh" "${args[@]}" >/dev/null
for variable in MOCK_VNI MOCK_MASTER MOCK_OVERLAY_ADDR; do
  case "$variable" in
    MOCK_VNI) value=101 ;;
    MOCK_MASTER) value=other ;;
    MOCK_OVERLAY_ADDR) value='[{"family":"inet","local":"172.20.10.99"}]' ;;
  esac
  if env "$variable=$value" bash "$work/ensure-endpoint.sh" "${args[@]}" >/dev/null 2>&1; then
    echo "Endpoint accepted mismatched $variable." >&2
    exit 1
  fi
done
if MOCK_PARTIAL=1 bash "$work/ensure-endpoint.sh" "${args[@]}" >/dev/null 2>&1; then
  echo 'A partially configured endpoint was accepted.' >&2
  exit 1
fi
if MOCK_EMPTY=1 bash "$work/ensure-endpoint.sh" underlay0 192.168.241.2 overlay0 10.10.0.12 10.10.0.12 >/dev/null 2>&1; then
  echo 'Duplicate peers were accepted on initial setup.' >&2
  exit 1
fi
MOCK_EMPTY=1 bash "$work/ensure-endpoint.sh" "${args[@]}" >/dev/null
if [[ $(< "$work/created") != "endpoint ${args[*]}" ]]; then
  echo 'Missing endpoint devices did not trigger the requested setup.' >&2
  exit 1
fi
echo 'Endpoint ensure checks passed.'
