#! /bin/bash
# permissions.sh - Reset ownership and modes of the site checkout (production).
# Usage: sudo bash permissions.sh [owner]
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# Owner is the host user the PHP container runs as: CLI argument, then HOST_UID
# from the platform .env, then the user who invoked sudo.
OWNER="${1:-}"
if [ -z "$OWNER" ] && [ -f "$SCRIPT_DIR/.env" ]; then
  OWNER="$(sed -n 's/^HOST_UID=//p' "$SCRIPT_DIR/.env" | tail -n 1)"
fi
OWNER="${OWNER:-${SUDO_USER:-$(whoami)}}"
if [ "$OWNER" = "root" ] || [ "$OWNER" = "0" ]; then
  echo "ERROR: refusing to make root the owner of the site. Pass the deploy user: permissions.sh <user>" >&2
  exit 1
fi
# change to site directory
cd "$SCRIPT_DIR/dylan-baker.software" || exit
# the deploy user owns everything; group stays www-data
chown -R "$OWNER":www-data .
# make directories group-writable, set sticky bit
find . -path ./node_modules -prune -o -type d -exec chmod 2775 {} \;
# make files group-writable
find . -path ./node_modules -prune -o -type f -exec chmod 0664 {} \;
# the site .env holds application secrets: not world-readable
if [ -f .env ]; then
  chmod 0640 .env
fi
