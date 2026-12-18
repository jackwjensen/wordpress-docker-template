#!/bin/sh
# Gives WordPress its own MySQL account, limited to the site's database. Idempotent.
#
# Runs INSIDE the mysql container, which already holds every value it needs in its own
# environment (MYSQL_ROOT_PASSWORD, MYSQL_USER, MYSQL_PASSWORD, MYSQL_DATABASE -- set from .env
# by docker-compose.yml), so no password ever passes through the host or a command line:
#
#   docker compose exec -T mysql sh -s < scripts/ensure-db-user.sh
#
# Why: WordPress used to connect as root, so an SQL injection in any plugin had the whole MySQL
# server. The mysql image creates MYSQL_USER only on an EMPTY volume; this creates it on an
# existing one too (a site that predates the account), and re-applies the password from .env.
# dev.sh/dev.bat run it after `up`, scripts/setup-server.sh after the first start, and the deploy
# after every recreate, before its health check.
set -eu

user="${MYSQL_USER:?MYSQL_USER is not set in the mysql container - set WORDPRESS_DB_USER in .env}"
password="${MYSQL_PASSWORD:?MYSQL_PASSWORD is not set in the mysql container - set WORDPRESS_DB_PASSWORD in .env}"
database="${MYSQL_DATABASE:?MYSQL_DATABASE is not set in the mysql container}"

# The values go into SQL below, so only characters that need no quoting are accepted. The
# generators (dev.sh, dev.bat, setup-server.sh) only ever produce these.
case "$user$database" in
  *[!A-Za-z0-9_]*)
    echo "ensure-db-user: WORDPRESS_DB_USER and the database name may hold only letters, digits and _" >&2
    exit 1
    ;;
esac
case "$password" in
  *[!A-Za-z0-9]*)
    echo "ensure-db-user: WORDPRESS_DB_PASSWORD may hold only letters and digits" >&2
    exit 1
    ;;
esac
if [ "$user" = root ]; then
  echo "ensure-db-user: WORDPRESS_DB_USER must not be root - WordPress gets its own account" >&2
  exit 1
fi

# The SQL goes in on stdin, never on the argv, so the password is not visible to `ps`.
MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -uroot <<SQL
CREATE USER IF NOT EXISTS '$user'@'%' IDENTIFIED BY '$password';
ALTER USER '$user'@'%' IDENTIFIED BY '$password';
GRANT ALL PRIVILEGES ON \`$database\`.* TO '$user'@'%';
SQL
echo "Database user '$user' has the '$database' database, and nothing else"
