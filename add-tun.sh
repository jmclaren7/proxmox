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

# Settings in use, and those that wait for a restart under [pve:pending]. Snapshots have other [sections].
settings=$(awk '/^\[/ { skip = !/^\[pve:pending\]/ } !skip' "$conf")
if grep -qE '^(dev[0-9]+|lxc\.mount\.entry): .*/dev/net/tun' <<< "$settings"; then
  echo "Container $VMID is set up for /dev/net/tun already"
else
  slot=0
  while grep -q "^dev$slot:" <<< "$settings"; do slot=$((slot + 1)); done
  pct set "$VMID" "--dev$slot" /dev/net/tun
  echo "Added /dev/net/tun to container $VMID"
fi

if [ "$(pct status "$VMID")" = "status: running" ] && ! pct exec "$VMID" -- test -c /dev/net/tun; then
  echo "Restart the container to finish: pct reboot $VMID"
fi
