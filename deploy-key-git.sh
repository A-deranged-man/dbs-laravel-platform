#!/bin/bash
# deploy-key-git.sh - Run git with one of the platform's GitHub deploy keys
# (paths from the platform .env), the same way setup.sh and the deploy scripts
# do: no personal SSH config, agent or keys, GitHub's pinned host keys only.
#
# Usage, from anywhere:
#   ./deploy-key-git.sh check                            test both keys against GitHub
#   ./deploy-key-git.sh platform <git arguments>         e.g. platform fetch origin
#   ./deploy-key-git.sh site <git arguments>             e.g. site -C dylan-baker.software push origin main
#
# git arguments are passed through unchanged; -C <dir> is relative to the
# current directory. Never prints key paths or key material.
set -euo pipefail

DBS_PLATFORM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DBS_PUBLIC_LOG=0
# shellcheck source=lib/github-ssh.sh
source "$DBS_PLATFORM_DIR/lib/github-ssh.sh"

usage() {
  sed -n '6,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2
  exit 1
}

case "${1:-}" in
  check)
    dbs_require_key platform
    dbs_require_key site
    dbs_require_distinct_keys
    dbs_require_github_access platform
    echo "Platform deploy key: can read $DBS_GITHUB_OWNER/$DBS_PLATFORM_REPO."
    dbs_require_github_access site
    echo "Site deploy key: can read $DBS_GITHUB_OWNER/$DBS_SITE_REPO."
    ;;
  platform | site)
    role="$1"
    shift
    [ "$#" -gt 0 ] || usage
    dbs_require_key "$role"
    dbs_git "$role" "$@"
    ;;
  *)
    usage
    ;;
esac
