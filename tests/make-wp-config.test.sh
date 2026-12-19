# shellcheck shell=bash
#
# make-wp-config.php's cases, run against the live smoke stack: tests/smoke.sh sources this
# file once WordPress is installed, so in_wp, restart_wp, fail and COMPOSE are smoke.sh's own.
# The generator only runs inside the container (it writes /var/www/html/wp-config.php), so its
# test is the file it generates at a real start.
#
# What it pins: a restart keeps the secret keys and an imported table prefix;
# WORDPRESS_DEBUG=true switches WP_DEBUG on and =false off; the dev debug log is outside the
# docroot.
# shellcheck disable=SC2154  # COMPOSE is defined by tests/smoke.sh, which sources this file

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  echo "make-wp-config.test.sh runs inside tests/smoke.sh: bash tests/smoke.sh" >&2
  exit 2
fi

echo "==> Asserting make-wp-config.php keeps the secret keys and an imported table prefix"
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
