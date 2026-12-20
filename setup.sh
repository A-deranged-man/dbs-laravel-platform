#!/bin/bash
# setup.sh - First-time setup of the platform and the nested dylan-baker.software
# checkout. Safe to re-run: an existing checkout is reused, never deleted or reset.
#
# Usage: ./setup.sh [--dev|--prod]
# Run as the non-root user that will own and deploy the site (not with sudo).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR" || exit

DBS_PLATFORM_DIR="$SCRIPT_DIR"
DBS_PUBLIC_LOG=0
# shellcheck source=lib/github-ssh.sh
source "$SCRIPT_DIR/lib/github-ssh.sh"

SITE_DIR="$DBS_SITE_DIR"
SITE_BRANCH="main"

fail() {
  echo "" >&2
  dbs_error "$*"
  echo "" >&2
  exit 1
}

# Set KEY=VALUE in the platform .env (read by docker compose), replacing any existing value
set_env_var() {
  local key="$1" value="$2" env_file="$SCRIPT_DIR/.env"
  if [ ! -e "$env_file" ]; then
    (umask 027 && touch "$env_file")
  fi
  if grep -q "^${key}=" "$env_file"; then
    sed -i "s|^${key}=.*|${key}=${value}|" "$env_file"
  else
    if [ -s "$env_file" ] && [ -n "$(tail -c1 "$env_file")" ]; then
      echo >> "$env_file"
    fi
    echo "${key}=${value}" >> "$env_file"
  fi
}

# Check and install packages on host
check_and_install() {
  if ! command -v "$1" &> /dev/null; then
    echo "$1 not found. Installing..."
    case "$1" in
      docker )
        # Remove conflicting packages if any
        for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do sudo apt-get remove -y $pkg || true; done
        # Add Docker's official GPG key:
        sudo apt-get update
        sudo apt-get install -y ca-certificates curl
        sudo install -m 0755 -d /etc/apt/keyrings
        sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
        sudo chmod a+r /etc/apt/keyrings/docker.asc
        # Add the repository to Apt sources:
        echo \
          "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu \
          $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}") stable" | \
          sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
        sudo apt-get update
        # Install the Docker packages
        sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
        ;;
      *)
        echo "Unknown package: $1"
        ;;
    esac
  else
    echo "$1 is already installed."
  fi
}

# --- Who runs this ----------------------------------------------------------
# The PHP container runs as the same UID as this user, so files written by
# PHP-FPM, Composer, Artisan and Statamic's git commits stay owned by the user
# that deploys the site.
if [ "$(id -u)" -eq 0 ]; then
  fail "Run setup.sh as the non-root user that will own and deploy the site, without sudo. It asks for sudo itself when needed."
fi
CURRENT_USER="$(whoami)"
HOST_UID="$(id -u)"

for tool in git ssh ssh-keygen flock; do
  command -v "$tool" >/dev/null 2>&1 || fail "'$tool' is required but not installed."
done

# --- Development or production -----------------------------------------------
case "${1:-}" in
  --dev) dev_choice=y ;;
  --prod) dev_choice=n ;;
  "") read -r -p "Is this a development setup? (y/N): " dev_choice ;;
  *) fail "Unknown option '$1'. Usage: ./setup.sh [--dev|--prod]" ;;
esac
if [[ "$dev_choice" =~ ^[Yy]$ ]]; then
  IS_DEV=true
  ORIGIN_MODE="verify"
else
  IS_DEV=false
  ORIGIN_MODE="set"
fi

# --- GitHub deploy keys (checked before anything on the host is changed) ------
# The keys live in a private directory outside this checkout; their paths are
# machine-specific, so they are kept in the platform .env (ignored by Git),
# never in the repository. Ask for any that are not set yet.
ask_key_path() {
  local role="$1" name value
  name="$(dbs_key_env_name "$role")"
  if [ -n "$(dbs_env_value "$name")" ]; then
    return 0
  fi
  if [ ! -t 0 ]; then
    fail "$name is not set in .env. Add $name=<absolute path to the $role deploy key, outside this checkout> and re-run setup."
  fi
  while true; do
    read -r -p "Absolute path to the $role deploy key (in a private directory outside this checkout): " value
    if [[ "$value" =~ $DBS_PATH_PATTERN ]]; then
      break
    fi
    echo "Use letters, digits and . _ / @ + , = - only (no spaces, quotes, ~ or \$)." >&2
  done
  set_env_var "$name" "$value"
  echo "Saved $name in .env."
}

echo "Checking the GitHub deploy keys..."
ask_key_path platform
ask_key_path site
dbs_require_key platform || fail "Platform deploy key check failed (see above)."
dbs_require_key site || fail "Site deploy key check failed (see above)."
dbs_require_distinct_keys || fail "Deploy key check failed (see above)."
if git -C "$SCRIPT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  # .env holds the key paths (and Compose settings): it must never be committed.
  if ! git -C "$SCRIPT_DIR" check-ignore -q .env; then
    fail ".env is not ignored by Git. Restore the platform .gitignore before continuing."
  fi
  if [ -n "$(git -C "$SCRIPT_DIR" ls-files -- .env)" ]; then
    fail ".env is tracked by Git. Remove it from the index (git rm --cached) before continuing."
  fi
fi
dbs_require_github_access platform || fail "The platform deploy key cannot read $DBS_GITHUB_OWNER/$DBS_PLATFORM_REPO."
dbs_require_github_access site || fail "The site deploy key cannot read $DBS_GITHUB_OWNER/$DBS_SITE_REPO."
echo "Both deploy keys authenticate with GitHub."

if git -C "$SCRIPT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  dbs_ensure_origin "$SCRIPT_DIR" platform "$ORIGIN_MODE" || fail "Platform origin remote check failed."
fi

# --- Host dependencies ---------------------------------------------------------
check_and_install docker

set_env_var INSTALL_XDEBUG "$IS_DEV"

# Detect Windows host IP for xDebug (WSL2 only)
if grep -qi microsoft /proc/version 2>/dev/null; then
  WINDOWS_HOST_IP=$(ip route show default | awk '{print $3}')
  set_env_var DOCKER_HOST_IP "$WINDOWS_HOST_IP"
  echo "WSL2 detected. Set DOCKER_HOST_IP=$WINDOWS_HOST_IP in .env for xDebug connectivity."
fi

# Docker network setup
if ! docker network inspect reverse-proxy-network >/dev/null 2>&1; then
  docker network create reverse-proxy-network
else
  echo "Docker network 'reverse-proxy-network' already exists."
fi

# 'www-data' group setup on host
if getent group www-data > /dev/null; then
  echo "Group 'www-data' already exists."
else
  if group_info=$(getent group 33); then
    EXISTING_GROUP_NAME=${group_info%%:*}
    echo "GID 33 is already in use by group '$EXISTING_GROUP_NAME'."
  else
    echo "Creating group 'www-data' with GID 33."
    sudo groupadd -g 33 www-data
  fi
fi

# Add current user to www-data group on host
sudo usermod -aG www-data "$CURRENT_USER"

set_env_var HOST_UID "$HOST_UID"
echo "PHP container will run as '$CURRENT_USER' (UID $HOST_UID)."

# --- Site checkout -------------------------------------------------------------
clone_site() {
  echo "Cloning $DBS_SITE_REPO from GitHub with the site deploy key..."
  dbs_git site clone --branch "$SITE_BRANCH" "$DBS_SITE_REMOTE_URL" "$SITE_DIR"
}

if [ -e "$SITE_DIR" ] && [ ! -d "$SITE_DIR" ]; then
  fail "$DBS_SITE_REPO exists but is not a directory."
elif [ -d "$SITE_DIR" ] && [ -e "$SITE_DIR/.git" ]; then
  # Its own repository (not just a folder inside the platform repository).
  if [ "$(git -C "$SITE_DIR" rev-parse --show-toplevel 2>/dev/null)" != "$SITE_DIR" ]; then
    fail "$DBS_SITE_REPO/.git exists but is not a valid repository. Repair or move it; nothing was changed."
  fi
  echo "$DBS_SITE_REPO is already present; it is reused as it is (not pulled or reset)."
  dbs_ensure_origin "$SITE_DIR" site "$ORIGIN_MODE" || fail "Site origin remote check failed."
elif [ -d "$SITE_DIR" ] && [ -n "$(ls -A "$SITE_DIR")" ]; then
  fail "$DBS_SITE_REPO exists but is not a git repository. Move it aside and re-run setup; nothing was changed."
else
  if [ -d "$SITE_DIR" ]; then
    rmdir "$SITE_DIR"
  fi
  clone_site || fail "Cloning $DBS_SITE_REPO failed."
fi

# The PHP container can only write to the checkout as its owner
sudo chown -R "$HOST_UID":www-data "$SITE_DIR"

# Site environment file: created from the example once, never overwritten
if [ ! -f "$SITE_DIR/.env" ]; then
  if [ -f "$SITE_DIR/.env.example" ]; then
    cp "$SITE_DIR/.env.example" "$SITE_DIR/.env"
    chmod 0640 "$SITE_DIR/.env"
    if [ "$IS_DEV" = false ]; then
      # .env.example has development defaults; a production server must never
      # show debug pages (stack traces, environment details).
      sed -i -E 's/^APP_ENV=.*/APP_ENV=production/; s/^APP_DEBUG=.*/APP_DEBUG=false/; s/^LOG_LEVEL=.*/LOG_LEVEL=warning/; s/^DEBUGBAR_ENABLED=.*/DEBUGBAR_ENABLED=false/' "$SITE_DIR/.env"
      echo "Created $DBS_SITE_REPO/.env from .env.example with production settings (APP_ENV=production, APP_DEBUG=false). Review it before going live."
    else
      echo "Created $DBS_SITE_REPO/.env from .env.example. Review it before going live."
    fi
  else
    fail "$DBS_SITE_REPO has no .env and no .env.example to create it from."
  fi
fi

# --- Containers and application -----------------------------------------------
docker compose up -d --build

if [ "$IS_DEV" = true ]; then
  docker compose exec -T php composer install --no-interaction
else
  docker compose exec -T php composer install --no-dev --prefer-dist --no-interaction --optimize-autoloader
fi

if grep -qE '^APP_KEY=\s*$' "$SITE_DIR/.env"; then
  echo "Generating the application key..."
  docker compose exec -T php php artisan key:generate --force --no-interaction
fi

# Trust all proxies (idempotent — safe to run again)
cp "$SCRIPT_DIR/config/php/configure-trusted-proxies.php" "$SITE_DIR/"
docker compose exec -T php php /var/www/html/configure-trusted-proxies.php
rm "$SITE_DIR/configure-trusted-proxies.php"

# Install npm packages inside the node container
if [ "$IS_DEV" = true ]; then
  docker compose exec -T node npm install
else
  docker compose exec -T node npm ci
  docker compose exec -T node npm run build
fi

# Fix permissions using the appropriate script
if [ "$IS_DEV" = true ]; then
  sudo bash "$SCRIPT_DIR/development-permissions.sh" "$CURRENT_USER"
else
  sudo bash "$SCRIPT_DIR/permissions.sh"
fi

# Setup complete message
echo ""
echo "Setup complete! Please restart your terminal or log out and back in for group changes to take effect."
echo ""
echo "Next steps:"
echo "  - Review $DBS_SITE_REPO/.env (APP_URL, VITE_HMR_HOST, mail settings, Statamic licence)."
if [ "$IS_DEV" = false ]; then
  echo "  - To let Statamic commit and push Control Panel changes, set in $DBS_SITE_REPO/.env:"
  echo "      STATAMIC_PRO_ENABLED=true  STATAMIC_GIT_ENABLED=true  STATAMIC_GIT_PUSH=true"
  echo "    then run: docker compose exec php php artisan config:cache"
fi
echo ""
echo "Usage:"
echo "  Vite dev server:  docker compose exec node npm run dev"
echo "  Vite build:       docker compose exec node npm run build"
