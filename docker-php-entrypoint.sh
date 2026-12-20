#!/bin/sh
# Entrypoint of the dbs-php container. Runs as the image's "app" user, whose UID
# is the host deploy user's (HOST_UID).
#
# Configures SSH so Statamic's git integration can push content commits to the
# dylan-baker.software repository with the site deploy key. The key arrives as a
# read-only Compose secret; it is used where it is mounted, never copied.
set -eu

site_dir=/var/www/html
ssh_dir="$HOME/.ssh"
key=/run/secrets/site_deploy_key
known_hosts=/etc/ssh/github_known_hosts
# Must match DBS_SITE_SSH_HOST in lib/github-ssh.sh: the site checkout's origin
# remote is git@github-dbs-site:<owner>/dylan-baker.software.git.
site_alias=github-dbs-site

fail() {
    echo "dbs-php: $*" >&2
    exit 1
}

[ -f "$key" ] || fail "the site deploy key secret is missing. Check GITHUB_SITE_KEY_PATH in the platform .env on the host and recreate the container."
[ -r "$key" ] || fail "the site deploy key secret is not readable by UID $(id -u). It must be owned by the host deploy user (HOST_UID in the platform .env)."
[ "$(stat -c %u "$key")" = "$(id -u)" ] || fail "the site deploy key must be owned by UID $(id -u) on the host (HOST_UID)."
case "$(stat -c %a "$key")" in
    400|600) ;;
    *) fail "the site deploy key is readable by other users. chmod 600 the file GITHUB_SITE_KEY_PATH names (platform .env) on the host." ;;
esac

umask 077
install -d -m 700 "$ssh_dir"
cat > "$ssh_dir/config.tmp" <<EOF
Host $site_alias
  HostName github.com
  User git
  HostKeyAlias github.com
  IdentityFile $key
  IdentitiesOnly yes
  IdentityAgent none
  ForwardAgent no
  ClearAllForwardings yes
  BatchMode yes
  StrictHostKeyChecking yes
  UpdateHostKeys no
  CheckHostIP no
  UserKnownHostsFile $known_hosts
  GlobalKnownHostsFile /dev/null
  PasswordAuthentication no
  KbdInteractiveAuthentication no
  PreferredAuthentications publickey
  LogLevel ERROR
EOF
mv -f "$ssh_dir/config.tmp" "$ssh_dir/config"

if [ -d "$site_dir" ]; then
    site_owner=$(stat -c %u "$site_dir")
    if [ "$site_owner" != "$(id -u)" ]; then
        echo "WARNING: the site checkout is owned by UID $site_owner but this container runs as UID $(id -u)." >&2
        echo "WARNING: Run permissions.sh on the host. If the UIDs still differ, set HOST_UID in the platform .env to the deploy user's UID and rebuild." >&2
    fi
fi

exec docker-php-entrypoint "$@"
