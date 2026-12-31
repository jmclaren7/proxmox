#!/usr/bin/env bash
# Sets up an x64 Ubuntu 24.04 or 26.04 machine with Docker and common development tools.
# On a Proxmox host it installs nothing on the host: it creates a container and runs itself in there.
# Safe to run again.
#
# Quick install (as root, on the machine or on the Proxmox host):
# curl -fsSL https://raw.githubusercontent.com/jmclaren7/proxmox/refs/heads/main/dev-setup.sh -o dev-setup.sh && bash dev-setup.sh
#
#   --yes / -y   : ask nothing, use the defaults and the settings below
#   --help / -h  : show this text
#
# Settings are environment variables. One that is set is not asked for:
#   SETUP_USER             : account to set up (default: the sudo user, or "dev")
#   SSH_KEY                : public key that may sign in as that account
#   EXTRAS                 : any of "windows-cross sd-image claude tailscale runner", or "" for none
#   RUNNER_URL             : GitHub repository or organization the runner serves
#   RUNNER_TOKEN           : its registration token (Settings > Actions > Runners > New, valid for an hour)
#   RUNNER_LABELS          : extra labels, separated by commas
#   RUNNER_CONTAINER_ONLY  : y to refuse jobs that do not run in a container of their own
# Proxmox host only:
#   CT_ID CT_HOSTNAME CT_OS CT_STORAGE CT_DISK CT_CORES CT_MEMORY CT_BRIDGE CT_VLAN CT_IP CT_GATEWAY
#
# Your answers become the defaults of the next run. They are kept in ~/.dev-setup.conf, without the runner token.

set -euo pipefail
export LC_ALL=C.UTF-8 DEBIAN_FRONTEND=noninteractive

NODE_MAJOR=24
DOCKER_BLOCKED=42   # exit status: the Proxmox host stops Docker from starting containers

self=$(realpath "$0")
yes=0

config="$HOME/.dev-setup.conf"
remembered=(
  CT_HOSTNAME CT_OS CT_STORAGE CT_DISK CT_CORES CT_MEMORY CT_BRIDGE CT_VLAN CT_IP CT_GATEWAY
  SETUP_USER SSH_KEY EXTRAS RUNNER_URL RUNNER_LABELS RUNNER_CONTAINER_ONLY
)
declare -A saved=()

common=(
  docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  git gh curl wget jq openssl openssh-client rsync sudo
  zip unzip xz-utils zstd file
  build-essential pkg-config python3 python3-venv python3-pip shellcheck rustup nodejs
  postgresql-client ffmpeg
  ripgrep tmux htop nano less tree bind9-dnsutils iputils-ping
)
extras=(
  "windows-cross|Windows cross-build tools (mingw-w64, nasm, Rust target)"
  "sd-image|SD card image tools (debootstrap, mtools, libfuse2; image builds may need a VM)"
  "claude|Claude Code"
  "tailscale|Tailscale"
  "runner|GitHub Actions runner"
)

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }
has() { case " $EXTRAS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
as_user() { sudo -iu "$SETUP_USER" "$@"; }
user_home() { getent passwd "$SETUP_USER" | cut -d: -f6; }
# user:group in full: the chown of Ubuntu 26.04 leaves the group alone when given only "user:".
owner() { echo "$SETUP_USER:$(id -gn "$SETUP_USER")"; }

load_answers() {
  local line name
  [ -f "$config" ] || return 0
  while IFS= read -r line; do
    for name in "${remembered[@]}"; do
      if [ "${line%%=*}" = "$name" ]; then saved[$name]=${line#*=}; fi
    done
  done < "$config"
}

# Each question puts its answer in "saved". One that did not come up keeps its last answer.
save_answers() {
  local name
  [ "$yes" = 0 ] || return 0
  {
    echo "# Answers of the last dev-setup.sh run: the defaults of the next. Delete this file to start over."
    for name in "${remembered[@]}"; do
      if [ -n "${saved[$name]+x}" ]; then echo "$name=${saved[$name]}"; fi
    done
  } > "$config"
  chmod 0600 "$config"
}

# ask VARIABLE question default: keeps a value that is already set. The last answer replaces the default.
ask() {
  local default=${saved[$1]-$3} shown reply=""
  [ -z "${!1+x}" ] || return 0
  shown=$default
  if [ "${#shown}" -gt 40 ]; then shown="${shown:0:12}...${shown: -16}"; fi
  [ "$yes" = 1 ] || read -erp "$2${shown:+ [$shown]}: " reply
  saved[$1]=${reply:-$default}
  printf -v "$1" '%s' "${saved[$1]}"
}

# ask_optional VARIABLE question: the answer "none" empties the value.
ask_optional() {
  [ -z "${!1+x}" ] || return 0
  saved[$1]=${saved[$1]:-none}
  ask "$1" "$2, or none" none
  if [ "${!1}" = none ]; then saved[$1]=""; printf -v "$1" '%s' ""; fi
}

# ask_prefilled VARIABLE question default: puts the last answer on the line to edit. Blank gives the default.
ask_prefilled() {
  local reply=""
  [ -z "${!1+x}" ] || return 0
  [ "$yes" = 1 ] || read -erp "$2: " -i "${saved[$1]-$3}" reply
  saved[$1]=${reply:-$3}
  printf -v "$1" '%s' "${saved[$1]}"
}

# confirm question default(y|n)
confirm() {
  local reply=""
  [ "$yes" = 1 ] || read -rp "$1 [$2]: " reply
  case "${reply:-$2}" in [yY]*) return 0 ;; *) return 1 ;; esac
}

choose_extras() {
  local entry name default known=" "
  if [ -z "${EXTRAS+x}" ]; then
    EXTRAS=""
    [ "$yes" = 1 ] || echo "Extras:"
    for entry in "${extras[@]}"; do
      name=${entry%%|*}
      case " ${saved[EXTRAS]-} " in *" $name "*) default=y ;; *) default=n ;; esac
      if confirm "  ${entry#*|}?" "$default"; then EXTRAS="${EXTRAS:+$EXTRAS }$name"; fi
    done
    saved[EXTRAS]=$EXTRAS
  fi
  for entry in "${extras[@]}"; do known+="${entry%%|*} "; done
  for name in $EXTRAS; do
    case "$known" in *" $name "*) ;; *) die "unknown extra \"$name\", expected any of:$known" ;; esac
  done

  if has runner; then
    if [ -z "${RUNNER_TOKEN:-}" ]; then
      echo "Jobs on the runner control Docker, which equals root on this machine. For a public"
      echo "repository, require approval for all outside contributors first."
    fi
    ask RUNNER_URL "  Repository or organization URL" ""
    ask RUNNER_TOKEN "  Registration token" ""
    ask_optional RUNNER_LABELS "  Extra labels, separated by commas"
    ask RUNNER_CONTAINER_ONLY "  Refuse jobs without a container of their own?" n
    if [ -z "$RUNNER_URL" ] || [ -z "$RUNNER_TOKEN" ]; then die "the runner needs RUNNER_URL and RUNNER_TOKEN"; fi
  fi
}

# --- Proxmox host ------------------------------------------------------------------------------

# Proxmox bug 7006 stops Docker in containers. Fixed in lxc-pve 6.0.5-2 (Proxmox 9) and 6.0.0-2 (Proxmox 8).
lxc_is_fixed() {
  case "$1" in
    6.0.0-*) dpkg --compare-versions "$1" ge 6.0.0-2 ;;
    *) dpkg --compare-versions "$1" ge 6.0.5-2 ;;
  esac
}

# suggest_ip address container-id: a private address gets the container ID as its last number, if that fits.
suggest_ip() {
  local private='^((10\.[0-9]+|172\.(1[6-9]|2[0-9]|3[01])|192\.168)\.[0-9]+)\.[0-9]+(/[0-9]+)?$'
  if [[ "$1" =~ $private ]] && [ "$2" -ge 2 ] && [ "$2" -le 245 ]; then
    echo "${BASH_REMATCH[1]}.$2${BASH_REMATCH[4]}"
  else
    echo "$1"
  fi
}

active_storages() { pvesm status --content "$1" | awk 'NR > 1 && $3 == "active" { print $1 }'; }

# Proxmox leaves a new container's firewall off. On, it drops everything that comes in.
turn_firewall_on() {
  local api
  api="/nodes/$(hostname -s)/lxc/$CT_ID/firewall"
  pvesh set "$api/options" --enable 1 --policy_in DROP --dhcp 1 >/dev/null
  if [ -n "$SSH_KEY" ]; then
    pvesh create "$api/rules" --type in --action ACCEPT --macro SSH --enable 1 >/dev/null
  fi
}

datacenter_firewall_is_on() {
  pvesh get /cluster/firewall/options --output-format json | grep -qE '"enable" *: *"?1'
}

wait_in_container() { # what command...
  local what=$1 _
  shift
  for _ in $(seq 60); do
    if pct exec "$CT_ID" -- "$@" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  die "container $CT_ID: no $what after a minute"
}

offer_apparmor_off() {
  cat <<TEXT

Docker is installed in container $CT_ID, but AppArmor on this host stops it from starting containers.
  Best fix:  update Proxmox (apt update && apt full-upgrade), then restart the container.
  Otherwise: turn AppArmor off for this one container. Docker then works, but a break-out
             from the container meets one barrier less on its way to the host.
TEXT
  if ! confirm "Turn AppArmor off for container $CT_ID?" n; then
    echo "Left as it is. After updating: pct reboot $CT_ID && pct exec $CT_ID -- docker run --rm hello-world"
    exit 1
  fi
  cat >> "/etc/pve/lxc/$CT_ID.conf" <<'CONF'
lxc.apparmor.profile: unconfined
lxc.mount.entry: /dev/null sys/module/apparmor/parameters/enabled none bind 0 0
CONF
  pct reboot "$CT_ID"
  wait_in_container "Docker" docker info
  pct exec "$CT_ID" -- docker run --rm hello-world >/dev/null || die "Docker still cannot start containers"
  echo "Docker works now."
}

proxmox_mode() {
  local lxc storages template_storage template downloaded net status=0 options=() name incoming="nothing comes in"
  step "Proxmox host: this creates a container and sets that up. The host gets no new packages."

  lxc=$(dpkg-query -W -f '${Version}' lxc-pve)
  if ! lxc_is_fixed "$lxc"; then
    echo "lxc-pve $lxc is too old for Docker in a container. Update Proxmox first: apt update && apt full-upgrade"
    confirm "Continue anyway?" n || exit 1
  fi

  storages=$(active_storages rootdir)
  [ -n "$storages" ] || die "no active storage accepts containers"
  template_storage=$(active_storages vztmpl | head -n 1)
  [ -n "$template_storage" ] || die "no active storage accepts container templates"

  ask CT_ID "Container ID" "$(pvesh get /cluster/nextid | tr -d '"')"
  [[ "$CT_ID" =~ ^[1-9][0-9]{2,8}$ ]] || die "a container ID is a number from 100 up, not \"$CT_ID\""
  ask_prefilled CT_HOSTNAME "Hostname" dev
  ask CT_OS "Ubuntu version (24.04 or 26.04)" 24.04
  ask CT_STORAGE "Storage (${storages//$'\n'/, })" "${storages%%$'\n'*}"
  ask CT_DISK "Disk in GB" 64
  ask CT_CORES "CPU cores" 4
  ask CT_MEMORY "Memory in MB" 8192
  ask CT_BRIDGE "Network bridge" vmbr0
  ask_optional CT_VLAN "VLAN tag"
  saved[CT_IP]=$(suggest_ip "${saved[CT_IP]:-dhcp}" "$CT_ID")
  ask_prefilled CT_IP "IP address with prefix (10.0.0.5/24), or dhcp" dhcp
  if [ "$CT_IP" = dhcp ]; then CT_GATEWAY=""; else ask_optional CT_GATEWAY "Gateway"; fi
  ask SETUP_USER "Account to create in the container" dev
  ask_optional SSH_KEY "SSH public key for $SETUP_USER"
  choose_extras

  net="name=eth0,bridge=$CT_BRIDGE,firewall=1,ip=$CT_IP${CT_GATEWAY:+,gw=$CT_GATEWAY}${CT_VLAN:+,tag=$CT_VLAN}"
  if has tailscale; then options+=(--dev0 /dev/net/tun); fi
  if [ -n "$SSH_KEY" ]; then incoming="only SSH comes in"; fi

  step "Container $CT_ID ($CT_HOSTNAME)"
  echo "Ubuntu $CT_OS, unprivileged, $CT_CORES cores, $CT_MEMORY MB memory, $CT_DISK GB on $CT_STORAGE"
  echo "Network: $net"
  echo "Firewall: on, $incoming"
  echo "Extras: ${EXTRAS:-none}"
  confirm "Create it?" y || exit 1
  save_answers

  pveam update >/dev/null || echo "warning: could not refresh the template list"
  template=$(pveam available --section system | awk '{ print $2 }' | grep "^ubuntu-$CT_OS-standard_" | sort -V | tail -n 1 || true)
  [ -n "$template" ] || die "Proxmox offers no Ubuntu $CT_OS template"
  downloaded=$(pveam list "$template_storage")
  case "$downloaded" in *"/$template"*) ;; *) pveam download "$template_storage" "$template" ;; esac

  pct create "$CT_ID" "$template_storage:vztmpl/$template" --hostname "$CT_HOSTNAME" \
    --unprivileged 1 --features nesting=1,keyctl=1 --onboot 1 --timezone host \
    --cores "$CT_CORES" --memory "$CT_MEMORY" --swap 1024 --rootfs "$CT_STORAGE:$CT_DISK" \
    --net0 "$net" "${options[@]}"
  turn_firewall_on
  pct start "$CT_ID"
  wait_in_container "network" getent hosts archive.ubuntu.com

  # The answers go in as a file: a token on a command line would show in the host's process list.
  settings=$(mktemp)
  trap 'rm -f "$settings"' EXIT
  for name in SETUP_USER SSH_KEY EXTRAS RUNNER_URL RUNNER_TOKEN RUNNER_LABELS RUNNER_CONTAINER_ONLY; do
    printf '%s=%q\n' "$name" "${!name-}"
  done > "$settings"
  pct push "$CT_ID" "$self" /root/dev-setup.sh
  pct push "$CT_ID" "$settings" /root/dev-setup.env --perms 0600
  # shellcheck disable=SC2016 # expanded in the container
  pct exec "$CT_ID" -- bash -c \
    'set -a; . /root/dev-setup.env; rm -f /root/dev-setup.env; exec bash /root/dev-setup.sh --yes' || status=$?
  case "$status" in
    0) ;;
    "$DOCKER_BLOCKED") offer_apparmor_off ;;
    *) die "setup stopped in container $CT_ID. To try again: pct enter $CT_ID, then bash /root/dev-setup.sh" ;;
  esac

  step "Container $CT_ID is ready"
  echo "Root shell: pct enter $CT_ID"
  if [ -n "$SSH_KEY" ]; then echo "SSH: ssh $SETUP_USER@$(pct exec "$CT_ID" -- hostname -I | awk '{ print $1 }')"; fi
  echo "Firewall: on, $incoming. To allow more: container $CT_ID > Firewall > Add"
  if ! datacenter_firewall_is_on; then
    echo "warning: that has no effect yet, because the firewall of the datacenter is off."
    echo "         Datacenter > Firewall > Options turns it on. It then also filters access to the"
    echo "         Proxmox hosts, so first add rules for the addresses you manage them from."
  fi
}

# --- This machine ------------------------------------------------------------------------------

# add_source key-file key-url repository suite component: skipped when the repository is there already.
add_source() {
  if grep -rqsE "^(deb|URIs:).*$3" /etc/apt/sources.list /etc/apt/sources.list.d; then return; fi
  curl -fsSL "$2" -o "/etc/apt/keyrings/$1"
  chmod a+r "/etc/apt/keyrings/$1"
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/$1] $3 $4 $5" > "/etc/apt/sources.list.d/${1%.*}.list"
}

install_packages() {
  local packages=("${common[@]}")
  step "Package sources"
  apt-get update
  apt-get install -y --no-install-recommends ca-certificates curl software-properties-common
  add-apt-repository -y universe
  install -d -m 0755 /etc/apt/keyrings
  add_source docker.asc https://download.docker.com/linux/ubuntu/gpg \
    https://download.docker.com/linux/ubuntu "$VERSION_CODENAME" stable
  add_source github-cli.gpg https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    https://cli.github.com/packages stable main
  add_source nodesource.asc https://deb.nodesource.com/gpgkey/nodesource.gpg.key \
    "https://deb.nodesource.com/node_$NODE_MAJOR.x" nodistro main
  if has tailscale; then
    add_source tailscale.gpg "https://pkgs.tailscale.com/stable/ubuntu/$VERSION_CODENAME.noarmor.gpg" \
      https://pkgs.tailscale.com/stable/ubuntu "$VERSION_CODENAME" main
    packages+=(tailscale)
  fi
  apt-get update

  step "Packages"
  if has windows-cross; then packages+=(mingw-w64 nasm); fi
  if has sd-image; then packages+=(debootstrap ubuntu-keyring mtools libfuse2t64 dosfstools e2fsprogs); fi
  # The runner is a .NET program and needs ICU, whose package name changes with each release.
  if has runner; then packages+=("$(apt-cache pkgnames libicu | grep -E '^libicu[0-9]+$' | sort -V | tail -n 1)"); fi
  if [ -n "$SSH_KEY" ]; then packages+=(openssh-server); fi
  # --no-remove: stop, rather than replace, an existing docker.io, podman-docker or rustc.
  apt-get install -y --no-install-recommends --no-remove "${packages[@]}"
  systemctl enable --now docker
}

set_up_account() {
  local home
  step "Account: $SETUP_USER"
  if ! id "$SETUP_USER" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash "$SETUP_USER"
    # A new account has no password. The docker group equals root anyway, so this adds no access.
    echo "$SETUP_USER ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-dev-setup
    chmod 0440 /etc/sudoers.d/90-dev-setup
  fi
  usermod -aG docker "$SETUP_USER"
  if [ -n "$SSH_KEY" ]; then
    home=$(user_home)
    install -d -m 0700 -o "$SETUP_USER" -g "$(id -gn "$SETUP_USER")" "$home/.ssh"
    touch "$home/.ssh/authorized_keys"
    grep -qxF "$SSH_KEY" "$home/.ssh/authorized_keys" || echo "$SSH_KEY" >> "$home/.ssh/authorized_keys"
    chown "$(owner)" "$home/.ssh/authorized_keys"
    chmod 0600 "$home/.ssh/authorized_keys"
  fi
  cat > /etc/profile.d/dev-setup.sh <<'PROFILE'
for d in "$HOME/go/bin" "$HOME/.cargo/bin" "$HOME/.local/bin"; do
  case ":$PATH:" in *":$d:"*) ;; *) PATH="$d:$PATH" ;; esac
done
export PATH
unset d
PROFILE
}

install_go() {
  local release version file sha
  release=$(curl -fsSL 'https://go.dev/dl/?mode=json' | jq '[.[] | select(.stable)][0]')
  version=$(jq -r .version <<< "$release")
  if [ "$(sed -n 1p /usr/local/go/VERSION 2>/dev/null)" = "$version" ]; then return; fi
  file="$version.linux-amd64.tar.gz"
  sha=$(jq -r --arg file "$file" '.files[] | select(.filename == $file) | .sha256' <<< "$release")
  curl -fsSL "https://go.dev/dl/$file" -o "$work/$file"
  echo "$sha  $work/$file" | sha256sum --check --quiet
  rm -rf /usr/local/go
  tar -C /usr/local -xzf "$work/$file"
  ln -sf /usr/local/go/bin/go /usr/local/go/bin/gofmt /usr/local/bin/
}

install_languages() {
  step "Languages: Go, Rust, Bun, pnpm, and the libraries Chromium needs"
  install_go
  as_user rustup toolchain install stable --profile minimal -c rustfmt -c clippy
  as_user rustup default stable
  if has windows-cross; then as_user rustup target add x86_64-pc-windows-gnu; fi
  npm install --global --no-fund --no-audit bun@latest
  corepack enable pnpm
  npx --yes playwright@latest install-deps chromium
}

install_runner() {
  local home dir release version file sha labels=()
  step "GitHub Actions runner"
  home=$(user_home)
  dir="$home/actions-runner"
  if [ -f "$dir/.runner" ]; then echo "Already registered in $dir"; return; fi
  release=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest)
  version=$(jq -r '.tag_name | ltrimstr("v")' <<< "$release")
  file="actions-runner-linux-x64-$version.tar.gz"
  sha=$(jq -r --arg file "$file" '.assets[] | select(.name == $file) | .digest | ltrimstr("sha256:")' <<< "$release")
  curl -fsSL "https://github.com/actions/runner/releases/download/v$version/$file" -o "$work/$file"
  echo "$sha  $work/$file" | sha256sum --check --quiet
  install -d -o "$SETUP_USER" -g "$(id -gn "$SETUP_USER")" "$dir"
  tar -C "$dir" -xzf "$work/$file"
  chown -R "$(owner)" "$dir"
  if [ -n "$RUNNER_LABELS" ]; then labels=(--labels "$RUNNER_LABELS"); fi
  as_user "$dir/config.sh" --unattended --replace --url "$RUNNER_URL" --token "$RUNNER_TOKEN" \
    --name "$(hostname)" "${labels[@]}"
  case "$RUNNER_CONTAINER_ONLY" in
    [yY]*) echo ACTIONS_RUNNER_REQUIRE_JOB_CONTAINER=true >> "$dir/.env"; chown "$(owner)" "$dir/.env" ;;
  esac
  (cd "$dir" && ./svc.sh install "$SETUP_USER" && ./svc.sh start)
}

check_docker() {
  local output
  if output=$(docker run --rm hello-world 2>&1); then echo "Docker runs containers"; return; fi
  echo "$output" >&2
  if grep -qiE 'ip_unprivileged_port_start|apparmor' <<< "$output"; then
    echo "error: AppArmor on the Proxmox host stops Docker from starting containers" >&2
    exit "$DOCKER_BLOCKED"
  fi
  die "Docker cannot start a container"
}

local_mode() {
  # shellcheck source=/dev/null
  . /etc/os-release
  case "$ID:$VERSION_ID" in
    ubuntu:24.04 | ubuntu:26.04) ;;
    *) die "expected Ubuntu 24.04 or 26.04, found ${PRETTY_NAME:-$ID}" ;;
  esac
  [ "$(dpkg --print-architecture)" = amd64 ] || die "expected an x64 machine"

  ask SETUP_USER "Account to set up" "${SUDO_USER:-dev}"
  if id "$SETUP_USER" >/dev/null 2>&1; then SSH_KEY=${SSH_KEY-}; fi
  ask_optional SSH_KEY "SSH public key for $SETUP_USER"
  choose_extras
  if has runner && [ "$SETUP_USER" = root ]; then die "the runner does not run as root: pick another account"; fi
  save_answers

  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  install_packages
  set_up_account
  install_languages
  # shellcheck disable=SC2016 # expanded by the account's shell
  if has claude; then as_user bash -c 'curl -fsSL https://claude.ai/install.sh | bash'; fi
  if has runner; then install_runner; fi

  step "Installed"
  docker --version
  gh --version | head -n 1
  echo "Node $(node --version), Bun $(bun --version), $(go version | cut -d' ' -f3)"
  as_user rustc --version
  psql --version
  df -h --output=avail,target / | tail -n 1 | awk '{ print $1 " free on " $2 }'
  check_docker
  if has tailscale; then echo "Next: sudo tailscale up"; fi
  if has claude; then echo "Next: sign in with \"claude\" as $SETUP_USER"; fi
}

for arg in "$@"; do
  case "$arg" in
    --yes | -y) yes=1 ;;
    --help | -h) sed -n '2,/^$/s/^# \{0,1\}//p' "$self"; exit 0 ;;
    *) die "unknown option $arg (see --help)" ;;
  esac
done
[ -f "$self" ] || die "save the script to a file first, then run that"
[ "$(id -u)" = 0 ] || die "run it as root: sudo bash $0"
[ "$yes" = 1 ] || [ -t 0 ] || die "no terminal to ask questions on: run it from a file, or add --yes"

load_answers
if command -v pveversion >/dev/null; then proxmox_mode; else local_mode; fi
