#!/bin/sh
set -eu
: "${DomainName:?DomainName is required}"
: "${DcIp:?DcIp is required}"
interface=$(ip -4 route show default | awk 'NR == 1 { print $5 }')
[ -n "$interface" ] || { echo 'No IPv4 default interface.' >&2; exit 1; }
if ! resolvectl dns "$interface" | grep -F -w -- "$DcIp" >/dev/null; then
    echo 'NESTED_HV_MEMBER_DNS_REBOOT'
    exit 0
fi
resolvectl query -t SRV "_ldap._tcp.dc._msdcs.$DomainName" >/dev/null
echo 'NESTED_HV_MEMBER_DNS_READY'
