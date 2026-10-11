#!/usr/bin/env bash
# Installs and configures mattico-hub on Debian (x86_64), e.g. an old MacBook Pro. Safe to re-run.
set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")"

STORAGE=/mnt/storage
SWAP_MB=2048
JF=http://localhost:8096
IM=http://localhost:2283/api

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m!!  %s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mxx  %s\033[0m\n' "$*" >&2; exit 1; }
ask()  { local a; read -r -p "$1 " a </dev/tty; printf '%s' "$a"; }

preflight() {
  [[ $EUID -ne 0 ]] || die "Run as your normal user, not with sudo. The script asks for sudo when needed."
  [[ $(uname -m) == x86_64 ]] || die "An x86_64 system is required (found $(uname -m))."
  grep -q '^ID=debian' /etc/os-release || warn "This script is tested on Debian only."
  [[ -d /dev/dri ]] || die "/dev/dri not found: no GPU driver loaded, Jellyfin needs it for hardware transcoding."
  [[ -f docker-compose.yml && -f .env.example ]] || die "Run this from inside the mattico-hub repository."
  sudo -v
}

install_packages() {
  log "Updating the system"
  sudo apt-get update
  sudo DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y
  # mbpfan: proper fan control for MacBooks (the default curve lets the CPU run very hot).
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y curl jq openssl mbpfan
  sudo systemctl enable --now mbpfan
}

setup_laptop() {
  log "Configuring the laptop to run as a server"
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

set_env() { sed -i "s|^$1=.*|$1=$2|" .env; }

setup_env() {
  log "Preparing .env"
  if [[ -f .env ]]; then
    echo ".env already exists, keeping it."
  else
    cp .env.example .env
    chmod 600 .env
    set_env PUID "$(id -u)"
    set_env PGID "$(id -g)"
    set_env TZ "$(timedatectl show -p Timezone --value 2>/dev/null || echo Etc/UTC)"
    set_env ADMIN_USER "$USER"
    set_env ADMIN_PASSWORD "$(openssl rand -hex 8)"
    set_env IMMICH_DB_PASSWORD "$(openssl rand -hex 16)"
    echo "Created .env with generated passwords."
  fi
  grep -q '^RENDER_GID=' .env || echo 'RENDER_GID=' >>.env
  set_env RENDER_GID "$(getent group render | cut -d: -f3)"
  set -a; source .env; set +a

  mkdir -p "$CONFIG_DIR"/{jellyfin/config,jellyfin/cache,transmission,immich/model-cache} \
           "$MEDIA_DIR"/{movies,series,music} \
           "$DOWNLOADS_DIR"/{complete,incomplete,watch} \
           "$IMMICH_UPLOAD_DIR" "$IMMICH_DB_DIR"
}

start_services() {
  log "Downloading images and starting services (this takes a while)"
  sudo docker compose pull
  sudo docker compose up -d --remove-orphans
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
  local TOKEN="" lib name type path
  wait_for Jellyfin "$JF/System/Info/Public" || return 1
  if [[ $(curl -fs "$JF/System/Info/Public" | jq -r .StartupWizardCompleted) == true ]]; then
    echo "Jellyfin is already set up."
    return 0
  fi
  jf POST /Startup/Configuration '{"UICulture":"en-US","MetadataCountryCode":"US","PreferredMetadataLanguage":"en"}' || return 1
  jf GET /Startup/User >/dev/null || return 1
  jf POST /Startup/User "$(jq -nc --arg n "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" '{Name:$n,Password:$p}')" || return 1
  jf POST /Startup/RemoteAccess '{"EnableRemoteAccess":false,"EnableAutomaticPortMapping":false}' || return 1
  jf POST /Startup/Complete || return 1

  TOKEN=$(jf POST /Users/AuthenticateByName \
    "$(jq -nc --arg n "$ADMIN_USER" --arg p "$ADMIN_PASSWORD" '{Username:$n,Pw:$p}')" | jq -r .AccessToken) || return 1
  [[ -n $TOKEN && $TOKEN != null ]] || return 1

  for lib in "Movies movies /media/movies" "Shows tvshows /media/series" "Music music /media/music" "Downloads - /downloads"; do
    read -r name type path <<<"$lib"
    local q="name=$name&paths=$path&refreshLibrary=true"
    [[ $type != - ]] && q+="&collectionType=$type"
    jf POST "/Library/VirtualFolders?$q" '{"LibraryOptions":{}}' >/dev/null || return 1
  done
  echo "Jellyfin admin user and libraries created."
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

configure_apps() {
  log "Configuring Jellyfin"
  jellyfin_setup || warn "Automatic Jellyfin setup failed. Finish the wizard in the browser."
  log "Configuring Immich"
  immich_setup || warn "Automatic Immich setup failed. Create the admin in the browser."
}

summary() {
  local ip
  ip=$(hostname -I | awk '{print $1}')
  log "Done"
  cat <<EOF

  Jellyfin      http://$ip:8096   user:  $ADMIN_USER
  Transmission  http://$ip:9091   user:  $ADMIN_USER
  Immich        http://$ip:2283   email: $ADMIN_EMAIL

  Password for all three: $ADMIN_PASSWORD
  (stored in $(pwd)/.env)

  Services start automatically on boot.
  Log out and back in to use 'docker' without sudo.
EOF
  [[ -f /var/run/reboot-required ]] && warn "System updates need a reboot: sudo reboot"
  return 0
}

preflight
install_packages
setup_laptop
setup_storage
configure_docker
install_docker
setup_swap
setup_env
start_services
configure_apps
summary
