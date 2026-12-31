# Proxmox
Scripts for managing Proxmox servers


## dev-setup.sh
Sets up an x64 Ubuntu 24.04 or 26.04 machine for development. On a Proxmox host it creates an unprivileged container instead and sets that up; the host gets no new packages.

```bash
curl -fsSL https://raw.githubusercontent.com/jmclaren7/proxmox/refs/heads/main/dev-setup.sh -o dev-setup.sh && bash dev-setup.sh
```

- **Always installed:** Docker with buildx and compose, git, gh, build tools, Python, Node 24 with pnpm, Bun, Go, Rust, the PostgreSQL client, ffmpeg, shellcheck, the libraries Chromium needs, and common command line tools
- **Asked for:** Windows cross-build tools, SD card image tools, Claude Code, Tailscale, a GitHub Actions runner
- **Remembers your answers:** they are the defaults of the next run, kept in `~/.dev-setup.conf` without the runner token. The hostname and IP address come up as text to edit; a private address already ends in the new container ID when that is 2 to 245
- **Unattended:** set the answers as environment variables and add `--yes`; `bash dev-setup.sh --help` lists them
- **Firewall:** a new container has its Proxmox firewall on and drops incoming traffic, except SSH when you give a key; this takes effect only while the datacenter firewall is on
- **Docker in a container** needs `lxc-pve` 6.0.5-2 or newer (Proxmox 9), or 6.0.0-2 (Proxmox 8); the script checks this first

## add-tun.sh
Gives an existing container access to `/dev/net/tun`, which VPNs such as Tailscale, WireGuard and OpenVPN need. Run it on the Proxmox host that has the container: `bash add-tun.sh 101`
