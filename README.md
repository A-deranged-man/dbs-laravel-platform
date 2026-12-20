
<img src="logo.png" alt="Dylan Baker Software Logo" width="200"/>

# dbs-laravel-platform

## What this repo does

Provides the dockerised platform (Nginx, PHP-FPM and Node.js containers) that runs the Statamic CMS site https://dylan-baker.software behind the `dbs-reverse-proxy` stack, in both development and production.

The **site code** lives in its own repository, [`dylan-baker.software`](https://github.com/A-deranged-man/dylan-baker.software), cloned into `./dylan-baker.software/`. That directory is a separate Git repository (not a submodule) and is ignored by this one. This repository owns the Docker infrastructure; the site repository owns the Statamic application, its content and its own deployment script.

| Repository | Location on the host | Deploys with |
|---|---|---|
| `dbs-laravel-platform` (this one) | any directory, e.g. `<PLATFORM_DIR>` | `deploy.sh` |
| `dylan-baker.software` | `<PLATFORM_DIR>/dylan-baker.software` | `dylan-baker.software/deploy.sh` |
| `dbs-reverse-proxy` | its own directory on the same host | its own `deploy.sh` |

## Prerequisites

- WSL/Ubuntu-based system
- sudo privileges for the user that runs `setup.sh` (it asks for sudo itself; do not run it with sudo)
- `git`, `ssh`, `ssh-keygen` and `flock` (standard on Ubuntu)
- The `dbs-reverse-proxy` stack on the same host (HTTPS termination and the shared `reverse-proxy-network` Docker network)
- Two GitHub deploy keys, provisioned locally before setup (next section)

## GitHub access: two deploy keys

The platform reaches GitHub over SSH with two separate, repository-scoped deploy keys that you create yourself. **Store them in a private directory of your choosing, outside this checkout, and set their absolute paths in the platform `.env`** (ignored by Git). No key, key name or key path is ever stored in the repository; the scripts and Docker Compose read the paths from `.env`:

```bash
# <PLATFORM_DIR>/.env  (template: .env.example)
GITHUB_PLATFORM_KEY_PATH=<absolute path to the platform deploy key>
GITHUB_SITE_KEY_PATH=<absolute path to the site deploy key>
```


| `.env` setting | GitHub repository | Access | Used by |
|---|---|---|---|
| `GITHUB_PLATFORM_KEY_PATH` | `dbs-laravel-platform` | read-only | `setup.sh` and `deploy.sh` on the host, to pull this repository |
| `GITHUB_SITE_KEY_PATH` | `dylan-baker.software` | read **and write** | `setup.sh` and the site `deploy.sh` on the host (clone, pull); the PHP container, so Statamic can push content commits |

- Use absolute paths made of letters, digits and `. _ / @ + , = -` only (no spaces, `~` or `$`: write `/home/<user>/…`, not `~/…`). Wrapping the whole value in quotes is fine. Keep the directory at mode `700`. `setup.sh` asks for any that are missing and saves them to `.env`. Compose reads `GITHUB_SITE_KEY_PATH` from the same file to mount the site key into the PHP container.
- The scripts **refuse a key inside the platform checkout** (which includes `dylan-baker.software/`, mounted into the web containers): there, a Git command, a permissions script or a container could expose it.
- Both files must be owned by the user that runs setup and deployments, with mode `600`, and contain unencrypted OpenSSH private keys. The scripts refuse to run otherwise, and refuse two copies of the same key. Messages name the `.env` setting, never the path.
- Nothing about the keys is written to disk. The scripts run Git with an `ssh` command that names exactly one key and all its settings (`-F /dev/null`, so no SSH config file is read; `IdentitiesOnly`, `BatchMode`, no agent, strict host-key checking against GitHub's pinned host keys in `config/ssh/github_known_hosts`). On servers, the `origin` remotes use the host aliases `github-dbs-platform` and `github-dbs-site` (`git@github-dbs-site:A-deranged-man/dylan-baker.software.git`); that command maps either alias to `github.com`.
- For Git commands by hand, use `./deploy-key-git.sh`: `./deploy-key-git.sh check` tests both keys, and `./deploy-key-git.sh site <git arguments>` / `./deploy-key-git.sh platform <git arguments>` run Git with one key.
- The PHP container receives **only** the site key, as the read-only Compose secret `site_deploy_key` (mounted from the file `GITHUB_SITE_KEY_PATH` names). The platform key is never given to any container and no key is ever built into an image.

## Getting started

### Fresh install

1. Clone this repository: `git clone https://github.com/A-deranged-man/dbs-laravel-platform.git`.
2. Put the two deploy keys in a private directory of your choosing **outside the checkout** (directory `700`, keys `600`; see above). `setup.sh` asks for their absolute paths, or set `GITHUB_PLATFORM_KEY_PATH` and `GITHUB_SITE_KEY_PATH` in `.env` yourself (template: `.env.example`).
3. Run `./setup.sh` as the user that will own and deploy the site. Pass `--dev` or `--prod`, or answer the prompt:
   - **Development**: Xdebug, development-friendly permissions, existing `origin` remotes left as they are, `npm install`.
   - **Production**: no Xdebug, `origin` remotes switched to the deploy-key aliases, `composer install --no-dev`, `npm ci` and a production build.
4. Review `dylan-baker.software/.env` (created from `.env.example` on first run): `APP_URL`, `VITE_HMR_HOST`, mail, the Statamic licence and, in production, the Statamic git settings (see [Statamic git integration](#statamic-git-integration)).
5. Restart your terminal (or log out and in) so the `www-data` group membership takes effect.

### Re-running setup

`setup.sh` is safe to re-run. It:

- checks both keys and their GitHub access before changing anything on the host, and stops with a clear message if a key is missing, unreadable, too permissive, passphrase-protected, duplicated or rejected by GitHub;
- reuses an existing `./dylan-baker.software` checkout as it is (never pulls, resets or deletes it) and only checks its `origin` remote;
- refuses to continue if `./dylan-baker.software` exists but is not a Git repository, or if its `origin` points at a different repository;
- never overwrites an existing `dylan-baker.software/.env`, and only generates `APP_KEY` when it is empty.

## What `setup.sh` does

1. Refuses to run as root; checks for `git`, `ssh`, `ssh-keygen` and `flock`.
2. Asks for development or production (or takes `--dev` / `--prod`).
3. Reads the key paths from `.env` (asking for any that are missing), checks both deploy keys (outside the checkout, `600`, distinct) and that `.env` is ignored by Git, confirms both keys authenticate with GitHub, and checks (production: sets) the platform `origin` remote.
4. Installs Docker if needed; records `INSTALL_XDEBUG`, `HOST_UID` and (WSL2 only) `DOCKER_HOST_IP` in `.env` without clobbering other values.
5. Creates the `reverse-proxy-network` network and the `www-data` group (GID 33) if missing, and adds you to that group.
6. Clones `dylan-baker.software` with the site key, or reuses the existing checkout; sets its ownership to `HOST_UID:www-data`.
7. Creates `dylan-baker.software/.env` from `.env.example` if missing (production: with `APP_ENV=production`, `APP_DEBUG=false`, `LOG_LEVEL=warning`).
8. Builds and starts the containers, installs Composer dependencies, generates `APP_KEY` if empty, configures trusted proxies, installs npm dependencies (production: also builds assets).
9. Applies `development-permissions.sh` or `permissions.sh`.

## Environment

Platform `.env` (read by Docker Compose; see `.env.example`, maintained by `setup.sh`):

| Variable | Purpose |
|---|---|
| `HOST_UID` | UID of the host user that owns the site checkout and runs deployments. The PHP image runs as this UID. |
| `INSTALL_XDEBUG` | `true` on development machines. |
| `DOCKER_HOST_IP` | WSL2 only: Windows host IP for Xdebug. |

Site `.env`: see `dylan-baker.software/.env.example`. It holds application secrets, is never committed, and is kept at mode `640` by the permission scripts.

## File ownership

One host user owns the site checkout and does all the work in it: the user that ran `setup.sh` and runs the deployments.

- `setup.sh` writes that user's UID to `.env` as `HOST_UID`; `deploy.sh` adds it on servers set up before the variable existed and warns if it differs from the deploying user.
- The PHP image creates an `app` user with that UID (group `www-data`) and runs everything as it: PHP-FPM, `docker compose exec php …`, Composer, Artisan and Statamic's git commits and pushes. The Node container runs as the same UID (`user: HOST_UID:33`), so `node_modules` and `public/build` are not root-owned either. Files created in `./dylan-baker.software` are therefore owned by the deploy user on the host, so a deployment never meets a file it cannot replace.
- `permissions.sh` resets the checkout to `HOST_UID:www-data`. `development-permissions.sh` does the same for the whole platform on development machines, and keeps `.env` files at `640`. Neither script touches the deploy keys, which live outside the checkout.

Rules for anyone with server access:

- Run site commands through the container: `docker compose exec php php artisan …`, `docker compose exec php php please …`, `docker compose exec php composer …`.
- Never run `artisan`, `please`, `composer` or `git` in the site folder as root, with plain `sudo`, or with `docker compose exec -u root`. A root-owned file breaks deployments.
- If the deploy user changes, update `HOST_UID` in `.env`, then run `docker compose up -d --build` and `sudo bash permissions.sh`.

The PHP container logs a warning at start-up when the checkout is owned by a different UID from the one it runs as. The site deployment checks writability before it updates anything and stops with "Deploy blocked" if the deploy user cannot write to `.git` or a tracked directory.

## Docker Compose

| Service | Container | Networks | Published port | Job |
|---|---|---|---|---|
| `site` | `dbs-site` | `default`, `reverse-proxy-network` | `127.0.0.1:8080` → `80` | Nginx web server |
| `php` | `dbs-php` | `default` | none | PHP-FPM, Composer, Artisan, Statamic git |
| `node` | `dbs-node` | `default`, `reverse-proxy-network` | none | Vite dev server and asset builds, as `HOST_UID` (not root) |

- Public traffic reaches `dbs-site` (and, in development, `dbs-node:5173`) through the reverse proxy over `reverse-proxy-network`. Port 8080 is bound to the loopback interface only, for local checks; it is not reachable from other machines.
- `php` is not on `reverse-proxy-network`. It mounts `./config/php/custom.ini` (read-only), the site checkout, and the `site_deploy_key` Compose secret (the file `GITHUB_SITE_KEY_PATH` names, read-only).
- `site` mounts the site checkout and `./config/conf.d` (read-only). `node` mounts the site checkout at `/app`.
- Compose refuses to start the stack if `GITHUB_SITE_KEY_PATH` is not set in `.env` or the file is missing, and the PHP container refuses to start if the key is not owned by `HOST_UID` or is readable by other users.

## Reverse proxy integration

| Hostname | Routed to | Notes |
|---|---|---|
| `dylan-baker.software` | `dbs-site:80` | Production; assets pre-built with `npm run build` |
| `www.dylan-baker.software` | redirect | 301 to `https://dylan-baker.software` |
| `staging.dylan-baker.software` | `dbs-site:80` | Staging server running this platform; HTTP basic auth at the proxy (users managed in `dbs-reverse-proxy`) |
| `test.dylan-baker.software` | `dbs-site:80`; Vite paths (`@vite`, `@id`, `@fs`, `__vite_ping`, `__vite_hmr`, `resources/`, `node_modules/`) to `dbs-node:5173` | Local development, with a hosts-file entry pointing at the development machine |

TLS certificates and the proxy's own configuration live in `dbs-reverse-proxy`.

```
Browser
  │
  ▼
Reverse proxy (dbs-reverse-proxy:443, reverse-proxy-network)
  │
  ├── pages ──→ dbs-site:80 ──→ dbs-php:9000 (PHP-FPM, Statamic) ──push──→ GitHub (site deploy key)
  │                  ↑                 ↑
  │             ./dylan-baker.software (bind mount)
  │
  └── Vite HMR ──→ dbs-node:5173 (development only)
```

## Usage

```bash
docker compose up -d                       # start the stack
docker compose exec node npm run dev       # Vite dev server (development)
docker compose exec node npm run build     # production build
```

## Deployment

Each repository deploys itself from GitHub Actions when `main` changes:

| Workflow | Repository | Server-side script | Trigger |
|---|---|---|---|
| `Deploy platform` (`.github/workflows/deploy.yml`) | `dbs-laravel-platform` | `deploy.sh` | push to `main` (except Markdown-only changes), or manual run |
| `Deploy site` (`.github/workflows/deploy.yml`) | `dylan-baker.software` | `dylan-baker.software/deploy.sh` | push to `main` (except Markdown-only changes and Statamic content commits), or manual run |
| `Deploy reverse proxy` | `dbs-reverse-proxy` | its `deploy.sh` | push to `main`, or manual run |

The workflows check nothing out and use no third-party actions. Each connects to the server with its own deploy-only SSH key, which `authorized_keys` on the server restricts to one forced command (that repository's deploy script), so no command, server path or branch is sent from GitHub.

**Platform `deploy.sh`** (run on the server as the deploy user):

1. Takes the deployment lock (`.deploy.lock`), so platform and site deployments never overlap.
2. Checks both deploy keys (paths from `.env`) and points `origin` at the platform alias.
3. Updates the checkout safely (see below), records `HOST_UID` if missing, runs `docker compose build` and `docker compose up -d`, then `sudo -n bash permissions.sh`.

**Site `deploy.sh`** (in the site repository): takes the same lock, checks writability, updates the site checkout safely with the site key, runs `composer install --no-dev` (falling back to `composer update` if the install fails), clears and rebuilds the Laravel/Statamic caches, updates the search index, runs `npm ci` and `npm run build`, removes `public/hot` and fixes permissions. It does not run database migrations.

### Setting up automated deployment

On the server, create a deploy user in the `docker` and `www-data` groups, clone this repository as that user, set the two deploy key paths in `.env` and run `./setup.sh --prod`. Then let that user run the permissions script, and nothing else, as root without a password: add `<deploy-user> ALL=(root) NOPASSWD: /usr/bin/bash <PLATFORM_DIR>/permissions.sh` to a file in `/etc/sudoers.d/` (edit it with `visudo`).

For each repository that deploys (this one, `dylan-baker.software` and `dbs-reverse-proxy`), generate a separate SSH key pair without a passphrase, just for its workflow. Add the public key to the deploy user's `~/.ssh/authorized_keys`, restricted to that repository's deploy script: `restrict,command="/usr/bin/bash <PLATFORM_DIR>/deploy.sh" <public key>` (site: `<PLATFORM_DIR>/dylan-baker.software/deploy.sh`; proxy: `<PROXY_DIR>/deploy.sh`). On GitHub, in the repository's **Settings → Environments**, create a `production` environment limited to the `main` branch and add the secrets `DEPLOY_SSH_KEY` (the private key), `DEPLOY_SSH_HOST`, `DEPLOY_SSH_USER`, `DEPLOY_SSH_PORT` (optional, default 22) and `DEPLOY_SSH_KNOWN_HOSTS`, the line `deploy-target <key type> <key>` made from the server's SSH host public key (for example `/etc/ssh/ssh_host_ed25519_key.pub`) after checking its fingerprint on the server itself, not fetched over the network. Run the workflow once by hand (**Actions → Run workflow**) to test it. These workflow keys are separate from the two GitHub deploy keys, which stay on the server and are never added to GitHub Actions.

### Safe updates and conflict recovery

Both deploy scripts update their checkout the same way and never reset, stash, rebase or discard anything:

| State of the server checkout | What happens |
|---|---|
| Up to date | Nothing to pull; deployment continues. |
| Behind GitHub | Fast-forward. |
| Ahead of GitHub (e.g. Statamic commits not pushed yet) | Local commits are kept; a warning is printed; deployment continues. |
| Diverged (local commits and new GitHub commits) | Deployment stops; nothing is changed. |
| Uncommitted changes that the update would overwrite | Deployment stops; nothing is discarded. |
| Not on the expected branch, detached, or mid-merge/rebase | Deployment stops; branches are never switched. |

To recover from a divergence on the server (as the deploy user, in the site checkout; for the platform checkout use `./deploy-key-git.sh platform …` from `<PLATFORM_DIR>`, and push from a development machine, because the platform key is read-only):

```bash
cd <PLATFORM_DIR>/dylan-baker.software
../deploy-key-git.sh site fetch origin       # git with the site deploy key
git log --oneline HEAD...origin/main         # what each side has
git rebase origin/main                       # replay the server's commits; resolve conflicts if asked
../deploy-key-git.sh site push origin main   # publish (the site key has write access)
```

Then re-run the workflow. For uncommitted changes, commit them (site content: let Statamic commit, or commit by hand), or move them aside, then deploy again.

## Statamic git integration

In production, Statamic commits every Control Panel change and pushes it to `dylan-baker.software` on GitHub:

- It runs inside `dbs-php` as the `app` user (`HOST_UID`), using the site deploy key from the Compose secret. The container's entrypoint writes `~/.ssh/config` for the `github-dbs-site` alias with that key, no agent, `BatchMode` and strict host-key checking against GitHub's pinned host keys (baked into the image at `/etc/ssh/github_known_hosts`).
- The checkout's `origin` remote must be `git@github-dbs-site:A-deranged-man/dylan-baker.software.git`; `setup.sh --prod` and the site `deploy.sh` set it.
- `config/statamic/git.php` in the site repository appends `[Statamic] [skip ci]` to every commit message. GitHub Actions skips `[skip ci]` commits natively, and the site workflow also ignores `[Statamic]` commits, so a content save never triggers a redeploy of the server that made it.
- The commit author is the logged-in Control Panel user, falling back to `STATAMIC_GIT_USER_NAME` / `STATAMIC_GIT_USER_EMAIL`.
- `QUEUE_CONNECTION=sync`, so commits and pushes run within the request; there is no queue worker container.

Enable it in `dylan-baker.software/.env` on the server (git automation needs Statamic Pro), then refresh the config cache:

```
STATAMIC_PRO_ENABLED=true
STATAMIC_GIT_ENABLED=true
STATAMIC_GIT_PUSH=true
```

```bash
docker compose exec php php artisan config:cache
```

Keep it disabled on development machines so local edits are not committed or pushed.

## Troubleshooting and safe checks

Run these on the host, as the deploy user, from the platform directory. None of them prints key material.

```bash
git check-ignore -v .env                              # must be ignored
grep -E '^GITHUB_(PLATFORM|SITE)_KEY_PATH=' .env      # both settings present
./deploy-key-git.sh check                             # location, owner, mode 600, format; then tested against GitHub
docker compose exec php ssh -T github-dbs-site        # same check from inside the PHP container
docker compose exec php git -C /var/www/html status   # Statamic's view of the checkout
docker compose logs php                               # entrypoint errors (key missing / permissions)
```

`ssh -T` exits with status 1 even on success, because GitHub offers no shell. "Permission denied (publickey)" means the key is not registered on that repository; "Host key verification failed" means GitHub's host keys changed: check the new keys against the fingerprints GitHub publishes, update `config/ssh/github_known_hosts`, and redeploy the platform.

Before deploying changes to the scripts, run `bash -n` on them and `docker compose config --quiet`.

## Project structure

```
dbs-laravel-platform/
├── .github/workflows/deploy.yml   # Platform deployment workflow
├── setup.sh                       # First-time / re-run setup
├── deploy.sh                      # Platform deploy script (forced command of the platform CI key)
├── permissions.sh                 # Production file permissions (site checkout)
├── development-permissions.sh     # Development file permissions (whole platform)
├── deploy-key-git.sh              # Run git with one deploy key by hand; "check" tests both keys
├── lib/github-ssh.sh              # Shared deploy-key checks, ssh command and safe update logic
├── docker-php-entrypoint.sh       # Configures SSH for Statamic when the PHP container starts
├── compose.yml
├── Dockerfile
├── .dockerignore                  # Allow-list: keeps keys, .env and the site out of the build
├── .env.example                   # Platform .env template (key paths, HOST_UID, Xdebug)
├── config/
│   ├── conf.d/default.conf        # Nginx site config (mounted into the site container)
│   ├── php/custom.ini             # PHP config overrides (mounted into the PHP container)
│   ├── php/configure-trusted-proxies.php  # Run by setup.sh
│   ├── ssh/github_known_hosts     # GitHub's pinned SSH host keys
│   └── package.json, vite/        # Starter front-end files for a brand-new site (not used by setup)
└── dylan-baker.software/          # Ignored: separate dylan-baker.software repository
    ├── .github/workflows/deploy.yml
    ├── deploy.sh
    └── config/statamic/git.php
```

## Dockerfile

Custom PHP-FPM 8.5 image for Statamic (Debian trixie base):

- **Packages**: `git` and `openssh-client` (Composer and Statamic git integration), GD libraries, `libzip-dev`, `zip`, `unzip`.
- **PHP extensions**: GD (FreeType and JPEG), BCMath, Exif, Zip.
- **Tooling**: Composer and the Statamic CLI (installed for the `app` user).
- **Git/SSH**: `safe.directory` for `/var/www/html`, GitHub's pinned host keys at `/etc/ssh/github_known_hosts`, `GIT_TERMINAL_PROMPT=0`. No private key is copied into the image.
- **User**: `app`, with UID `HOST_UID` (build argument) and group `www-data`; the build fails for UID 0.
- **Xdebug (optional)**: installed when `INSTALL_XDEBUG=true`; client host `host.docker.internal`, starts with every request.
