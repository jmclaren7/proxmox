#!/usr/bin/env bash
# Gives a container access to /dev/net/tun, which VPNs such as Tailscale, WireGuard and OpenVPN need.
# Run it on the Proxmox host that has the container. Needs Proxmox VE 8.1 or newer. Safe to run again.
#
# Usage: bash add-tun.sh VMID

set -euo pipefail

VMID=${1:-}
[[ "$VMID" =~ ^[0-9]+$ ]] || { echo "Usage: bash add-tun.sh VMID" >&2; exit 2; }

conf="/etc/pve/lxc/$VMID.conf"
[ -f "$conf" ] || { echo "error: this host has no container $VMID" >&2; exit 1; }

# The current settings only: snapshots and pending changes follow in [sections].
current=$(sed '/^\[/,$d' "$conf")
if grep -qE '^(dev[0-9]+|lxc\.mount\.entry): .*/dev/net/tun' <<< "$current"; then
  echo "Container $VMID has /dev/net/tun already"
  exit 0
fi

slot=0
while grep -q "^dev$slot:" <<< "$current"; do slot=$((slot + 1)); done
pct set "$VMID" "--dev$slot" /dev/net/tun

if [ "$(pct status "$VMID")" = "status: running" ] && ! pct exec "$VMID" -- test -c /dev/net/tun; then
  echo "Added /dev/net/tun to container $VMID. Restart it to finish: pct reboot $VMID"
else
  echo "Added /dev/net/tun to container $VMID"
fi
