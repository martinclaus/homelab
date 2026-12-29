#!/bin/bash

# Set up the ybox rootless Podman workloads.
#
# Run this script as the containers user after installing Fedora CoreOS.
# It creates persistent directories and Podman secrets, installs Traefik,
# Nextcloud, Redis, MariaDB, and Jellyfin Quadlet units, and starts
# the corresponding user services.
#
# Required environment variables:
#   FQDN                 Base domain for Nextcloud, for example ybox.example.com
#   ACME_EMAIL           Email address used for the Traefik ACME certificate
#   NC_DB_ROOT_PASSWORD  MariaDB root password
#   NC_DB_PASSWORD       Nextcloud MariaDB user password
#   NC_REDIS_PASSWORD    Redis password
#
# If FQDN, ACME_EMAIL, or password variables are omitted, setup.sh prompts
# for them. Pressing Enter at a password prompt creates a random Podman secret.
# Existing Podman secrets are preserved.

set -Eeuo pipefail

# Run this script as the unprivileged containers user.

if [[ $(id -u) -eq 0 ]]; then
  echo "Run setup.sh as the containers user, not root." >&2
  exit 1
fi

for command in podman systemctl envsubst; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "Required command not found: $command" >&2
    exit 1
  fi
done

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
FQDN=${FQDN:-}
ACME_EMAIL=${ACME_EMAIL:-}
NC_DB_ROOT_PASSWORD=${NC_DB_ROOT_PASSWORD:-}
NC_DB_PASSWORD=${NC_DB_PASSWORD:-}
NC_REDIS_PASSWORD=${NC_REDIS_PASSWORD:-}

if [[ -z "$FQDN" ]]; then
  read -r -p "Homelab FQDN (for example ybox.example.com): " FQDN
fi
if [[ -z "$ACME_EMAIL" ]]; then
  read -r -p "ACME account email: " ACME_EMAIL
fi
if [[ -z "$NC_DB_ROOT_PASSWORD" ]]; then
  read -r -s -p "MariaDB root password: " NC_DB_ROOT_PASSWORD
  echo
fi
if [[ -z "$NC_DB_PASSWORD" ]]; then
  read -r -s -p "Nextcloud MariaDB user password: " NC_DB_PASSWORD
  echo
fi
if [[ -z "$NC_REDIS_PASSWORD" ]]; then
  read -r -s -p "Redis password: " NC_REDIS_PASSWORD
  echo
fi

if [[ -z "$FQDN" || -z "$ACME_EMAIL" ]]; then
  echo "FQDN and ACME_EMAIL are required." >&2
  exit 1
fi

mkdir -p \
  "$HOME/apps/traefik/certs" \
  "$HOME/apps/nextcloud/html" \
  "$HOME/apps/nextcloud/data" \
  "$HOME/apps/nextcloud/db" \
  "$HOME/apps/nextcloud/redis" \
  "$HOME/apps/jellyfin/config" \
  "$HOME/apps/jellyfin/cache" \
  "$HOME/apps/jellyfin/media" \
  "$HOME/.config/containers/systemd"

create_secret() {
  local name=$1
  local value=${2:-}

  if podman secret exists "$name" >/dev/null 2>&1; then
    echo "Keeping existing Podman secret: $name"
    return
  fi

  if [[ -z "$value" ]]; then
    value=$(cat /proc/sys/kernel/random/uuid)
  fi

  printf '%s' "$value" | podman secret create "$name" -
  echo "Created Podman secret: $name"
}

create_secret nc_db_root_pw "${NC_DB_ROOT_PASSWORD:-}"
create_secret nc_db_pw "${NC_DB_PASSWORD:-}"
create_secret nc_redis_pw "${NC_REDIS_PASSWORD:-}"

FQDN="$FQDN" ACME_EMAIL="$ACME_EMAIL" \
  envsubst '${FQDN} ${ACME_EMAIL}' \
  < "$SCRIPT_DIR/apps/traefik/dynamic.yml" \
  > "$HOME/apps/traefik/dynamic.yml"
chmod 0644 "$HOME/apps/traefik/dynamic.yml"

FQDN="$FQDN" ACME_EMAIL="$ACME_EMAIL" \
  envsubst '${FQDN} ${ACME_EMAIL}' \
  < "$SCRIPT_DIR/apps/traefik/traefik.yml" \
  > "$HOME/apps/traefik/traefik.yml"
chmod 0644 "$HOME/apps/traefik/traefik.yml"

cp -f "$SCRIPT_DIR"/.config/containers/systemd/*.container "$HOME/.config/containers/systemd/"
cp -f "$SCRIPT_DIR"/.config/containers/systemd/*.network "$HOME/.config/containers/systemd/"
cp -f "$SCRIPT_DIR"/.config/containers/systemd/*.pod "$HOME/.config/containers/systemd/"

FQDN="$FQDN" envsubst '${FQDN}' \
  < "$SCRIPT_DIR/.config/containers/systemd/jellyfin.container" \
  > "$HOME/.config/containers/systemd/jellyfin.container"

systemctl --user daemon-reload
systemctl --user start nextcloud-pod.service
systemctl --user start nextcloud-db.service nextcloud-redis.service \
  nextcloud.service nextcloud-cron.service
systemctl --user start jellyfin.service traefik.service

echo "Setup complete."
echo "Nextcloud: https://$FQDN"
echo "Jellyfin: https://music.$FQDN"
