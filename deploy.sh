#!/bin/bash
# deploy.sh - Deploy the platform repository (Docker configuration) on the server.
#
# Run by the GitHub Actions workflow through a restricted SSH key whose forced
# command is this script, or by hand:
#   bash deploy.sh [branch]        (default: main)
#
# Output can end up in a public workflow log, so local paths are redacted and
# keys are named by role only. !!Never add `set -x` here!!

PLATFORM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

main() {
  set -euo pipefail
  local branch="${1:-main}"

  if ! git check-ref-format --branch "$branch" >/dev/null 2>&1; then
    dbs_error "Invalid branch name."
    return 1
  fi

  cd "$PLATFORM_DIR"
  dbs_acquire_deploy_lock

  echo "=== Deploying the platform ($branch) ==="

  # The platform key pulls this repository; the site key is mounted into the
  # PHP container, so Compose needs it to recreate that container.
  dbs_require_key platform
  dbs_require_key site
  dbs_require_distinct_keys
  dbs_ensure_origin "$PLATFORM_DIR" platform set
  dbs_sync_checkout "$PLATFORM_DIR" "$branch" "platform"

  # The PHP container runs as the host user that owns the site checkout. If this isn't set, set it now.
  if ! grep -q '^HOST_UID=' .env 2>/dev/null; then
    if [ -s .env ] && [ -n "$(tail -c1 .env)" ]; then
      echo >> .env
    fi
    echo "HOST_UID=$(id -u)" >> .env
    echo "Recorded HOST_UID in .env."
  elif [ "$(sed -n 's/^HOST_UID=//p' .env | tail -n 1)" != "$(id -u)" ]; then
    dbs_warn "HOST_UID in .env is not the UID of the user running this deployment. File ownership in the site checkout may drift."
  fi

  # Rebuild images if platform-level Docker config has changed
  # (Dockerfile, entrypoint, compose.yml, nginx conf, php ini, etc.)
  echo "Rebuilding containers (if changed)..."
  docker compose build --quiet

  # Bring containers up (no-op if already running and unchanged)
  echo "Ensuring containers are running..."
  docker compose up -d --remove-orphans

  dbs_fix_permissions

  echo "=== Platform deployment complete ==="
}

if [ ! -r "$PLATFORM_DIR/lib/github-ssh.sh" ]; then
  echo "ERROR: lib/github-ssh.sh is missing from the platform checkout."
  exit 1
fi
DBS_PLATFORM_DIR="$PLATFORM_DIR"
DBS_PUBLIC_LOG=1
# shellcheck source=lib/github-ssh.sh
source "$PLATFORM_DIR/lib/github-ssh.sh"

main "$@" 2>&1 | dbs_redact
exit "${PIPESTATUS[0]}"
