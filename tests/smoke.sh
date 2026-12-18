#!/usr/bin/env bash
#
# End-to-end smoke test: build the image, bring up the stack, and assert the
# real artifact works. Runs in CI (build-and-smoke job) and locally.
#
#   1. OpenLiteSpeed serves HTTP on :8080 and :80   (via the shared healthcheck)
#   2. Baked-in PHP upload limit active, in lsphp   (proves the Dockerfile COPY shipped)
#   3. LiteSpeed's page cache works                 (X-LSCACHE set, a cacheable response hits)
#   4. WordPress installs and reaches MySQL         (WP-CLI in the image), as its own account
#      limited to its database, which scripts/ensure-db-user.sh also creates on an older volume
#   5. Permalinks via .htaccess                     (wp rewrite flush --hard, pretty URL serves)
#      and the server's deny rules: no PHP from uploads, no xmlrpc.php, no plugin-private files
#      or logs under wp-content (vhconf.conf) — while uploads and pages still serve
#   6. A restart keeps the secret keys and an imported table prefix; WORDPRESS_DEBUG=false is off
#   7. Core follows the image: a changed core file at the same version is restored, an older
#      core is upgraded, a newer one never downgraded
#   8. Hardening: the server, lsphp and WP-CLI run as www-data, the root filesystem is read-only,
#      and `wp` is the image's pinned WP-CLI, not the base image's own copy
#
# Runs as its own Compose project (`wordpress-smoke`) with no published ports
# (tests/docker-compose.smoke.yml), probing from inside the container — so it never touches the
# dev stack's volumes and never needs host port 8080.
set -euo pipefail
export MSYS_NO_PATHCONV=1 # Windows/Git Bash: don't mangle compose volume paths

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

URL="http://localhost:8080"
# Exported rather than passed as -p/-f, so scripts/healthcheck.sh's own `docker compose exec`
# reaches the same project. They override a COMPOSE_* in .env.
export COMPOSE_PROJECT_NAME=wordpress-smoke
export COMPOSE_PATH_SEPARATOR=:
export COMPOSE_FILE=docker-compose.yml:tests/docker-compose.smoke.yml
# A fresh password per run, for a database that lives only as long as the test.
MYSQL_ROOT_PASSWORD="smoke$(head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')"
WORDPRESS_DB_PASSWORD="smoke$(head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')"
export MYSQL_ROOT_PASSWORD WORDPRESS_DB_PASSWORD
COMPOSE=(docker compose)

cleanup() { "${COMPOSE[@]}" down -v >/dev/null 2>&1 || true; }
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }
in_wp() { "${COMPOSE[@]}" exec -T wordpress "$@"; }
# One SQL statement as MySQL's root, inside the mysql container (the password stays there).
as_db_root() { "${COMPOSE[@]}" exec -T mysql sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot -N -e "$1"' sh "$1"; }
ensure_db_user() { "${COMPOSE[@]}" exec -T mysql sh -s < scripts/ensure-db-user.sh; }
wp() { "${COMPOSE[@]}" exec -T wordpress wp "$@"; }
# shellcheck disable=SC2016  # PHP's $wp_version, single-quoted on purpose
installed_version() { in_wp php -r 'include "/var/www/html/wp-includes/version.php"; echo $wp_version;'; }
restart_wp() {
  "${COMPOSE[@]}" restart wordpress >/dev/null
  bash scripts/healthcheck.sh "$URL/" 45 2 wordpress >/dev/null
}

echo "==> Building image and starting the stack"
"${COMPOSE[@]}" up -d --build

echo "==> Waiting for WordPress to serve HTTP (:8080 local, :80 production)"
bash scripts/healthcheck.sh "$URL/" 45 2 wordpress
bash scripts/healthcheck.sh "http://localhost/" 5 2 wordpress

echo "==> Asserting the web server is LiteSpeed"
in_wp curl -sI "$URL/" | grep -qi '^server: litespeed' || fail "no 'Server: LiteSpeed' header"

echo "==> Asserting nothing runs as root, the root filesystem is read-only, and wp is pinned"
root_processes="$(in_wp ps -eo user=,args= | grep -E 'openlitespeed|lsphp' | grep -v '^www-data' || true)"
[ -z "$root_processes" ] || fail "OpenLiteSpeed or lsphp running as another user than www-data: $root_processes"
in_wp sh -c 'touch /usr/local/lsws/smoke-write 2>/dev/null' && fail "the container's root filesystem is writable"
[ "$(in_wp sh -c 'command -v wp')" = "/usr/local/bin/wp" ] || fail "wp is not the image's pinned /usr/local/bin/wp"

echo "==> Asserting baked-in PHP upload_max_filesize is 256M (CLI and lsphp)"
limit="$(in_wp php -r 'echo ini_get("upload_max_filesize");' | tr -d '[:space:]')"
[ "$limit" = "256M" ] || fail "CLI upload_max_filesize is '$limit', expected '256M'"

# A throwaway PHP page that asks LiteSpeed to cache it, as the LiteSpeed Cache plugin does.
in_wp sh -c 'cat > /var/www/html/smoke-probe.php' <<'PHP'
<?php
header( 'X-LiteSpeed-Cache-Control: public,max-age=60' );
echo ini_get( 'upload_max_filesize' ), '|', $_SERVER['X-LSCACHE'] ?? '', '|', microtime( true );
PHP
probe="$(in_wp curl -fsS "$URL/smoke-probe.php")"
[ "${probe%%|*}" = "256M" ] || fail "lsphp upload_max_filesize is '${probe%%|*}', expected '256M'"

echo "==> Asserting LiteSpeed's page cache is available and serves hits"
lscache="$(printf '%s' "$probe" | cut -d'|' -f2)"
case "$lscache" in on*) ;; *) fail "X-LSCACHE is '$lscache' — LiteSpeed Cache would not cache" ;; esac
in_wp curl -fsS -D - -o /dev/null "$URL/smoke-probe.php" | grep -qi '^x-litespeed-cache: hit' \
  || fail "the second request for a cacheable page was not a cache hit"
in_wp rm -f /var/www/html/smoke-probe.php

echo "==> Asserting WordPress can reach the database (install page, then a WP-CLI install)"
install_html="$(in_wp curl -fsSL "$URL/wp-admin/install.php" || true)"
printf '%s' "$install_html" | grep -qi "Error establishing a database connection" \
  && fail "WordPress cannot reach the database"
printf '%s' "$install_html" | grep -qi "wordpress" || fail "install page did not render as expected"
# The password on stdin (--prompt), as scripts/setup-server.sh installs a new site.
head -c 18 /dev/urandom | base64 | wp core install --url="$URL" --title=Smoke --admin_user=smoke \
  --admin_email=smoke@example.com --skip-email --quiet --prompt=admin_password
in_wp curl -fsSL "$URL/wp-admin/install.php" | grep -qi "already installed" \
  || fail "the install wizard is still offered after the WP-CLI install"

echo "==> Asserting WordPress uses its own database account, limited to its database"
# shellcheck disable=SC2016  # PHP's $wpdb, single-quoted on purpose
db_identity() { wp eval 'global $wpdb; echo $wpdb->get_var( "SELECT CURRENT_USER()" );'; }
[ "$(db_identity)" = "wordpress@%" ] || fail "WordPress connects to MySQL as '$(db_identity)', not its own 'wordpress' account"
# shellcheck disable=SC2016
grants="$(wp eval 'global $wpdb; echo implode( "\n", $wpdb->get_col( "SHOW GRANTS" ) );')"
printf '%s\n' "$grants" | grep -v '^GRANT USAGE ON \*\.\* ' | grep -v ' ON `wordpress`\.\* ' \
  && fail "WordPress's account holds rights beyond the wordpress database"
# A site whose volume predates the account: scripts/ensure-db-user.sh creates it there too.
as_db_root "DROP USER 'wordpress'@'%'"
ensure_db_user >/dev/null || fail "scripts/ensure-db-user.sh failed on a database without the account"
[ "$(db_identity)" = "wordpress@%" ] || fail "scripts/ensure-db-user.sh did not restore WordPress's account"
ensure_db_user >/dev/null || fail "scripts/ensure-db-user.sh is not safe to run twice"

echo "==> Asserting permalinks work through .htaccess, and a changed .htaccess is applied"
# OpenLiteSpeed keeps the .htaccess it loaded until it restarts; the entrypoint's watcher
# restarts it gracefully within ~5 s of a change. Wait for that, never for a fixed sleep.
status_within() { # <path> <expected status> -> succeeds once the path answers that status
  local tries=0 status=""
  while [ "$tries" -lt 20 ]; do
    status="$(in_wp curl -s -o /dev/null -w '%{http_code}' "$URL$1")"
    [ "$status" = "$2" ] && return 0
    tries=$((tries + 1)); sleep 1
  done
  echo "$1 answered HTTP $status, expected $2" >&2; return 1
}
# First have OpenLiteSpeed serve the docroot with NO .htaccess (core install may have written
# one): a pretty URL that 404s loads that state. Serving only real files (/wp-login.php, the
# health check, the install page) does not, and then even a server without the watcher picked
# up a new file — measured 2026-10-08. So this proves a NEW .htaccess is applied.
in_wp rm -f /var/www/html/.htaccess
status_within /hello-world/ 404 || fail "a removed .htaccess was never applied"
wp rewrite structure '/%postname%/' --hard --quiet
in_wp grep -q 'BEGIN WordPress' /var/www/html/.htaccess || fail "wp rewrite flush --hard wrote no .htaccess rules"
status_within /hello-world/ 200 || fail "pretty permalink /hello-world/ never served (new .htaccess not applied)"
# An edit to the now-loaded file, ahead of WordPress's catch-all rule.
in_wp sh -c '{ printf "RewriteEngine On\nRewriteRule ^smoke-redirect$ / [R=302,L]\n"; cat /var/www/html/.htaccess; } > /tmp/smoke.htaccess && cat /tmp/smoke.htaccess > /var/www/html/.htaccess'
status_within /smoke-redirect 302 || fail "an edited .htaccess was never applied"

echo "==> Asserting the server refuses PHP in uploads, xmlrpc.php, plugins' private files and logs"
status_of() { in_wp curl -s -o /dev/null -w '%{http_code}' "$@"; }
in_wp sh -c 'cd /var/www/html/wp-content \
  && mkdir -p uploads/wc-logs uploads/woocommerce_uploads uploads/wpforms wflogs \
  && printf "<?php echo \"smoke-php-ran\";\n" > uploads/smoke.php \
  && cp uploads/smoke.php uploads/SMOKE.PHP && cp uploads/smoke.php uploads/smoke.phtml \
  && echo smoke > uploads/smoke.txt \
  && for d in uploads/wc-logs uploads/woocommerce_uploads uploads/wpforms wflogs; do echo private > "$d/smoke.txt"; done \
  && echo private > debug.log && ln -s /etc/passwd uploads/smoke-link.txt'
for path in /wp-content/uploads/smoke.php /wp-content/uploads/SMOKE.PHP /wp-content/uploads/smoke.phtml \
            /wp-content/uploads/smoke.php/x.jpg /xmlrpc.php /wp-content/uploads/wc-logs/smoke.txt \
            /wp-content/uploads/woocommerce_uploads/smoke.txt /wp-content/uploads/wpforms/smoke.txt \
            /wp-content/wflogs/smoke.txt /wp-content/debug.log; do
  [ "$(status_of "$URL$path")" = "403" ] || fail "$path answered HTTP $(status_of "$URL$path"), expected 403"
done
[ "$(status_of -X POST -d '<methodCall><methodName>system.listMethods</methodName></methodCall>' "$URL/xmlrpc.php")" = "403" ] \
  || fail "a POST to xmlrpc.php was not refused"
in_wp curl -s "$URL/wp-content/uploads/smoke.php" | grep -q smoke-php-ran && fail "PHP ran from uploads"
# A symlink out of the docroot is not followed (the vhost's `restrained` and checkSymbolLink in
# httpd_config.conf each block it; the link is served only with both off).
in_wp curl -s "$URL/wp-content/uploads/smoke-link.txt" | grep -q '^root:' && fail "a symlink out of the docroot was served"
# What must keep working: an ordinary upload and the site itself.
[ "$(status_of "$URL/wp-content/uploads/smoke.txt")" = "200" ] || fail "an ordinary upload is no longer served"
[ "$(status_of "$URL/hello-world/")" = "200" ] || fail "the deny rules broke an ordinary page"
in_wp sh -c 'cd /var/www/html/wp-content && rm -rf uploads/smoke.* uploads/smoke-link.txt uploads/SMOKE.PHP uploads/wc-logs uploads/woocommerce_uploads uploads/wpforms wflogs debug.log'

echo "==> Asserting import-duplicator.sh copies a package in and --cleanup removes every trace"
dup_dir="$(mktemp -d)"
printf '<?php echo "smoke-installer";\n' > "$dup_dir/installer.php"
echo smoke > "$dup_dir/20261218_smoke_archive.zip"
bash scripts/import-duplicator.sh "$dup_dir/installer.php" "$dup_dir/20261218_smoke_archive.zip" >/dev/null
in_wp test -f /var/www/html/20261218_smoke_archive.zip || fail "import-duplicator.sh did not copy the archive in"
in_wp sh -c 'mkdir -p /var/www/html/dup-installer && touch /var/www/html/installer-backup.php /var/www/html/dup-installer-bootlog__x.txt'
bash scripts/import-duplicator.sh --cleanup >/dev/null
leftovers="$(in_wp sh -c 'cd /var/www/html && ls -d installer.php installer-backup.php dup-installer* ./*_archive.* 2>/dev/null' || true)"
[ -z "$leftovers" ] || fail "import-duplicator.sh --cleanup left: $leftovers"
rm -rf "$dup_dir"
# The import hands wp-content to www-data; in the smoke stack it already was, so nothing to undo.

echo "==> Asserting a restart keeps the secret keys and an imported table prefix"
keys_before="$(in_wp grep "'AUTH_KEY'" /var/www/html/wp-config.php)"
# As if Duplicator had imported a site with its own prefix.
in_wp sed -i "s/^\$table_prefix = 'wp_';/\$table_prefix = 'dup_';/" /var/www/html/wp-config.php
restart_wp
[ "$(in_wp grep "'AUTH_KEY'" /var/www/html/wp-config.php)" = "$keys_before" ] || fail "restart changed the secret keys"
in_wp grep -q "^\$table_prefix = 'dup_';" /var/www/html/wp-config.php || fail "restart reset the imported table prefix"
in_wp sed -i "s/^\$table_prefix = 'dup_';/\$table_prefix = 'wp_';/" /var/www/html/wp-config.php
in_wp grep -q "define( 'WP_DEBUG', true );" /var/www/html/wp-config.php || fail "WORDPRESS_DEBUG=true did not switch WP_DEBUG on"
in_wp grep -q "define('WP_DEBUG_LOG', '/usr/local/lsws/logs/wp-debug.log');" /var/www/html/wp-config.php \
  || fail "the dev debug log is not outside the docroot"
"${COMPOSE[@]}" exec -T -e WORDPRESS_DEBUG=false wordpress php /usr/local/lib/wordpress-docker/make-wp-config.php >/dev/null
in_wp grep -q "define( 'WP_DEBUG', false );" /var/www/html/wp-config.php || fail "WORDPRESS_DEBUG=false left WP_DEBUG on"

echo "==> Asserting core follows the image (restore, upgrade, never downgrade)"
image_version="$(installed_version)"
# A changed core file at the image's own version (a planted backdoor) is put back by a restart.
in_wp sh -c 'echo "/* smoke-tampered */" >> /var/www/html/wp-includes/load.php'
restart_wp
[ "$(in_wp sha256sum < /dev/null /var/www/html/wp-includes/load.php | cut -d' ' -f1)" = \
  "$(in_wp sha256sum < /dev/null /usr/src/wordpress/wp-includes/load.php | cut -d' ' -f1)" ] \
  || fail "a changed core file survived a restart at the image's own version"
in_wp sed -i "s/^\$wp_version = .*/\$wp_version = '1.0';/" /var/www/html/wp-includes/version.php
restart_wp
[ "$(installed_version)" = "$image_version" ] || fail "an older core was not upgraded to the image's $image_version"
in_wp sed -i "s/^\$wp_version = .*/\$wp_version = '99.0';/" /var/www/html/wp-includes/version.php
restart_wp
[ "$(installed_version)" = "99.0" ] || fail "a newer core was downgraded to the image's"
in_wp grep -q 'BEGIN WordPress' /var/www/html/.htaccess || fail "a restart lost .htaccess"

echo "PASS: smoke test succeeded (LiteSpeed + page cache, upload limit, WordPress + DB, permalinks, restart, core sync)"
