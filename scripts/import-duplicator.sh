#!/usr/bin/env bash
# Import a Duplicator package into a running WordPress container, and remove it afterwards.
# Run this on the server after setup-server.sh (which installs WordPress, so no install wizard
# is ever public).
#
# Usage: ./scripts/import-duplicator.sh <installer.php> <archive.zip>
#        ./scripts/import-duplicator.sh --cleanup
# Example: ./scripts/import-duplicator.sh installer.php 20260320_site_archive.zip
#
# IMPORTANT NOTES:
# - Build the package WITH an installer password (Duplicator → Packages → New → Installer →
#   "Security: Password"). From the copy below until the cleanup, installer.php and the archive
#   sit in the public docroot: without a password anyone who finds installer.php can run it,
#   and the archive holds the whole site — its database with every user's password hash.
# - Duplicator files must be on the server filesystem (scp them from your local machine)
# - In the Duplicator wizard, use these DB settings:
#     Host: mysql        (NOT localhost — containers use Docker DNS)
#     Name: wordpress
#     User: wordpress    (WordPress's own account, from .env → WORDPRESS_DB_USER — never root)
#     Password: (from .env → WORDPRESS_DB_PASSWORD)
# - Duplicator writes its own wp-config.php. The container rewrites it from the compose
#   files at every start, keeping the secret keys and the imported site's table prefix
#   (docker/openlitespeed/make-wp-config.php) — anything else Duplicator put there is
#   dropped. Put lasting settings in WORDPRESS_CONFIG_EXTRA.
# - After the import, re-save Settings → Permalinks (or run
#   `docker compose exec wordpress wp rewrite flush --hard`) so .htaccess gets the permalink
#   rules; the container restarts OpenLiteSpeed gracefully to apply them.
# - Then run `./scripts/import-duplicator.sh --cleanup` at once. It removes the installer,
#   the archive and Duplicator's working files from the docroot.

set -euo pipefail

USAGE="Usage: import-duplicator.sh <installer.php> <archive.zip> | import-duplicator.sh --cleanup"

# Everything Duplicator leaves in the docroot: the installer and its backup copy, the archive
# (zip or Duplicator's own daf format), its working directory and its boot logs. Fixed names
# and patterns — nothing from the command line reaches this shell string.
remove_installer_files() {
  docker compose exec -T wordpress sh -c 'cd /var/www/html \
    && rm -rf installer.php installer-backup.php dup-installer dup-installer-bootlog__*.txt \
              ./*_archive.zip ./*_archive.daf'
}

if [ "${1:-}" = "--cleanup" ]; then
  echo "Removing Duplicator's installer, archive and working files from the docroot..."
  remove_installer_files
  echo "Done."
  exit 0
fi

INSTALLER="${1:?$USAGE}"
ARCHIVE="${2:?$USAGE}"

if [ ! -f "$INSTALLER" ]; then
  echo "Error: $INSTALLER not found" >&2
  exit 1
fi

if [ ! -f "$ARCHIVE" ]; then
  echo "Error: $ARCHIVE not found" >&2
  exit 1
fi

# --cleanup finds the archive by Duplicator's own naming, so a renamed one would be left behind.
case "$(basename "$ARCHIVE")" in
  *_archive.zip | *_archive.daf) ;;
  *)
    echo "Error: $ARCHIVE is not named like a Duplicator archive (*_archive.zip / *_archive.daf);" >&2
    echo "       keep Duplicator's name so --cleanup removes it afterwards" >&2
    exit 1
    ;;
esac

# Duplicator extracts the site's themes and plugins into wp-content, which on a server is
# bind-mounted from the deploy user's checkout. The container runs as www-data, so hand
# wp-content to it for the import (-u root: www-data cannot chown files it does not own).
echo "Giving wp-content to www-data for the import..."
docker compose exec -T -u root wordpress chown -R www-data:www-data /var/www/html/wp-content

# Streamed in through exec rather than `docker compose cp`: the container's root filesystem is
# read-only, and this writes into the wp-html volume as www-data.
# The target path goes in as an argument ($1), never spliced into the shell string, so a
# filename with spaces or quotes cannot change the command.
copy_into_docroot() {
  local source_file="$1" target_path
  target_path="/var/www/html/$(basename "$source_file")"
  # shellcheck disable=SC2016  # $1 is the inner sh's, single-quoted on purpose
  docker compose exec -T wordpress sh -c 'cat > "$1"' sh "$target_path" < "$source_file"
}
echo "Copying Duplicator files into WordPress container..."
copy_into_docroot "$INSTALLER"
copy_into_docroot "$ARCHIVE"

echo ""
echo "=== Files copied ==="
echo "Now open the Duplicator installer in your browser (it asks for the installer password"
echo "the package was built with):"
echo "  https://<your-domain>/installer.php"
echo ""
echo "Database settings for Duplicator:"
echo "  Host:     mysql    (NOT localhost)"
echo "  Name:     wordpress"
echo "  User:     wordpress  (WORDPRESS_DB_USER in $(pwd)/.env — never root)"
echo "  Password: see WORDPRESS_DB_PASSWORD in $(pwd)/.env"
echo "            (e.g. grep WORDPRESS_DB_PASSWORD .env)"
echo ""
echo "After the import:"
echo "  1. Remove the installer and the archive from the docroot AT ONCE — until then the"
echo "     whole site, password hashes included, is one download away:"
echo "       ./scripts/import-duplicator.sh --cleanup"
echo "  2. Write the permalink rules (the container applies them within seconds):"
echo "       docker compose exec wordpress wp rewrite flush --hard"
echo "  3. Commit wp-content/themes and wp-content/plugins, then give them back to this"
echo "     checkout's owner so the deploy's git pull can write them again:"
echo "       docker compose exec -T -u root wordpress chown -R $(id -u):$(id -g) \\"
echo "         /var/www/html/wp-content/themes /var/www/html/wp-content/plugins"
echo ""
