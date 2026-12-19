---
audience: dev
type: reference
---

# CI, tests, releases and repository contents

## Continuous integration

`.github/workflows/ci.yml` runs on every push and pull request:

- **lint**: ShellCheck (scripts, `dev.sh`, tests, `docker/openlitespeed/*.sh`), Hadolint
  (`Dockerfile`), `docker compose config` validation (base + production merge), actionlint
  (`.github/actionlint.yaml` declares the `ubuntu-26.04` runner label it does not know yet), the
  health-check regression test, then the engineering-standards steps: PHP syntax check, the
  pack's scanner tests and `engineering_standards/verify.py --strict`.
- **build-and-smoke**: builds the image and runs `tests/smoke.sh`.
- **deploy** (push to `master` or a manual run, after both jobs above pass): SSH as `deploy`,
  host key pinned, `git pull`, rebuild, health check, roll back on failure. Dormant without the
  `DEPLOY_HOST` secret. A newer push cancels an older run's checks on a pull request, never on
  `master`, so a deploy is never cut off halfway.

## Tests

- `tests/smoke.sh` — end-to-end: build + up, then assert `Server: LiteSpeed` on :8080 and :80;
  OpenLiteSpeed and lsphp running as `www-data`, the root filesystem read-only, `wp` the pinned
  WP-CLI; the upload limit (CLI and lsphp); `X-LSCACHE` + a real `X-LiteSpeed-Cache: hit`; a
  WP-CLI install against MySQL, connected as WordPress's own `wordpress` account with rights on
  its database only, and `scripts/ensure-db-user.sh` recreating that account (twice, idempotent)
  after it is dropped; the install wizard gone after the WP-CLI install (password on stdin, as
  `setup-server.sh` does it); `import-duplicator.sh` copying a package in and `--cleanup`
  leaving nothing behind; 403 for PHP in uploads (`.php`, `.PHP`, `.phtml`, path info),
  the XML-RPC endpoint, plugins' private folders and `wp-content` logs, no symlink out of the docroot,
  while an ordinary upload and page still serve; a removed, a NEW and an EDITED `.htaccess` each applied (the
  restart watcher — the docroot is first served with no `.htaccess`, else a server without the
  watcher passes too); the generated `wp-config.php` (`tests/make-wp-config.test.sh`, which
  `smoke.sh` sources once WordPress is installed): salts + an imported table prefix surviving a
  restart, `WORDPRESS_DEBUG=false` → off, the dev debug log outside the docroot; and core restored
  (a changed core file at the image's version), upgraded from the image, never downgraded. It
  generates throwaway `MYSQL_ROOT_PASSWORD` and `WORDPRESS_DB_PASSWORD` values per run. Runs as Compose project `wordpress-smoke` with no published ports (probes inside
  the container via `COMPOSE_PROJECT_NAME`/`COMPOSE_FILE`), so it never deletes the dev stack's
  volumes and never needs host port 8080 — safe to run locally while another project holds 8080.
- `tests/healthcheck.test.sh` — proves `scripts/healthcheck.sh` fails when WordPress is not
  serving (the old "count running containers" check did not). Fast; no Docker needed.
- `scripts/healthcheck.sh <url> [retries] [delay] [compose-service]` — the single health probe
  shared by the smoke test, the regression test, the deploy workflow and `setup-server.sh`. The
  4th argument curls *inside* a compose service (production publishes no host port).

## Releasing

Push a SemVer tag (`git tag v1.2.0 && git push origin v1.2.0`). `.github/workflows/release.yml`
smoke-tests, then builds and publishes the image to **GHCR**
(`ghcr.io/jackwjensen/wordpress-docker-template`, tags `1.2.0`/`1.2`/`1`/`latest`) using the
built-in `GITHUB_TOKEN` — keyless, no stored secret — attaches a build-provenance attestation,
and drafts a GitHub Release. The GHCR package must be made public once (Packages →
wordpress-docker-template → Package settings) for anonymous pulls.

## Dependency and community hygiene

- **Dependabot** (`.github/dependabot.yml`): grouped updates — **weekly** for the `docker` (base
  images, which carry WordPress core) and `docker-compose` (the mysql tag) ecosystems, so a core
  security release is proposed within days; monthly for `github-actions`.
- **Community health**: `SECURITY.md`, `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`, issue/PR
  templates, `CODEOWNERS`, `.editorconfig`.

## What is version-controlled

| Path | Tracked | Notes |
|------|---------|-------|
| `wp-content/themes/`, `wp-content/plugins/` | Yes | The site's own code |
| `wp-content/uploads/` | No | Docker volume, synced separately |
| `config/` | Yes | PHP config (upload limits) |
| `Dockerfile`, `docker/openlitespeed/` | Yes | The image: server + vhost config, entrypoint, wp-config.php generator, WP-CLI config |
| `tests/`, `.github/` | Yes | Smoke + regression tests; CI/deploy/release workflows, Dependabot, templates |
| `engineering_standards/`, `.claude/rules/` | Yes | The engineering-standards pack (synced by `/apply-standards`, never edited here) |
<!-- standards: docs-stale-symbol exempt -- backups/ is the gitignored output directory dev.sh backup creates, so git never lists it -->
| `.env`, `backups/` | No | Passwords per environment; local DB dumps |

## Files

| File | Purpose |
|------|---------|
| `Dockerfile` | Builds the image (OpenLiteSpeed + lsphp 8.5, core from the official image, WP-CLI, uploads.ini, HEALTHCHECK) |
| `docker/openlitespeed/httpd_config.conf` | OpenLiteSpeed server config (www-data, no web admin, :8080 + :80, cache module) |
| `docker/openlitespeed/vhconf.conf` | The virtual host (`.htaccess` rewrites; dotfiles, PHP in uploads, xmlrpc.php, plugin-private folders and logs refused) |
| `docker/openlitespeed/entrypoint.sh` | Container start: core install/upgrade, wp-config.php, then OpenLiteSpeed |
| `docker/openlitespeed/make-wp-config.php` | Writes wp-config.php from `WORDPRESS_*` (keeps salts + table prefix) |
| `docker/openlitespeed/wp-cli.yml`, `wp.sh` | WP-CLI config (`mod_rewrite` → `.htaccess`) and the `wp` wrapper |
| `docker-compose.yml`, `docker-compose.production.yml` | Base + local dev; production overrides |
| `tests/docker-compose.smoke.yml` | Smoke-test overrides (no volumes, no published ports) |
| `.env.example` | Template for `.env` |
| `.github/workflows/ci.yml` | Checks on every push/PR, then the deploy on `master` |
| `.github/workflows/release.yml` | Tag `v*` → GHCR + GitHub Release |
| `.github/actionlint.yaml` | Declares the `ubuntu-26.04` label actionlint 1.7.12 does not know |
| `config/uploads.ini` | PHP upload limits (256M) |
| `scripts/setup-server.sh` | One-time server setup (deploy user, clone, .env, build + start, WordPress install with a generated admin password) |
| `scripts/import-duplicator.sh` | Copies Duplicator files into the container; `--cleanup` removes them again |
| `scripts/ensure-db-user.sh` | Gives WordPress its own MySQL account, limited to its database (runs inside the mysql container) |
| `scripts/sync-db-from-prod.sh`, `.bat` | Pull the production DB to local (bash / Windows cmd) |
| `scripts/healthcheck.sh` | Shared HTTP health probe (CI, deploy, setup) |
| `tests/smoke.sh`, `tests/make-wp-config.test.sh`, `tests/healthcheck.test.sh` | End-to-end smoke test, with the generated wp-config.php's cases in their own file; health-check regression test |
| `dev.bat` / `dev.sh` | Local development helpers |
| `PUBLISH_NOTES.md` | Deploy-time hazards for the next push |
