#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd)
work=$(mktemp -d)
mkdir "$work/bin"
cleanup() {
  rm -f -- "$work/bin/ip" "$work/bin/ping" "$work/bin/python3" "$work/tcp-args"
  rmdir -- "$work/bin" "$work"
}
trap cleanup EXIT
cat > "$work/bin/ip" <<'EOF'
#!/usr/bin/env bash
if [[ $1 == -o ]]; then
  echo '2: eth0 inet 192.0.2.10/24 scope global eth0'
  if [[ ${MOCK_EXTRA_ADDRESS:-0} == 1 ]]; then echo '2: eth0 inet 192.0.2.11/24 scope global eth0'; fi
fi
EOF
cat > "$work/bin/ping" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat > "$work/bin/python3" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$MOCK_WORK/tcp-args"
EOF
chmod +x "$work/bin/ip" "$work/bin/ping" "$work/bin/python3"
export PATH="$work/bin:$PATH" MOCK_WORK="$work"
bash "$root/networking/test-overlay.sh" eth0 192.0.2.20 18080 >/dev/null
if [[ $(< "$work/tcp-args") != '- 192.0.2.10 192.0.2.20 18080' ]]; then
  echo 'TCP test did not use the interface address and requested port.' >&2
  exit 1
fi
if bash "$root/networking/test-overlay.sh" eth0 192.0.2.20 999999999999999 >/dev/null 2>&1; then
  echo 'Invalid TCP port was accepted.' >&2
  exit 1
fi
if MOCK_EXTRA_ADDRESS=1 bash "$root/networking/test-overlay.sh" eth0 192.0.2.20 18080 >/dev/null 2>&1; then
  echo 'Ambiguous interface address was accepted.' >&2
  exit 1
fi
echo 'Overlay helper checks passed.'
