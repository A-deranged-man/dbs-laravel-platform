# shellcheck shell=bash
# lib/github-ssh.sh - GitHub SSH access and checkout synchronisation shared by
# setup.sh, deploy.sh and dylan-baker.software/deploy.sh.
#
# Source this file after setting DBS_PLATFORM_DIR to the platform checkout.
# Set DBS_PUBLIC_LOG=1 when the output may end up in a public CI log: messages
# then name keys by role only, never by path.
#
# Two repository-scoped GitHub deploy keys are used, one per repository. They
# live outside the checkout, in a directory of the operator's choosing, and
# their paths are read from the platform .env (ignored by Git), which Docker
# Compose reads as well:
#   GITHUB_PLATFORM_KEY_PATH  platform repository (read-only)
#   GITHUB_SITE_KEY_PATH      dylan-baker.software (write: Statamic pushes content)
# Nothing about the keys is written to disk: every git call gets its SSH
# settings and its one key on the ssh command line (dbs_ssh_command). Remote
# URLs use a per-repository host alias (github-dbs-platform, github-dbs-site)
# that SSH maps to github.com.

: "${DBS_PLATFORM_DIR:?DBS_PLATFORM_DIR must be set before sourcing lib/github-ssh.sh}"
DBS_PUBLIC_LOG="${DBS_PUBLIC_LOG:-0}"

DBS_GITHUB_OWNER="A-deranged-man"
DBS_PLATFORM_REPO="dbs-laravel-platform"
DBS_SITE_REPO="dylan-baker.software"

# The site container's entrypoint (docker-php-entrypoint.sh) uses the same site alias.
DBS_PLATFORM_SSH_HOST="github-dbs-platform"
DBS_SITE_SSH_HOST="github-dbs-site"
DBS_PLATFORM_REMOTE_URL="git@${DBS_PLATFORM_SSH_HOST}:${DBS_GITHUB_OWNER}/${DBS_PLATFORM_REPO}.git"
DBS_SITE_REMOTE_URL="git@${DBS_SITE_SSH_HOST}:${DBS_GITHUB_OWNER}/${DBS_SITE_REPO}.git"

DBS_SITE_DIR="$DBS_PLATFORM_DIR/$DBS_SITE_REPO"
DBS_ENV_FILE="$DBS_PLATFORM_DIR/.env"
DBS_KNOWN_HOSTS="$DBS_PLATFORM_DIR/config/ssh/github_known_hosts"

# Characters allowed in a key path: anything else (spaces, quotes, ~, $, \)
# could be misread by the ssh command line, by Docker Compose's .env parser or by sed.
DBS_PATH_PATTERN='^[A-Za-z0-9._/@+,=-]+$'

dbs_error() {
  echo "ERROR: $*" >&2
}

dbs_warn() {
  echo "WARNING: $*" >&2
}

# Print the value of NAME from the platform .env (the last assignment wins, as
# in Docker Compose), without surrounding quotes. Prints nothing when it is not
# set. The file is parsed, never sourced or executed.
dbs_env_value() {
  local name="$1" line value
  [ -r "$DBS_ENV_FILE" ] || return 0
  line="$(grep -E "^[[:space:]]*${name}[[:space:]]*=" "$DBS_ENV_FILE" | tail -n 1)" || true
  [ -n "$line" ] || return 0
  value="${line#*=}"
  value="${value%$'\r'}"
  value="${value#"${value%%[![:space:]]*}"}"
  value="${value%"${value##*[![:space:]]}"}"
  if [[ "$value" =~ ^\"(.*)\"$ ]] || [[ "$value" =~ ^\'(.*)\'$ ]]; then
    value="${BASH_REMATCH[1]}"
  fi
  printf '%s' "$value"
}

# Name of the .env setting that holds a key's path.
dbs_key_env_name() {
  case "$1" in
    platform) echo "GITHUB_PLATFORM_KEY_PATH" ;;
    site) echo "GITHUB_SITE_KEY_PATH" ;;
    *) return 1 ;;
  esac
}

# Human description of a key. Never contains the key's path, so it is safe in
# any log; outside public logs it names the .env setting to look at.
dbs_key_label() {
  local label name
  case "$1" in
    platform) label="platform deploy key" ;;
    site) label="site deploy key" ;;
    *) return 1 ;;
  esac
  name="$(dbs_key_env_name "$1")"
  if [ "$DBS_PUBLIC_LOG" = "1" ]; then
    echo "$label"
  else
    echo "$label ($name in .env)"
  fi
}

# Print the absolute path of a key, as configured in the platform .env. On a
# missing or unusable setting, print an error (naming the setting, never its
# value) and return 1.
dbs_key_path() {
  local role="$1" name value path label
  name="$(dbs_key_env_name "$role")" || return 1
  label="$(dbs_key_label "$role")"
  value="$(dbs_env_value "$name")"
  if [ -z "$value" ]; then
    dbs_error "$name is not set in the platform .env. Set it to the path of the $label: absolute, or relative to the platform directory."
    return 1
  fi
  if ! [[ "$value" =~ $DBS_PATH_PATTERN ]]; then
    dbs_error "$name in the platform .env may only contain letters, digits and . _ / @ + , = - (no spaces, quotes, ~ or \$). Use an absolute path or one relative to the platform directory."
    return 1
  fi
  case "$value" in
    /*) path="$value" ;;
    *) path="$DBS_PLATFORM_DIR/$value" ;;
  esac
  path="$(realpath -m -- "$path")"
  if ! [[ "$path" =~ $DBS_PATH_PATTERN ]]; then
    dbs_error "$name resolves to a path with spaces or special characters, which the scripts cannot pass to ssh safely. Move the key."
    return 1
  fi
  printf '%s\n' "$path"
}

# Fail when a key sits inside the platform checkout (which includes the site
# checkout, bind-mounted into the web containers): keys belong in a directory
# outside it, where no Git command, permissions script or container can reach.
dbs_require_safe_key_location() {
  local role="$1" key label platform_real
  key="$(dbs_key_path "$role")" || return 1
  label="$(dbs_key_label "$role")"
  platform_real="$(realpath -m -- "$DBS_PLATFORM_DIR")"
  case "$key/" in
    "$platform_real"/*)
      dbs_error "The $label is inside the platform checkout. Move it to a private directory outside the checkout (mode 700) and update the path in .env."
      return 1
      ;;
  esac
}

# Fail unless the key exists outside the checkout, belongs to the current user,
# is readable by nobody else and is an unencrypted OpenSSH private key. The key
# is only handed to ssh-keygen; its contents are never printed.
dbs_require_key() {
  local role="$1" key label mode owner
  key="$(dbs_key_path "$role")" || return 1
  label="$(dbs_key_label "$role")"
  dbs_require_safe_key_location "$role" || return 1

  if [ ! -e "$key" ]; then
    dbs_error "The $label is missing."
    return 1
  fi
  if [ ! -f "$key" ] || [ ! -r "$key" ]; then
    dbs_error "The $label is not a readable file for the current user."
    return 1
  fi
  owner="$(stat -L -c %u "$key")"
  if [ "$owner" != "$(id -u)" ]; then
    dbs_error "The $label must be owned by the user running this script (it belongs to another UID)."
    return 1
  fi
  mode="$(stat -L -c %a "$key")"
  if (( 8#$mode & 8#077 )); then
    dbs_error "The $label has unsafe permissions ($mode). Restrict it with: chmod 600 <key>"
    return 1
  fi
  if ! ssh-keygen -y -P "" -f "$key" >/dev/null 2>&1; then
    dbs_error "The $label is not a valid unencrypted OpenSSH private key."
    return 1
  fi
}

# GitHub refuses to register one deploy key on two repositories, so the two
# files must hold different keys.
dbs_require_distinct_keys() {
  local platform_key site_key platform_pub site_pub
  platform_key="$(dbs_key_path platform)" || return 1
  site_key="$(dbs_key_path site)" || return 1
  platform_pub="$(ssh-keygen -y -P "" -f "$platform_key" 2>/dev/null | awk '{print $1, $2}')"
  site_pub="$(ssh-keygen -y -P "" -f "$site_key" 2>/dev/null | awk '{print $1, $2}')"
  if [ -z "$platform_pub" ] || [ -z "$site_pub" ]; then
    dbs_error "Could not read the public half of the deploy keys."
    return 1
  fi
  if [ "$platform_pub" = "$site_pub" ]; then
    dbs_error "The platform and site deploy keys are the same key. Generate a separate key pair for each repository."
    return 1
  fi
}

# Print the ssh command for one key. -F /dev/null ignores every SSH config
# file (personal and system), so only these settings apply: whatever host alias
# a remote URL names, ssh connects to github.com, verifies GitHub against the
# pinned host keys, and offers this one key and nothing else (no agent, no
# default keys, no passwords, no prompts). Key and known-hosts paths are
# restricted to shell-safe characters, so the command needs no quoting.
dbs_ssh_command() {
  local role="$1" key
  key="$(dbs_key_path "$role")" || return 1
  if [ ! -r "$DBS_KNOWN_HOSTS" ]; then
    dbs_error "The pinned GitHub host keys (config/ssh/github_known_hosts) are missing."
    return 1
  fi
  if ! [[ "$DBS_KNOWN_HOSTS" =~ $DBS_PATH_PATTERN ]]; then
    dbs_error "The platform directory path contains spaces or special characters, which the scripts cannot pass to ssh safely. Move the checkout."
    return 1
  fi
  printf '%s' "ssh -F /dev/null -i $key" \
    " -o HostName=github.com -o User=git -o HostKeyAlias=github.com" \
    " -o UserKnownHostsFile=$DBS_KNOWN_HOSTS -o GlobalKnownHostsFile=/dev/null" \
    " -o StrictHostKeyChecking=yes -o UpdateHostKeys=no -o CheckHostIP=no" \
    " -o IdentitiesOnly=yes -o IdentityAgent=none -o ForwardAgent=no -o ForwardX11=no -o ClearAllForwardings=yes" \
    " -o BatchMode=yes -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o PreferredAuthentications=publickey" \
    " -o ControlMaster=no -o ControlPath=none -o ConnectTimeout=20 -o LogLevel=ERROR"
  printf '\n'
}

# git with one deploy key and no interactive prompts: dbs_git <platform|site> <git args>
dbs_git() {
  local role="$1" ssh_command
  shift
  ssh_command="$(dbs_ssh_command "$role")" || return 1
  GIT_SSH_COMMAND="$ssh_command" GIT_TERMINAL_PROMPT=0 git "$@"
}

# Check that a key can read its repository. ssh's own error output is
# discarded because it can contain local paths.
dbs_require_github_access() {
  local role="$1" url repo label
  case "$role" in
    platform) url="$DBS_PLATFORM_REMOTE_URL" repo="$DBS_PLATFORM_REPO" ;;
    site) url="$DBS_SITE_REMOTE_URL" repo="$DBS_SITE_REPO" ;;
    *) return 1 ;;
  esac
  label="$(dbs_key_label "$role")"
  if ! dbs_git "$role" ls-remote --heads "$url" >/dev/null 2>&1; then
    dbs_error "GitHub rejected the $label, or github.com could not be reached."
    dbs_error "Check that its public key is a deploy key on $DBS_GITHUB_OWNER/$repo and that outbound SSH (port 22) to github.com is allowed."
    return 1
  fi
}

# True when a URL points at github.com/<owner>/<repo> (HTTPS, SSH or one of the
# aliases above), whatever its exact form.
dbs_url_is_repo() {
  local url="$1" repo="$2" path
  case "$url" in
    https://github.com/*) path="${url#https://github.com/}" ;;
    ssh://git@github.com/*) path="${url#ssh://git@github.com/}" ;;
    git@github.com:*) path="${url#git@github.com:}" ;;
    "git@$DBS_PLATFORM_SSH_HOST:"*) path="${url#git@"$DBS_PLATFORM_SSH_HOST":}" ;;
    "git@$DBS_SITE_SSH_HOST:"*) path="${url#git@"$DBS_SITE_SSH_HOST":}" ;;
    *) return 1 ;;
  esac
  path="${path%/}"
  path="${path%.git}"
  [ "${path,,}" = "${DBS_GITHUB_OWNER,,}/${repo,,}" ]
}

# Make sure the checkout's origin points at the expected repository.
#   mode "set":    switch origin to the key-specific alias URL (servers).
#   mode "verify": leave an existing origin alone if it is the right repository
#                  (development machines keep their own credentials).
# An origin that points anywhere else is an error; nothing is changed then.
dbs_ensure_origin() {
  local dir="$1" role="$2" mode="$3" expected repo current
  case "$role" in
    platform) expected="$DBS_PLATFORM_REMOTE_URL" repo="$DBS_PLATFORM_REPO" ;;
    site) expected="$DBS_SITE_REMOTE_URL" repo="$DBS_SITE_REPO" ;;
    *) return 1 ;;
  esac

  if ! current="$(git -C "$dir" remote get-url origin 2>/dev/null)"; then
    git -C "$dir" remote add origin "$expected"
    echo "Added origin remote for $repo."
    return 0
  fi
  if [ "$current" = "$expected" ]; then
    return 0
  fi
  if ! dbs_url_is_repo "$current" "$repo"; then
    dbs_error "The $repo checkout's origin remote points at a different repository. Fix it by hand; nothing was changed."
    return 1
  fi
  if [ "$mode" = "set" ]; then
    git -C "$dir" remote set-url origin "$expected"
    echo "Pointed the $repo origin remote at its deploy-key alias."
  else
    echo "Keeping the existing origin remote of $repo (development mode)."
  fi
}

# Bring a checkout up to date with origin/<branch> without ever discarding
# local work:
#   - behind only:   fast-forward.
#   - ahead only:    keep the local commits (for the site, Statamic commits that
#                    have not been pushed yet) and carry on.
#   - diverged:      stop; a person decides how to reconcile.
#   - a fast-forward that would overwrite uncommitted changes stops as well.
# Usage: dbs_sync_checkout <dir> <branch> <platform|site>
dbs_sync_checkout() {
  local dir="$1" branch="$2" role="$3" label="$3" current git_dir counts ahead behind merge_output

  git_dir="$(git -C "$dir" rev-parse --absolute-git-dir)"
  if [ -e "$git_dir/MERGE_HEAD" ] || [ -d "$git_dir/rebase-merge" ] || [ -d "$git_dir/rebase-apply" ]; then
    dbs_error "The $label checkout has a merge or rebase in progress. Finish or abort it on the server first."
    return 1
  fi
  if ! current="$(git -C "$dir" symbolic-ref --short -q HEAD)"; then
    dbs_error "The $label checkout is not on a branch (detached HEAD). Check out '$branch' on the server first."
    return 1
  fi
  if [ "$current" != "$branch" ]; then
    dbs_error "The $label checkout is on branch '$current', not '$branch'. Branches are never switched automatically."
    return 1
  fi

  echo "Fetching $label ($branch) from GitHub..."
  if ! dbs_git "$role" -C "$dir" fetch --quiet --no-tags origin "+refs/heads/$branch:refs/remotes/origin/$branch" >/dev/null 2>&1; then
    dbs_error "Could not fetch the $label from GitHub. Check its deploy key and the server's access to github.com."
    return 1
  fi

  counts="$(git -C "$dir" rev-list --left-right --count "HEAD...refs/remotes/origin/$branch")"
  ahead="${counts%%[[:space:]]*}"
  behind="${counts##*[[:space:]]}"

  if [ "$ahead" -eq 0 ] && [ "$behind" -eq 0 ]; then
    echo "The $label is already up to date."
  elif [ "$ahead" -eq 0 ]; then
    echo "Fast-forwarding the $label by $behind commit(s)..."
    if ! merge_output="$(git -C "$dir" merge --ff-only --quiet "refs/remotes/origin/$branch" 2>&1)"; then
      dbs_error "The $label could not be fast-forwarded. Usually uncommitted changes on the server touch the same files:"
      echo "$merge_output" >&2
      echo "" >&2
      echo "Nothing was discarded. Commit (and push) or move those changes on the server, then deploy again." >&2
      return 1
    fi
  elif [ "$behind" -eq 0 ]; then
    dbs_warn "The $label has $ahead local commit(s) that are not on GitHub yet. They are kept; push them from the server."
  else
    dbs_error "The $label has diverged: $ahead local commit(s) are not on GitHub and GitHub has $behind commit(s) the server lacks."
    echo "Nothing was changed. On the server, in the checkout, reconcile by hand, for example:" >&2
    echo "  git log --oneline HEAD...origin/$branch    # see both sides" >&2
    echo "  git rebase origin/$branch                  # replay local commits; resolve conflicts if asked" >&2
    echo "  git push origin $branch                    # publish the result (from the platform directory: ./deploy-key-git.sh $role -C <checkout> push origin $branch)" >&2
    echo "Then deploy again." >&2
    return 1
  fi
}

# Hold one lock for every deployment of this platform, so platform and site
# deployments on the same server never run Docker or git at the same time.
dbs_acquire_deploy_lock() {
  exec 9>"$DBS_PLATFORM_DIR/.deploy.lock"
  if ! flock -w 900 9; then
    dbs_error "Another deployment is still running after 15 minutes. Try again later."
    return 1
  fi
}

# Reset ownership and modes of the site checkout. Needs a sudoers rule that lets
# the deploy user run exactly this script without a password; never prompts.
dbs_fix_permissions() {
  echo "Fixing permissions..."
  if ! sudo -n bash "$DBS_PLATFORM_DIR/permissions.sh"; then
    dbs_error "permissions.sh could not run with passwordless sudo. Run 'sudo bash permissions.sh' on the server."
    return 1
  fi
}

# Replace local paths in a stream of output before it reaches a log. The key
# paths come first: they may sit inside the platform directory or $HOME.
dbs_redact() {
  local line home="${HOME:-}" platform_key site_key
  platform_key="$(dbs_key_path platform 2>/dev/null)" || platform_key=""
  site_key="$(dbs_key_path site 2>/dev/null)" || site_key=""
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -n "$platform_key" ]; then
      line="${line//"$platform_key"/<platform key>}"
    fi
    if [ -n "$site_key" ]; then
      line="${line//"$site_key"/<site key>}"
    fi
    line="${line//"$DBS_PLATFORM_DIR"/<platform>}"
    if [ -n "$home" ] && [ "$home" != "/" ]; then
      line="${line//"$home"/<home>}"
    fi
    printf '%s\n' "$line"
  done
}
