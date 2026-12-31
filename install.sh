#!/usr/bin/env bash
# Installs and configures mattico-hub on Debian (x86_64), e.g. a mini PC or an old laptop. Safe to re-run.
# Settings live in .env (see .env.example). Optional features are switched on there.
set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")"

JF=http://localhost:8096
IM=http://localhost:2283/api
QB=http://localhost:8080
SONARR=http://localhost:8989
RADARR=http://localhost:7878
PROWLARR=http://localhost:9696
HA=http://localhost:8123
PH=http://localhost:8053
# LG TV domains blocked on top of Pi-hole's blocklist.
# Keep lgtvonline.lge.com (connectivity check) and lgtvsdp.com (app store, logins) resolvable.
PIHOLE_FIRMWARE=(snu.lge.com su.lge.com su-ssl.lge.com ngfts.lge.com aic-ngfts.lge.com)
PIHOLE_ADS=(us.info.lgsmartad.com info.lgsmartad.com lgad.cjpowercast.com ad.lgappstv.com)
PIHOLE_REGEX=('(\.|^)lgsmartad\.com$' '^([a-z]+\.)?(ads|videoads|recommend)\.lgtvcommon\.com$' '^[a-z]+-ngfts\.lge\.com$')
# Subdomains served by Caddy (keep in sync with the Caddyfile).
APPS=(jellyfin seerr immich qbittorrent sonarr radarr prowlarr pihole homeassistant)

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mxx  %s\033[0m\n' "$*" >&2; exit 1; }
ask()  { local a; read -r -p "$1 " a </dev/tty; printf '%s' "$a"; }
# is_on VAR: true when the variable named VAR is "true" (any case).
is_on() { [[ ${!1:-} == [Tt][Tt][Rr][Uu][Ee] ]]; }

preflight() {
  [[ $EUID -ne 0 ]] || die "Run as your normal user, not with sudo. The script asks for sudo when needed."
  [[ $(uname -m) == x86_64 ]] || die "An x86_64 system is required (found $(uname -m))."
  grep -q '^ID=debian' /etc/os-release || warn "This script is tested on Debian only."
  [[ -f docker-compose.yml && -f .env.example ]] || die "Run this from inside the mattico-hub repository."
  sudo -v
}

is_apple() { [[ $(cat /sys/class/dmi/id/sys_vendor 2>/dev/null) == "Apple Inc." ]]; }

# LAPTOP_TWEAKS=auto applies the laptop tweaks only on laptop-type chassis (8 portable, 9 laptop, 10 notebook, 14 sub-notebook).
laptop_tweaks() {
  case ${LAPTOP_TWEAKS,,} in
    true) return 0 ;;
    false) return 1 ;;
  esac
  [[ $(cat /sys/class/dmi/id/chassis_type 2>/dev/null) =~ ^(8|9|10|14)$ ]]
}

install_packages() {
  log "Updating the system"
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y curl jq openssl avahi-daemon avahi-utils
  # mbpfan: proper fan control for MacBooks (the default curve lets the CPU run very hot).
  if is_apple; then
    sudo DEBIAN_FRONTEND=noninteractive apt-get install -y mbpfan
    sudo systemctl enable --now mbpfan
  fi
}

setup_laptop() {
  log "Configuring networking and power"
  # Pi-hole needs port 53, which systemd-resolved's stub listener takes if it is running.
  if systemctl is-active --quiet systemd-resolved; then
    sudo mkdir -p /etc/systemd/resolved.conf.d
    printf '[Resolve]\nDNSStubListener=no\n' | sudo tee /etc/systemd/resolved.conf.d/pihole.conf >/dev/null
    sudo systemctl restart systemd-resolved
  fi

  laptop_tweaks || { echo "Not a laptop (LAPTOP_TWEAKS=$LAPTOP_TWEAKS): skipping lid, suspend and screen settings."; return 0; }
  # Keep running with the lid closed and never suspend.
  sudo mkdir -p /etc/systemd/logind.conf.d
  printf '[Login]\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' \
    | sudo tee /etc/systemd/logind.conf.d/server.conf >/dev/null
  sudo systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null

  # Turn the built-in screen off after 1 minute of console inactivity.
  if [[ -f /etc/default/grub ]] && ! grep -q consoleblank /etc/default/grub; then
    sudo sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT="/&consoleblank=60 /' /etc/default/grub
    sudo update-grub
  fi
}

setup_shell() {
  log "Configuring the shell"
  # Tools installed per user (claude, gh, aws, ...) live in ~/.local/bin. Debian's ~/.bashrc returns early for
  # non-interactive shells, so put the PATH line above that: `ssh <host> gh ...` then finds them too.
  touch ~/.bashrc
  if ! grep -q 'mattico-hub: PATH' ~/.bashrc; then
    { printf '# mattico-hub: PATH\ncase ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac\n\n'; cat ~/.bashrc; } >~/.bashrc.new
    mv ~/.bashrc.new ~/.bashrc
  fi

  # zsh with Oh My Zsh as the login shell (also what Rex terminals and ssh commands use). zsh does not read
  # ~/.bashrc, and ~/.zshenv is the one file it reads for every shell, even `ssh <host> gh ...`, so the PATH goes there.
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y zsh git
  touch ~/.zshenv
  if ! grep -q 'mattico-hub: PATH' ~/.zshenv; then
    printf '# mattico-hub: PATH\ntypeset -U path\npath=("$HOME/.local/bin" $path)\n' >>~/.zshenv
  fi
  if [[ ! -d ~/.oh-my-zsh ]]; then
    local omz
    omz=$(mktemp)
    curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh -o "$omz" \
      && KEEP_ZSHRC=yes sh "$omz" --unattended \
      || warn "Oh My Zsh install failed. Re-run ./install.sh to retry."
    rm -f "$omz"
  fi
  # Prompt theme: robbyrussell with the blue parts (git:( and )) in green.
  if [[ -d ~/.oh-my-zsh ]]; then
    mkdir -p ~/.oh-my-zsh/custom/themes
    cat >~/.oh-my-zsh/custom/themes/mattico.zsh-theme <<'THEME'
# robbyrussell with the blue parts (git:( and )) in green
PROMPT="%(?:%{$fg_bold[green]%}%1{➜%} :%{$fg_bold[red]%}%1{➜%} ) %{$fg[cyan]%}%c%{$reset_color%}"
PROMPT+=' $(git_prompt_info)'

ZSH_THEME_GIT_PROMPT_PREFIX="%{%B%F{77}%}git:(%{$fg[red]%}"
ZSH_THEME_GIT_PROMPT_SUFFIX="%{$reset_color%} "
ZSH_THEME_GIT_PROMPT_DIRTY="%{%F{77}%}) %{$fg[yellow]%}%1{✗%}"
ZSH_THEME_GIT_PROMPT_CLEAN="%{%F{77}%})"
THEME
    [[ ! -f ~/.zshrc ]] || sed -i 's/^ZSH_THEME=.*/ZSH_THEME="mattico"/' ~/.zshrc
  fi
  [[ $(getent passwd "$USER" | cut -d: -f7) == "$(command -v zsh)" ]] || sudo chsh -s "$(command -v zsh)" "$USER"

  # A headless server has no one to unlock the GNOME keyring (SSH key logins never do). gh and other tools that
  # look up secrets over D-Bus then hang for minutes waiting for a prompt, so remove it: they fall back to files.
  local p pkgs=()
  for p in gnome-keyring gnome-keyring-pkcs11 libpam-gnome-keyring; do
    dpkg -s "$p" &>/dev/null && pkgs+=("$p")
  done
  [[ ${#pkgs[@]} -eq 0 ]] || sudo DEBIAN_FRONTEND=noninteractive apt-get purge -y "${pkgs[@]}"
}

find_disk() {
  DISK=${STORAGE_DISK:-}
  [[ -n $DISK ]] && return
  local d cands=()
  # Only disks with nothing mounted (and no swap) on them, so the system disk is never offered.
  for d in $(lsblk -dnpo NAME,TYPE | awk '$2=="disk" && $1 ~ /^\/dev\/(sd|nvme)/ {print $1}'); do
    if [[ -z $(lsblk -nro MOUNTPOINT "$d" | tr -d '[:space:]') ]]; then cands+=("$d"); fi
  done
  if (( ${#cands[@]} == 1 )); then
    DISK=${cands[0]}
  elif (( ${#cands[@]} > 1 )); then
    lsblk -dpo NAME,SIZE,MODEL "${cands[@]}"
    DISK=$(ask "Several disks found. Which one should be used for storage (e.g. /dev/sda)?")
    [[ " ${cands[*]} " == *" $DISK "* ]] || die "Unknown disk: $DISK"
  fi
}

format_disk() {
  echo
  lsblk -po NAME,SIZE,MODEL,FSTYPE,LABEL "$DISK"
  echo
  warn "$DISK will be ERASED and formatted as ext4. Everything on it will be lost."
  [[ $(ask "Type ERASE to continue (anything else aborts):") == ERASE ]] || die "Aborted. Nothing was changed."

  local p
  for p in $(lsblk -lnpo NAME "$DISK" | tail -n +2); do sudo umount "$p" 2>/dev/null || true; done
  sudo wipefs -a "$DISK"
  printf 'label: gpt\n,,L\n' | sudo sfdisk --quiet "$DISK"
  sudo udevadm settle
  PART=$(lsblk -lnpo NAME "$DISK" | sed -n 2p)
  [[ -n $PART ]] || die "Partition not found on $DISK after formatting."
  sudo mkfs.ext4 -F -L storage "$PART"
}

setup_storage() {
  log "Setting up storage at $STORAGE"
  USE_EXTERNAL=1
  if findmnt -rno TARGET "$STORAGE" >/dev/null; then
    echo "$STORAGE is already mounted."
    return
  fi

  PART=$(sudo blkid -L storage || true)
  if [[ -n $PART ]]; then
    echo "Found an existing ext4 partition labelled 'storage' ($PART). Reusing it, no formatting."
  else
    find_disk
    if [[ -z $DISK ]]; then
      [[ $(ask "No external disk found. Store everything on the internal disk instead? [y/N]") =~ ^[Yy]$ ]] \
        || die "Connect the external disk and run the script again."
      USE_EXTERNAL=0
      sudo mkdir -p "$STORAGE"
      sudo chown "$USER:$USER" "$STORAGE"
      return
    fi
    format_disk
  fi

  local uuid
  uuid=$(sudo blkid -s UUID -o value "$PART")
  sudo mkdir -p "$STORAGE"
  sudo sed -i "\| $STORAGE |d" /etc/fstab
  echo "UUID=$uuid $STORAGE ext4 defaults,noatime,nofail 0 2" | sudo tee -a /etc/fstab >/dev/null
  sudo systemctl daemon-reload
  sudo mount "$STORAGE"
  sudo chown "$USER:$USER" "$STORAGE"
  df -h "$STORAGE"
}

configure_docker() {
  log "Configuring Docker"
  if [[ ! -f /etc/docker/daemon.json ]]; then
    sudo mkdir -p /etc/docker
    local root=""
    # Keep images next to the data on the external disk.
    [[ $USE_EXTERNAL == 1 ]] && root="\"data-root\": \"$STORAGE/docker\","
    sudo tee /etc/docker/daemon.json >/dev/null <<EOF
{
  $root
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
EOF
    systemctl is-active --quiet docker && sudo systemctl restart docker
  fi

  if [[ $USE_EXTERNAL == 1 ]]; then
    # Never start containers before the external disk is mounted, or they would write to the internal disk.
    sudo mkdir -p /etc/systemd/system/docker.service.d
    printf '[Unit]\nRequiresMountsFor=%s\n' "$STORAGE" \
      | sudo tee /etc/systemd/system/docker.service.d/storage.conf >/dev/null
    sudo systemctl daemon-reload
  fi
}

install_docker() {
  log "Installing Docker"
  if command -v docker >/dev/null; then
    echo "Docker is already installed."
  else
    curl -fsSL https://get.docker.com | sudo sh
  fi
  sudo systemctl enable --now docker containerd
  id -nG "$USER" | grep -qw docker || sudo usermod -aG docker "$USER"
}

setup_swap() {
  log "Checking swap"
  local cur
  cur=$(free -m | awk '/^Swap:/ {print $2}')
  if (( cur >= SWAP_MB - 100 )); then
    echo "Swap is already ${cur} MB."
    return
  fi
  local f=$STORAGE/swapfile
  if [[ ! -f $f ]]; then
    sudo fallocate -l "${SWAP_MB}M" "$f"
    sudo chmod 600 "$f"
    sudo mkswap "$f" >/dev/null
  fi
  grep -q "^$f " /etc/fstab || echo "$f none swap sw,nofail 0 0" | sudo tee -a /etc/fstab >/dev/null
  sudo swapon "$f" 2>/dev/null || true
  free -m | grep Swap
}

# set_env KEY VALUE: overwrites KEY in .env (the key must exist). fill_env: only when KEY is blank.
set_env() { sed -i "s|^$1=.*|$1=$2|" .env; }
fill_env() { grep -q "^$1=." .env || set_env "$1" "$2"; }

# Creates .env from .env.example, or completes an existing one (also one that only holds a few lines
# you wrote yourself): keys that are missing are added with their defaults, blank ones are generated.
# Values that are already set are never touched. Runs first, so every later step can read the settings.
prepare_env() {
  log "Preparing .env"
  if [[ -f .env ]]; then
    echo ".env already exists, completing it and keeping your values."
    [[ -z $(tail -c1 .env) ]] || echo >>.env
  else
    : >.env
    echo "Creating .env with generated passwords."
  fi
  chmod 600 .env

  local line key
  while IFS= read -r line; do
    [[ $line =~ ^([A-Z][A-Z0-9_]*)= ]] || continue
    key=${BASH_REMATCH[1]}
    grep -q "^$key=" .env || printf '%s\n' "$line" >>.env
  done <.env.example

  fill_env PUID "$(id -u)"
  fill_env PGID "$(id -g)"
  fill_env TZ "$(timedatectl show -p Timezone --value 2>/dev/null || echo Etc/UTC)"
  fill_env ADMIN_USER "$USER"
  fill_env DOMAIN "$(hostname).local"
  fill_env TAILSCALE_DOMAIN "$(hostname).lan"
  fill_env ADMIN_EMAIL "admin@$(hostname).local"
  fill_env ADMIN_PASSWORD "$(openssl rand -hex 8)"
  fill_env IMMICH_DB_PASSWORD "$(openssl rand -hex 16)"
  local k
  for k in PROWLARR_API_KEY SONARR_API_KEY RADARR_API_KEY MQTT_PASSWORD; do
    fill_env "$k" "$(openssl rand -hex 16)"
  done

  # Folders derive from STORAGE_DIR unless you set them yourself.
  local dir
  fill_env STORAGE_DIR /mnt/storage
  dir=$(sed -n 's/^STORAGE_DIR=//p' .env | tail -n1)
  fill_env CONFIG_DIR "$dir/config"
  fill_env DATA_DIR "$dir/data"
  fill_env IMMICH_UPLOAD_DIR "$dir/immich/library"
  fill_env IMMICH_DB_DIR "$dir/immich/postgres"

  # GPU passthrough for Jellyfin only where there is a GPU; otherwise it transcodes on the CPU.
  if [[ -d /dev/dri ]] && getent group render >/dev/null; then
    set_env COMPOSE_FILE docker-compose.yml:docker-compose.gpu.yml
    set_env RENDER_GID "$(getent group render | cut -d: -f3)"
  else
    warn "No GPU found (/dev/dri or the render group): Jellyfin will transcode in software."
    set_env COMPOSE_FILE docker-compose.yml
  fi

  set -a; source .env; set +a
  STORAGE=$STORAGE_DIR
}

create_dirs() {
  log "Creating folders"
  local lib extra=()
  IFS=, read -ra extra <<<"$JELLYFIN_EXTRA_LIBRARIES"
  for lib in "${extra[@]}"; do
    lib=${lib// /}
    [[ -z $lib ]] || mkdir -p "$DATA_DIR/media/${lib,,}"
  done
  mkdir -p "$CONFIG_DIR"/{caddy/data,caddy/config,jellyfin/config,jellyfin/cache,qbittorrent,prowlarr,sonarr,radarr,seerr,pihole,homeassistant,mosquitto/data,immich/model-cache} \
           "$DATA_DIR"/media/{movies,series,music} \
           "$DATA_DIR"/downloads/{complete,incomplete,watch,movies,series} \
           "$IMMICH_UPLOAD_DIR" "$IMMICH_DB_DIR"
  # Only on the first run, so later edits to Home Assistant's config are kept.
  local ha=$CONFIG_DIR/homeassistant
  [[ -f $ha/configuration.yaml ]] || cp homeassistant/configuration.yaml "$ha/"
  [[ -f $ha/automations.yaml ]] || echo '[]' >"$ha/automations.yaml"
  touch "$ha/scripts.yaml" "$ha/scenes.yaml"
}

setup_mdns() {
  log "Publishing http://<app>.$DOMAIN on the local network"
  # Avahi only announces <hostname>.local, so each subdomain gets its own avahi-publish process.
  sudo tee /usr/local/bin/mdns-alias >/dev/null <<'EOF'
#!/bin/sh
ip=$(ip -4 route get 1.1.1.1 | sed -n 's/.* src \([0-9.]*\).*/\1/p')
exec avahi-publish -a -R "$1" "$ip"
EOF
  sudo chmod 755 /usr/local/bin/mdns-alias
  sudo tee /etc/systemd/system/mdns-alias@.service >/dev/null <<'EOF'
[Unit]
Description=Announce %i over mDNS
Requires=avahi-daemon.service
After=avahi-daemon.service network-online.target
Wants=network-online.target

[Service]
ExecStart=/usr/local/bin/mdns-alias %i
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  local app
  for app in "${APPS[@]}"; do
    sudo systemctl enable "mdns-alias@$app.$DOMAIN" >/dev/null 2>&1
    # Restart so a changed IP address is picked up on re-runs.
    sudo systemctl restart "mdns-alias@$app.$DOMAIN"
  done
}

setup_tailscale() {
  log "Setting up Tailscale (remote access to the apps)"
  command -v tailscale >/dev/null || curl -fsSL https://tailscale.com/install.sh | sh
  if ! tailscale status >/dev/null 2>&1; then
    echo "Open the link below and log in with your Tailscale account to add this server."
    # The server keeps its own DNS: Pi-hole runs here.
    sudo tailscale up --accept-dns=false
  fi
  TAILSCALE_IP=$(tailscale ip -4)
  set_env TAILSCALE_IP "$TAILSCALE_IP"
  # Pi-hole answers <app>.$TAILSCALE_DOMAIN with the Tailscale IP (compose reads this from .env).
  TAILSCALE_DNS_HOSTS="$TAILSCALE_IP $(printf '%s.'"$TAILSCALE_DOMAIN"' ' "${APPS[@]}")"
  set_env TAILSCALE_DNS_HOSTS "\"${TAILSCALE_DNS_HOSTS% }\""

  # From Tailscale only SSH, Caddy (port 80, which serves every app), Pi-hole DNS and, if installed, Orca (6768) get through.
  # mangle PREROUTING sees the original port before Docker rewrites it, and comes before Tailscale's own accept rules.
  sudo tee /usr/local/bin/tailscale-firewall >/dev/null <<'EOF'
#!/bin/sh
set -e
for ipt in iptables ip6tables; do
  icmp=icmp; [ "$ipt" = ip6tables ] && icmp=ipv6-icmp
  $ipt -t mangle -N ts-hub 2>/dev/null || $ipt -t mangle -F ts-hub
  $ipt -t mangle -A ts-hub -m conntrack --ctstate ESTABLISHED,RELATED -j RETURN
  $ipt -t mangle -A ts-hub -p tcp --dport 22 -j RETURN
  $ipt -t mangle -A ts-hub -p tcp --dport 80 -j RETURN
  $ipt -t mangle -A ts-hub -p tcp --dport 6768 -j RETURN
  $ipt -t mangle -A ts-hub -p tcp --dport 53 -j RETURN
  $ipt -t mangle -A ts-hub -p udp --dport 53 -j RETURN
  $ipt -t mangle -A ts-hub -p $icmp -j RETURN
  $ipt -t mangle -A ts-hub -j DROP
  $ipt -t mangle -C PREROUTING -i tailscale0 -j ts-hub 2>/dev/null || $ipt -t mangle -I PREROUTING -i tailscale0 -j ts-hub
done
EOF
  sudo chmod 755 /usr/local/bin/tailscale-firewall
  is_on INSTALL_ORCA || sudo sed -i '/--dport 6768/d' /usr/local/bin/tailscale-firewall
  sudo tee /etc/systemd/system/tailscale-firewall.service >/dev/null <<'EOF'
[Unit]
Description=Only allow SSH, Caddy and DNS (and Orca, if installed) over Tailscale
Before=tailscaled.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/tailscale-firewall

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable tailscale-firewall >/dev/null 2>&1
  sudo systemctl restart tailscale-firewall
}

# Orca server: the laptop's Orca app is only the UI, projects and agents run here.
# Listens on the Tailscale address only. Install and log in to Claude Code etc. on this server yourself.
setup_orca() {
  log "Installing the Orca server (agents run here, Orca on your laptop connects to it)"
  local arch tmp base
  if [[ ! -x /opt/orca-server/bin/orca-ide ]]; then
    arch=$(uname -m | sed 's/x86_64/x64/; s/aarch64/arm64/')
    base=https://github.com/stablyai/orca/releases/latest/download
    tmp=$(mktemp -d)
    ( cd "$tmp" \
      && curl -fsSLO "$base/orca-server-linux-$arch.tar.gz" -O "$base/orca-server-sha256sums.txt" \
      && sha256sum --check --ignore-missing orca-server-sha256sums.txt \
      && sudo mkdir -p /opt/orca-server \
      && sudo tar -xzf "orca-server-linux-$arch.tar.gz" -C /opt/orca-server --strip-components=1 ) \
      || { rm -rf "$tmp"; return 1; }
    rm -rf "$tmp"
  fi
  sudo tee /etc/systemd/system/orca.service >/dev/null <<EOF
[Unit]
Description=Orca server
After=network-online.target tailscaled.service
Wants=network-online.target

[Service]
User=$USER
WorkingDirectory=$HOME
ExecStart=/opt/orca-server/bin/orca-ide serve --supervise --port 6768 --bind $TAILSCALE_IP --pairing-address $TAILSCALE_IP
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  sudo systemctl daemon-reload
  sudo systemctl enable orca >/dev/null 2>&1
  sudo systemctl restart orca
  sleep 3
  systemctl is-active --quiet orca || { sudo journalctl -u orca -n 20 --no-pager; return 1; }
  echo "Orca server running on $TAILSCALE_IP:6768."
}

# Rex server: lets the Rex app on your laptop open terminals and sessions here, over SSH.
# Installed for this user only (~/.local/bin, no sudo). Re-running upgrades it; a running server keeps its old version until restarted.
setup_rex() {
  log "Installing the Rex server (sessions run here, Rex on your laptop connects over SSH)"
  local tmp
  tmp=$(mktemp -d)
  curl -fsSL https://pkgs.superlogical.com/rex/install.sh -o "$tmp/install.sh" \
    && sh "$tmp/install.sh" --user \
    || { rm -rf "$tmp"; return 1; }
  rm -rf "$tmp"
  # Starts the server at boot (rex.socket) and keeps it running when logged out (lingering). Safe to repeat.
  "$HOME/.local/bin/rex" server install
  "$HOME/.local/bin/rex" server status | head -n 1
}

start_services() {
  log "Downloading images and starting services (this takes a while)"
  sudo docker compose pull
  # Mosquitto won't start without its password file. Rewritten every run so a changed MQTT_PASSWORD applies.
  sudo docker compose run --rm --no-deps -e "MQTT_USER=$MQTT_USER" -e "MQTT_PASSWORD=$MQTT_PASSWORD" \
    --entrypoint sh mosquitto -c 'cd /mosquitto/data && rm -f passwd \
      && mosquitto_passwd -c -b passwd "$MQTT_USER" "$MQTT_PASSWORD" && chown mosquitto:mosquitto passwd && chmod 600 passwd'
  sudo docker compose up -d --remove-orphans
  # A Mosquitto that was already running reloads the password file on SIGHUP.
  sudo docker compose kill -s HUP mosquitto >/dev/null
  # git pull replaces the Caddyfile instead of editing it, so a running Caddy keeps seeing the old one.
  sudo docker compose up -d --force-recreate caddy
}

wait_for() {
  local name=$1 url=$2 i
  printf 'Waiting for %s' "$name"
  for ((i = 0; i < 120; i++)); do
    if curl -fs -o /dev/null "$url"; then echo " ready"; return 0; fi
    printf '.'
    sleep 5
  done
  echo
  warn "$name did not answer within 10 minutes."
  return 1
}

jf() {
  local auth='MediaBrowser Client="mattico-hub", Device="install.sh", DeviceId="mattico-hub-install", Version="1.0"'
  [[ -n ${TOKEN:-} ]] && auth+=", Token=\"$TOKEN\""
  curl -fsS -X "$1" "$JF$2" -H "Authorization: $auth" -H 'Content-Type: application/json' ${3:+-d "$3"}
}

jellyfin_setup() {
  local TOKEN="" lib name type path existing added=0 libs extra=()
  wait_for Jellyfin "$JF/System/Info/Public" || return 1
  if [[ $(curl -fs "$JF/System/Info/Public" | jq -r .StartupWizardCompleted) != true ]]; then
    jf POST /Startup/Configuration "$(jq -nc --arg c "$JELLYFIN_UI_CULTURE" --arg k "$JELLYFIN_METADATA_COUNTRY" \
      --arg l "$JELLYFIN_METADATA_LANGUAGE" '{UICulture:$c,MetadataCountryCode:$k,PreferredMetadataLanguage:$l}')" || return 1
    jf GET /Startup/User >/dev/null || return 1
    jf POST /Startup/User "$(jq -nc --arg n "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" '{Name:$n,Password:$p}')" || return 1
    jf POST /Startup/RemoteAccess '{"EnableRemoteAccess":false,"EnableAutomaticPortMapping":false}' || return 1
    jf POST /Startup/Complete || return 1
    echo "Jellyfin admin user created."
  fi

  TOKEN=$(jf POST /Users/AuthenticateByName \
    "$(jq -nc --arg n "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" '{Username:$n,Pw:$p}')" | jq -r .AccessToken) || return 1
  [[ -n $TOKEN && $TOKEN != null ]] || return 1

  # Libraries are added on every run when missing, so new ones reach servers that are already set up.
  existing=$(jf GET /Library/VirtualFolders | jq -r '.[].Name') || return 1
  libs=("Movies movies /media/movies" "Shows tvshows /media/series")
  IFS=, read -ra extra <<<"$JELLYFIN_EXTRA_LIBRARIES"
  for lib in "${extra[@]}"; do
    lib=${lib// /}
    [[ -z $lib ]] || libs+=("$lib homevideos /media/${lib,,}")
  done
  for lib in "${libs[@]}"; do
    read -r name type path <<<"$lib"
    grep -qxF "$name" <<<"$existing" && continue
    local q="name=$name&paths=$path&refreshLibrary=true"
    [[ $type != - ]] && q+="&collectionType=$type"
    jf POST "/Library/VirtualFolders?$q" '{"LibraryOptions":{}}' >/dev/null || return 1
    echo "Jellyfin library $name created."
    added=1
  done
  ((added)) || echo "Jellyfin is already set up."
}

immich_setup() {
  local creds
  wait_for Immich "$IM/server/ping" || return 1
  if [[ $(curl -fs "$IM/server/config" | jq -r .isInitialized) == true ]]; then
    echo "Immich is already set up."
    return 0
  fi
  creds=$(jq -nc --arg e "$ADMIN_EMAIL" --arg p "$ADMIN_PASSWORD" --arg n "$ADMIN_USER" '{email:$e,password:$p,name:$n}')
  curl -fsS -X POST "$IM/auth/admin-sign-up" -H 'Content-Type: application/json' -d "$creds" >/dev/null || return 1
  echo "Immich admin account created."
}

qb_login() {
  rm -f "$QB_JAR"
  curl -fsS -c "$QB_JAR" -H "Referer: $QB" --data-urlencode "username=$1" --data-urlencode "password=$2" \
    "$QB/api/v2/auth/login" >/dev/null && grep -q SID "$QB_JAR"
}

qb() { curl -fsS -b "$QB_JAR" -H "Referer: $QB" "$QB/api/v2/$1" "${@:2}"; }

qbittorrent_setup() {
  local QB_JAR tmp c prefs
  QB_JAR=$(mktemp)
  wait_for qBittorrent "$QB" || return 1
  if ! qb_login "$ADMIN_USER" "$ADMIN_PASSWORD"; then
    # First start: qBittorrent prints a one-time admin password to its log.
    tmp=$(sudo docker logs qbittorrent 2>&1 | grep -o 'session: [^ ]*' | tail -n1 | cut -d' ' -f2)
    [[ -n $tmp ]] && qb_login admin "$tmp" || return 1
  fi
  for c in movies series; do
    qb torrents/createCategory -d "category=$c" -d "savePath=/data/downloads/$c" >/dev/null 2>&1 || true
  done
  prefs=$(jq -nc --arg u "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" '{
    web_ui_username: $u, web_ui_password: $p,
    save_path: "/data/downloads/complete",
    temp_path_enabled: true, temp_path: "/data/downloads/incomplete",
    scan_dirs: {"/data/downloads/watch": 1}}')
  qb app/setPreferences --data-urlencode "json=$prefs" || return 1
  rm -f "$QB_JAR"
  echo "qBittorrent login, folders and categories set."
}

# arr <api-key> <method> <url> [json]
arr() { curl -fsS -X "$2" "$3" -H "X-Api-Key: $1" -H 'Content-Type: application/json' ${4:+-d "$4"}; }

arr_auth() {
  local key=$1 api=$2 cfg
  cfg=$(arr "$key" GET "$api/config/host") || return 1
  [[ $(jq -r .authenticationMethod <<<"$cfg") == forms ]] && return 0
  cfg=$(jq -c --arg u "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" \
    '.authenticationMethod = "forms" | .authenticationRequired = "enabled"
     | .username = $u | .password = $p | .passwordConfirmation = $p' <<<"$cfg")
  arr "$key" PUT "$api/config/host/$(jq -r .id <<<"$cfg")" "$cfg" >/dev/null
}

arr_root_folder() {
  local key=$1 api=$2 path=$3
  arr "$key" GET "$api/rootfolder" | jq -e --arg p "$path" 'any(.[]; (.path | rtrimstr("/")) == $p)' >/dev/null \
    && return 0
  arr "$key" POST "$api/rootfolder" "$(jq -nc --arg p "$path" '{path: $p}')" >/dev/null
}

# arr_add <api-key> <api> <kind> <implementation> <name> <field-values-json> [top-level-json]
# Starts from the app's own schema so every field not given keeps its default.
arr_add() {
  local key=$1 api=$2 kind=$3 impl=$4 name=$5 values=$6 top=${7:-'{}'} item
  arr "$key" GET "$api/$kind" | jq -e --arg n "$name" 'any(.[]; .name == $n)' >/dev/null && return 0
  item=$(arr "$key" GET "$api/$kind/schema" | jq -c --arg i "$impl" --arg n "$name" \
    --argjson v "$values" --argjson t "$top" '
    first(.[] | select(.implementation == $i))
    | .name = $n | .enable = true
    | .fields |= map(. as $f | if $v | has($f.name) then .value = $v[$f.name] else . end)
    | . + $t') || return 1
  [[ -n $item ]] || return 1
  arr "$key" POST "$api/$kind?forceSave=true" "$item" >/dev/null
}

arr_tag() {
  local key=$1 api=$2 label=$3 id
  id=$(arr "$key" GET "$api/tag" | jq -r --arg l "$label" 'first(.[] | select(.label == $l) | .id) // empty')
  [[ -n $id ]] || id=$(arr "$key" POST "$api/tag" "$(jq -nc --arg l "$label" '{label: $l}')" | jq -r .id)
  echo "$id"
}

arr_setup() {
  local qbv app port apikey tag
  wait_for Sonarr "$SONARR/ping" && wait_for Radarr "$RADARR/ping" && wait_for Prowlarr "$PROWLARR/ping" || return 1
  qbv=$(jq -nc --arg u "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" \
    '{host: "qbittorrent", port: 8080, username: $u, password: $p, tvCategory: "series", movieCategory: "movies"}')

  arr_auth "$SONARR_API_KEY" "$SONARR/api/v3" || return 1
  arr_root_folder "$SONARR_API_KEY" "$SONARR/api/v3" /data/media/series || return 1
  arr_add "$SONARR_API_KEY" "$SONARR/api/v3" downloadclient QBittorrent qBittorrent "$qbv" || return 1

  arr_auth "$RADARR_API_KEY" "$RADARR/api/v3" || return 1
  arr_root_folder "$RADARR_API_KEY" "$RADARR/api/v3" /data/media/movies || return 1
  arr_add "$RADARR_API_KEY" "$RADARR/api/v3" downloadclient QBittorrent qBittorrent "$qbv" || return 1

  arr_auth "$PROWLARR_API_KEY" "$PROWLARR/api/v1" || return 1
  for app in Sonarr:8989:$SONARR_API_KEY Radarr:7878:$RADARR_API_KEY; do
    IFS=: read -r app port apikey <<<"$app"
    arr_add "$PROWLARR_API_KEY" "$PROWLARR/api/v1" applications "$app" "$app" \
      "$(jq -nc --arg u "http://${app,,}:$port" --arg k "$apikey" \
        '{prowlarrUrl: "http://prowlarr:9696", baseUrl: $u, apiKey: $k}')" \
      '{"syncLevel":"fullSync"}' || return 1
  done
  tag=$(arr_tag "$PROWLARR_API_KEY" "$PROWLARR/api/v1" flaresolverr)
  [[ -n $tag ]] || return 1
  arr_add "$PROWLARR_API_KEY" "$PROWLARR/api/v1" indexerProxy FlareSolverr FlareSolverr \
    '{"host":"http://flaresolverr:8191/"}' "{\"tags\":[$tag]}" || return 1
  echo "Sonarr, Radarr and Prowlarr logins set and connected to qBittorrent."
}

# ha <method> <path> [json]
ha() { curl -fsS -X "$1" "$HA$2" -H "Authorization: Bearer $HA_TOKEN" -H 'Content-Type: application/json' ${3:+-d "$3"}; }

# ha_ws <type> [json]: one websocket command, run with Home Assistant's own Python (curl can't do websockets).
HA_WS_PY=$(cat <<'EOF'
import asyncio, json, sys
import aiohttp

async def main():
    async with aiohttp.ClientSession() as s, s.ws_connect("http://localhost:8123/api/websocket") as ws:
        await ws.receive_json()
        await ws.send_json({"type": "auth", "access_token": sys.stdin.read()})
        if (await ws.receive_json())["type"] != "auth_ok":
            sys.exit("websocket login failed")
        await ws.send_json({"id": 1, "type": sys.argv[1], **json.loads(sys.argv[2])})
        msg = await ws.receive_json()
        if not msg["success"]:
            sys.exit(msg["error"]["message"])
        print(json.dumps(msg["result"]))

asyncio.run(main())
EOF
)
ha_ws() {
  local args=${2:-'{}'}
  printf '%s' "$HA_TOKEN" | sudo docker exec -i homeassistant python3 -c "$HA_WS_PY" "$1" "$args"
}

# The onboarding API is gone (404) once onboarding is finished, which leaves HA_STEPS empty.
ha_step_done() { [[ -z $HA_STEPS ]] || jq -e --arg s "$1" 'any(.[]; .step == $s and .done)' <<<"$HA_STEPS" >/dev/null; }

homeassistant_setup() {
  local HA_TOKEN HA_STEPS code flow id cfg i client=$HA/ redirect="$HA/?auth_callback=1"
  wait_for "Home Assistant" "$HA/manifest.json" || return 1
  HA_STEPS=$(curl -fs "$HA/api/onboarding") || HA_STEPS=""
  if ! ha_step_done user; then
    code=$(curl -fsS -X POST "$HA/api/onboarding/users" -H 'Content-Type: application/json' \
      -d "$(jq -nc --arg c "$client" --arg n "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" --arg l "$HA_LANGUAGE" \
        '{client_id: $c, name: $n, username: $n, password: $p, language: $l}')" | jq -r .auth_code) || return 1
  else
    # Owner already exists: log in the way the browser does.
    flow=$(curl -fsS -X POST "$HA/auth/login_flow" -H 'Content-Type: application/json' \
      -d "$(jq -nc --arg c "$client" --arg r "$redirect" \
        '{client_id: $c, handler: ["homeassistant", null], redirect_uri: $r}')" | jq -r .flow_id) || return 1
    code=$(curl -fsS -X POST "$HA/auth/login_flow/$flow" -H 'Content-Type: application/json' \
      -d "$(jq -nc --arg c "$client" --arg n "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" \
        '{client_id: $c, username: $n, password: $p}')" | jq -r .result) || return 1
  fi
  HA_TOKEN=$(curl -fsS "$HA/auth/token" -d grant_type=authorization_code --data-urlencode "client_id=$client" \
    --data-urlencode "code=$code" | jq -r .access_token) || return 1
  [[ -n $HA_TOKEN && $HA_TOKEN != null ]] || return 1

  if ! ha_step_done core_config; then
    ha_ws config/core/update "$(jq -nc --arg t "$TZ" '{time_zone: $t}')" >/dev/null || return 1
    ha POST /api/onboarding/core_config >/dev/null || return 1
    # This step also adds Met, Google Translate and Radio Browser, which need the internet. Remove them again.
    sleep 5
    for id in $(ha GET /api/config/config_entries/entry \
      | jq -r '.[] | select(.domain == "google_translate" or .domain == "radio_browser" or .domain == "met") | .entry_id'); do
      ha DELETE "/api/config/config_entries/entry/$id" >/dev/null || return 1
    done
  fi
  # Finishing this step without opting in leaves analytics off.
  ha_step_done analytics || ha POST /api/onboarding/analytics >/dev/null || return 1
  ha_step_done integration || ha POST /api/onboarding/integration \
    "$(jq -nc --arg c "$client" --arg r "$redirect" '{client_id: $c, redirect_uri: $r}')" >/dev/null || return 1

  if ! ha GET "/api/config/config_entries/entry?domain=mqtt" | jq -e 'length > 0' >/dev/null; then
    flow=$(ha POST /api/config/config_entries/flow '{"handler":"mqtt"}' | jq -r .flow_id) || return 1
    ha POST "/api/config/config_entries/flow/$flow" "$(jq -nc --arg u "$MQTT_USER" --arg p "$MQTT_PASSWORD" '{
      broker: "mosquitto", port: 1883, username: $u, password: $p,
      other_settings: {set_client_cert: false, set_ca_cert: "off"}}')" \
      | jq -e '.type == "create_entry"' >/dev/null || return 1
  fi

  # Trust Caddy's X-Forwarded-For. Home Assistant tries a new HTTP config after a restart and only keeps it once confirmed.
  if ! ha_ws http/config | jq -e '.stable.use_x_forwarded_for == true' >/dev/null; then
    for ((i = 0; i < 60; i++)); do
      [[ $(ha GET /api/config | jq -r .state) == RUNNING ]] && break
      sleep 2
    done
    cfg=$(ha_ws http/config | jq -c '{config: (.stable | del(.created_at, .error, .error_message)
      | .use_x_forwarded_for = true | .trusted_proxies = ((.trusted_proxies // []) + ["172.16.0.0/12"] | unique))}') || return 1
    if [[ $(ha_ws http/config/configure "$cfg" | jq -r .restart) == true ]]; then
      # Wait for it to go down, then to come back.
      for ((i = 0; i < 30; i++)); do curl -fs -o /dev/null "$HA/manifest.json" || break; sleep 2; done
      wait_for "Home Assistant" "$HA/manifest.json" || return 1
    fi
    curl -fs -o /dev/null -H "Host: homeassistant.$DOMAIN" http://localhost/manifest.json || return 1
    ha_ws http/config/promote >/dev/null || return 1
  fi
  echo "Home Assistant owner created, connected to Mosquitto and set up behind Caddy."
}

# Adding a domain that is already listed is a no-op, so this runs every time.
pihole_setup() {
  wait_for Pi-hole "$PH/admin/login" || return 1
  sudo docker exec pihole pihole deny "${PIHOLE_FIRMWARE[@]}" --comment "LG webOS firmware updates" >/dev/null || return 1
  sudo docker exec pihole pihole deny "${PIHOLE_ADS[@]}" --comment "LG webOS ads/telemetry" >/dev/null || return 1
  sudo docker exec pihole pihole --regex "${PIHOLE_REGEX[@]}" --comment "LG TV ads" >/dev/null || return 1
  sudo docker exec pihole pihole reloaddns >/dev/null || return 1
  echo "Pi-hole blocks LG TV ads."
}

configure_apps() {
  log "Configuring Jellyfin"
  jellyfin_setup || warn "Automatic Jellyfin setup failed. Finish the wizard in the browser."
  log "Configuring Immich"
  immich_setup || warn "Automatic Immich setup failed. Create the admin in the browser."
  log "Configuring qBittorrent"
  qbittorrent_setup || warn "Automatic qBittorrent setup failed. Log in as 'admin' with the password from: docker logs qbittorrent"
  log "Configuring Sonarr, Radarr and Prowlarr"
  arr_setup || warn "Automatic Sonarr/Radarr/Prowlarr setup failed. Finish it in the browser (see README)."
  log "Configuring Home Assistant"
  homeassistant_setup || warn "Automatic Home Assistant setup failed. Finish onboarding and add MQTT in the browser (see README)."
  if is_on PIHOLE_BLOCK_LG_TV; then
    log "Configuring Pi-hole"
    pihole_setup || warn "Automatic Pi-hole setup failed. Add the LG domains from install.sh under Domains in the browser."
  fi
}

summary() {
  local ip
  ip=$(hostname -I | awk '{print $1}')
  log "Done"
  cat <<EOF

  Jellyfin        http://jellyfin.$DOMAIN      user:  $ADMIN_USER
  Seerr           http://seerr.$DOMAIN         sign in with your Jellyfin account
  qBittorrent     http://qbittorrent.$DOMAIN   user:  $ADMIN_USER
  Prowlarr        http://prowlarr.$DOMAIN      user:  $ADMIN_USER
  Sonarr          http://sonarr.$DOMAIN        user:  $ADMIN_USER
  Radarr          http://radarr.$DOMAIN        user:  $ADMIN_USER
  Immich          http://immich.$DOMAIN        email: $ADMIN_EMAIL
  Pi-hole         http://pihole.$DOMAIN        password only
  Home Assistant  http://homeassistant.$DOMAIN user:  $ADMIN_USER
  MQTT            $ip:1883              user:  $MQTT_USER (password: MQTT_PASSWORD in .env)

  The addresses http://$ip:<port> work too.

  Password for all of them: $ADMIN_PASSWORD
  (stored in $(pwd)/.env)

  Next: add torrent sites in Prowlarr and set up Seerr (see README).
  To block ads on every device, set your router's DNS server to $ip.

  Services start automatically on boot.
  Log out and back in to use 'docker' without sudo.
EOF
  if is_on ENABLE_TAILSCALE; then
    cat <<EOF

  From anywhere over Tailscale, the same apps at http://<app>.$TAILSCALE_DOMAIN
  (e.g. http://seerr.$TAILSCALE_DOMAIN).
  One-time, in https://login.tailscale.com/admin:
    - DNS: add nameserver $TAILSCALE_IP once per name below, each restricted to that name:
$(printf "        %s.$TAILSCALE_DOMAIN\n" "${APPS[@]}")
    - Machines: on $(hostname), disable key expiry
EOF
  fi
  if is_on INSTALL_ORCA && is_on ENABLE_TAILSCALE; then
    cat <<EOF

  Orca: the server listens on $TAILSCALE_IP:6768 (Tailscale only). To connect your laptop:
    - run: /opt/orca-server/bin/orca-ide pair --address $TAILSCALE_IP
    - in Orca on the laptop (Tailscale on): Settings > Remote Orca Servers > Add server, paste the link
    - on this server, install and log in to your agents (claude, codex...) as $USER
EOF
  fi
  if is_on INSTALL_REX; then
    cat <<EOF

  Rex: the server runs as $USER and starts at boot. To connect, on the laptop run:
    rex hosts add $(hostname) ssh://$USER@$(hostname)    (then: rex -S $(hostname) ls)
EOF
  fi
  [[ -f /var/run/reboot-required ]] && warn "System updates need a reboot: sudo reboot"
  return 0
}

preflight
prepare_env
install_packages
setup_laptop
is_on SHELL_EXTRAS && setup_shell
setup_storage
configure_docker
install_docker
setup_swap
create_dirs
setup_mdns
if is_on ENABLE_TAILSCALE; then
  setup_tailscale
else
  set_env TAILSCALE_IP ""
  set_env TAILSCALE_DNS_HOSTS ""
fi
if is_on INSTALL_ORCA; then
  if is_on ENABLE_TAILSCALE; then
    setup_orca || warn "Orca server setup failed. Re-run ./install.sh to retry."
  else
    warn "INSTALL_ORCA needs ENABLE_TAILSCALE=true (Orca listens on the Tailscale address). Skipping Orca."
  fi
fi
if is_on INSTALL_REX; then setup_rex || warn "Rex server setup failed. Re-run ./install.sh to retry."; fi
start_services
configure_apps
summary
