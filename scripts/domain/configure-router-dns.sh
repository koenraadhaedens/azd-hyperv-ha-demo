#!/bin/sh
set -eu
: "${DomainName:?DomainName is required}"
: "${DcIp:?DcIp is required}"
case "$DomainName" in
    *[!A-Za-z0-9.-]*|'') echo 'Invalid domain name.' >&2; exit 1 ;;
esac
case "$DcIp" in
    *[!0-9.]*|'') echo 'Invalid domain controller IP address.' >&2; exit 1 ;;
esac
directory=/etc/systemd/resolved.conf.d
file="$directory/70-nested-hv-lab.conf"
install -d -m 755 "$directory"
desired=$(printf '[Resolve]\nDNS=%s\nDomains=~%s\n' "$DcIp" "$DomainName")
if [ ! -f "$file" ] || [ "$(cat "$file")" != "$desired" ]; then
    printf '%s\n' "$desired" > "$file"
    systemctl restart systemd-resolved
fi
systemctl is-active --quiet systemd-resolved
echo 'NESTED_HV_ROUTER_DNS_CONFIGURED'
