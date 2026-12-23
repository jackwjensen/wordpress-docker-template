# Publish notes

Deploy-time hazards that the diff cannot show: migrations that need watching, ports and
container names something outside the repo points at, environment variables that must exist on
the server *before* the container starts, and steps that happen outside git.

Everything under **Pending** applies to the next push. Move an entry to **Deployed** with the
date once it has shipped *and been verified* — not before, because a stale Pending entry is how
the next person learns to ignore this file.

The rule, and when an entry is required, is in `.claude/rules/publishing.md`.

## Pending — next deploy

### Server deny rules, core restored at every start (xmlrpc.php refused)
**Applies to:** any site deployed from this template that takes this version. Informational for
the template itself, which deploys nowhere.
**Why it matters:** two behaviours change silently on deploy. (1) `vhconf.conf` now answers 403
for `xmlrpc.php`, PHP in `wp-content/uploads`, `uploads/wc-logs`, `woocommerce_uploads`,
`wpforms`, `wp-content/wflogs` and `*.log` under `wp-content` — a site using Jetpack, the
WordPress mobile app or any other XML-RPC client loses it. (2) The entrypoint now rewrites core
from the image at every start, also at the same version, so a hand-edited core file (a "quick
fix" in `wp-includes`) is gone after the deploy.
**Before deploying:** check whether the site uses XML-RPC (Jetpack active, mobile-app logins);
if it does, delete the `xmlrpc\.php` context in the site's own `vhconf.conf`. Check that no
change lives in core files rather than in a plugin or theme.
**After:** load the public URL and confirm 200; `curl -sI https://<site>/xmlrpc.php` answers 403;
upload a media file and open it (still 200).
**Rollback:** revert the commit and push; the old vhconf and entrypoint come back at the next
start.

### WordPress gets its own database account (`WORDPRESS_DB_PASSWORD` required)
**Applies to:** any site deployed from this template that takes this version, and every local
dev stack. Informational for the template itself, which deploys nowhere.
**Why it matters:** WordPress no longer connects as MySQL root. Both compose files now refuse to
start without `WORDPRESS_DB_PASSWORD` in `.env`, so a server without it fails the deploy (which
rolls back to the old, root-connected version).
**Before deploying** (on the server, as `deploy`, in `/opt/apps/<site>`): add two lines to `.env`:
`WORDPRESS_DB_USER=wordpress` and `WORDPRESS_DB_PASSWORD=<32 letters and digits>` (for example
`openssl rand -base64 32 | tr -d '/+=' | head -c 32`). Locally, `dev.sh up` / `dev.bat up` add
them by themselves.
**During the deploy:** `scripts/ensure-db-user.sh` creates the account on the existing volume
(the mysql image only does so on an empty one) and the health check follows.
**After:** load the public URL and confirm 200; in the container,
`wp eval 'global $wpdb; echo $wpdb->get_var("SELECT CURRENT_USER()");'` prints `wordpress@%`.
**Rollback:** revert the commit and push; the old version connects as root again (root's
password is unchanged). The extra account is harmless and can stay.

### OpenLiteSpeed, non-root deploy, renamed containers (first deploy after 1.0.0)
**Applies to:** any site deployed from the 1.0.0 template that takes this version. This repo
itself deploys nowhere (no `DEPLOY_HOST`), so for the template it is informational.
**Why it matters:** the deploy now logs in as `deploy` (not root) and refuses to run without
`DEPLOY_HOST_FINGERPRINT`; the web container becomes `<site>-web`, which the reverse proxy
must target; the container runs as uid 33, so a root-owned uploads volume becomes
unwritable; and a non-`wp_` table prefix must be declared or WordPress shows its install
wizard (which the health check counts as healthy).
**Before deploying:** steps 1–4 in CHANGELOG.md, "Upgrading a site already deployed from the
1.0.0 (Apache) template" — prefix, `deploy` user, fingerprint secret, uploads chown.
**After:** point the proxy host at `<site>-web:80` (502 until then), run
`docker compose exec wordpress wp rewrite flush --hard`, load the public URL and confirm 200.
**Rollback:** repository variable `DEPLOY_USER=root`, revert the commit and push, and point
the proxy back at `<site>-wordpress`.

### The deploy now pulls images; MySQL moves to 26.10.0.1 (Innovation)
**Applies to:** any deployed site that takes this version, and any local dev stack with an
existing `mysql-data` volume. Informational for the template itself, which deploys nowhere;
a fresh clone starts on an empty volume and is unaffected.
**Why it matters:** until now no deploy pulled, so the server kept whichever `mysql:8.4` it
first downloaded. The first deploy with this change pulls `mysql:26.10.0.1`, and **MySQL refuses
an in-place upgrade from 8.4 straight to 26.10**: the only supported route is 8.4 LTS → 9.7.x
LTS → 26.10 ([upgrade paths](https://dev.mysql.com/doc/refman/26.10/en/upgrade-paths.html)).
Deployed as-is on 8.4 data, the database container does not start and the site is down
until the deploy rolls back. Data from 26.7 is upgraded in place at the first start (tested on
a throwaway volume, 2026-12-23), and **26.7 cannot open it afterwards**: a deploy that fails
after that point rolls the code back to an image that no longer starts on the data. An
Innovation release is supported only until the next one, so keep taking Dependabot's MySQL
bumps. The deploy also needs Docker Hub reachable from the server (the rollback does not).
**Before deploying:** take a database dump (`docker compose exec mysql mysqldump …`, or the
server's backup routine) and keep it, whichever version the site is on. From 26.7 that is
enough. From 8.4, either step the volume through 9.7 first
(set `image: mysql:9.7.2` on the server, `docker compose up -d mysql`, wait for healthy,
check `docker logs <site>-db`), or load the dump into a fresh 26.10 volume after the deploy.
**After:** `docker compose exec mysql mysql --version` reports 26.10; check
`docker logs <site>-db` for upgrade errors; load the public URL and confirm 200.
**Rollback:** data that 26.10 has opened cannot go back to 26.7, 9.7 or 8.4 in place. Restore
the dump into a fresh volume on the version it came from and revert the commit.

## Deployed

_Nothing yet._
