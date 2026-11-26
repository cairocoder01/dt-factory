#!/bin/bash
# Runtime environment preparation for a single factory run.
#
#   1. Copy the pre-baked WordPress from /opt/wp-base into WP_ROOT
#   2. Wait for MySQL, then drop and recreate DB_NAME
#   3. Write wp-config.php and the PHPUnit wp-tests-config.php
#   4. Install WordPress and activate disciple-tools-theme
#   5. Symlink the workspace into wp-content/{plugins,themes} and activate it
#   6. Install the workspace's Composer/npm dependencies
#   7. Start the PHP web server for E2E checks
#
# Safe to re-run: every step is idempotent.
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

[[ -d "$WORKSPACE" ]] || die "WORKSPACE $WORKSPACE does not exist"

# ── 1. WordPress files ─────────────────────────────────────────────────────────
group_start "Prepare WordPress files"
if [[ ! -f "$WP_ROOT/wp-includes/version.php" ]]; then
    log "Copying $WP_BASE → $WP_ROOT"
    mkdir -p "$WP_ROOT"
    cp -a "$WP_BASE/." "$WP_ROOT/"
fi
# Compatibility paths used by many install-wp-tests.sh-based bootstraps.
[[ -e /tmp/wordpress ]] || ln -s "$WP_ROOT" /tmp/wordpress
[[ -e /tmp/wordpress-tests-lib ]] || ln -s "$WP_TESTS_DIR" /tmp/wordpress-tests-lib
log "WordPress $(wp core version) at $WP_ROOT; base theme $(cat "$WP_BASE/.dt-theme-version" 2>/dev/null || echo unknown)"
group_end

# ── 2. Database ────────────────────────────────────────────────────────────────
group_start "Reset database"
mapfile -t MYSQL_ARGS < <(mysql_args)
log "Waiting for MySQL at $DB_HOST..."
ready=false
for _ in $(seq 1 60); do
    if mysqladmin "${MYSQL_ARGS[@]}" ping --silent >/dev/null 2>&1; then
        ready=true
        break
    fi
    sleep 2
done
[[ "$ready" == "true" ]] || die "MySQL at $DB_HOST did not become ready within 120s"

[[ "$DB_NAME" =~ ^[A-Za-z0-9_]+$ ]] || die "DB_NAME must be alphanumeric/underscore: $DB_NAME"
mysql "${MYSQL_ARGS[@]}" -e "DROP DATABASE IF EXISTS \`${DB_NAME}\`; CREATE DATABASE \`${DB_NAME}\` DEFAULT CHARACTER SET utf8mb4;"
log "Database $DB_NAME recreated."
group_end

# ── 3. Config files ────────────────────────────────────────────────────────────
group_start "Write WordPress config"
wp config create \
    --dbname="$DB_NAME" --dbuser="$DB_USER" --dbpass="$DB_PASS" --dbhost="$DB_HOST" \
    --skip-check --force --quiet
wp config set WP_DEBUG true --raw --quiet
wp config set WP_DEBUG_DISPLAY false --raw --quiet
wp config set WP_DEBUG_LOG "$FACTORY_STATE_DIR/wp-debug.log" --quiet
wp config set WP_ENVIRONMENT_TYPE local --quiet
wp config set DISABLE_WP_CRON true --raw --quiet
wp config set FS_METHOD direct --quiet
: > "$FACTORY_STATE_DIR/wp-debug.log"
chmod a+rw "$FACTORY_STATE_DIR/wp-debug.log"

# PHPUnit config. Same database, separate wptests_ table prefix, so the site
# used for E2E and the unit-test install never collide.
php_str() { printf "'%s'" "${1//\'/\\\'}"; }
cat > "$WP_TESTS_DIR/wp-tests-config.php" <<PHP
<?php
define( 'ABSPATH', $(php_str "$WP_ROOT/") );
define( 'WP_DEFAULT_THEME', 'default' );
define( 'WP_DEBUG', true );
define( 'DB_NAME', $(php_str "$DB_NAME") );
define( 'DB_USER', $(php_str "$DB_USER") );
define( 'DB_PASSWORD', $(php_str "$DB_PASS") );
define( 'DB_HOST', $(php_str "$DB_HOST") );
define( 'DB_CHARSET', 'utf8' );
define( 'DB_COLLATE', '' );
\$table_prefix = 'wptests_';
define( 'WP_TESTS_DOMAIN', 'example.org' );
define( 'WP_TESTS_EMAIL', 'admin@example.org' );
define( 'WP_TESTS_TITLE', 'Test Blog' );
define( 'WP_PHP_BINARY', 'php' );
define( 'WPLANG', '' );
PHP
log "Wrote wp-config.php and $WP_TESTS_DIR/wp-tests-config.php"
group_end

# ── 4. Install WordPress ───────────────────────────────────────────────────────
group_start "Install WordPress"
wp core install \
    --url="$WP_URL" \
    --title="dt-factory test site" \
    --admin_user="$WP_ADMIN_USER" \
    --admin_password="$WP_ADMIN_PASS" \
    --admin_email="factory@example.org" \
    --skip-email --quiet
wp rewrite structure '/%postname%/' --quiet
group_end

# ── 5. Link and activate the workspace ────────────────────────────────────────
group_start "Link workspace into WordPress"
TYPE=$(detect_project_type "$WORKSPACE")
SLUG=$(repo_slug)
[[ "$SLUG" =~ ^[A-Za-z0-9_.-]+$ ]] || die "Unexpected repo slug: $SLUG"
case "$TYPE" in
    theme)
        # The workspace IS the Disciple.Tools theme (or a fork): replace the base copy.
        if [[ "$SLUG" == "disciple-tools-theme" ]] || grep -qiE '^[[:space:]*]*Text Domain:[[:space:]]*disciple_tools[[:space:]]*$' "$WORKSPACE/style.css"; then
            SLUG="disciple-tools-theme"
        fi
        ;;
    plugin) ;;
    *)
        die "Could not detect whether $WORKSPACE is a plugin or theme. Set PROJECT_TYPE=plugin|theme."
        ;;
esac
if [[ "$(basename "$(cd "$WORKSPACE" && pwd -P)")" != "$SLUG" ]]; then
    warn "workspace directory name '$(basename "$WORKSPACE")' differs from the WordPress slug '$SLUG'."
    warn "Code that derives its slug from basename(__DIR__) will see the wrong name (the DT theme"
    warn "recurses forever in wp-admin). Check the repo out into a directory named '$SLUG'."
fi
TARGET=$(wp_install_dir "$TYPE" "$SLUG")
rm -rf "$TARGET"
ln -s "$WORKSPACE" "$TARGET"
log "Linked $WORKSPACE → $TARGET ($TYPE)"

# Always run on top of disciple-tools-theme. When the workspace is a theme other
# than DT itself it is activated instead (e.g. a child theme).
if [[ "$TYPE" == "theme" ]]; then
    wp theme activate "$SLUG" --quiet || warn "theme '$SLUG' activation failed"
else
    wp theme activate disciple-tools-theme --quiet || warn "disciple-tools-theme activation failed"
fi
group_end

# ── 6. Dependencies ────────────────────────────────────────────────────────────
group_start "Install workspace dependencies"
cd "$WORKSPACE"
if [[ -f composer.json ]]; then
    log "composer install"
    composer install --no-interaction --no-progress --prefer-dist \
        || warn "composer install failed — PHPCS/PHPUnit may be unavailable"
fi
if [[ -f package.json && "${SKIP_NPM_INSTALL:-false}" != "true" ]]; then
    if [[ -f package-lock.json ]]; then
        log "npm ci"
        npm ci --no-audit --no-fund || warn "npm ci failed"
    else
        log "npm install"
        npm install --no-audit --no-fund || warn "npm install failed"
    fi
fi
group_end

# Activate plugins after dependencies so a plugin needing vendor/ can load.
if [[ "$TYPE" == "plugin" ]]; then
    wp plugin activate "$SLUG" --quiet || warn "plugin '$SLUG' activation failed"
fi

# A fresh DT install sends admins to the setup wizard after login, which would
# hijack every admin page the agent or an E2E spec opens.
wp option update dt_setup_wizard_completed 1 --quiet

# ── Optional: wp_options from a secrets file (KEY=VALUE per line) ─────────────
if [[ -n "${WP_OPTIONS_FILE:-}" && -f "$WP_OPTIONS_FILE" ]]; then
    log "Injecting wp_options from \$WP_OPTIONS_FILE"
    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        [[ -z "$key" || "$key" == \#* ]] && continue
        key=$(xargs <<< "$key")
        [[ -z "$key" ]] && continue
        wp option update "$key" "$(xargs <<< "$value")" --quiet
    done < "$WP_OPTIONS_FILE"
fi

# ── Optional: repo-specific setup ─────────────────────────────────────────────
if [[ -f "$WORKSPACE/.factory/setup.sh" ]]; then
    group_start "Repo setup hook (.factory/setup.sh)"
    bash "$WORKSPACE/.factory/setup.sh" || die ".factory/setup.sh failed"
    group_end
fi

# ── 7. Web server ──────────────────────────────────────────────────────────────
ensure_wp_server || die "WordPress web server failed to start"

cat > "$FACTORY_STATE_DIR/env.sh" <<ENV
export PROJECT_TYPE_RESOLVED=$(printf %q "$TYPE")
export WP_INSTALL_SLUG=$(printf %q "$SLUG")
ENV
log "Environment ready: $TYPE '$SLUG' on $WP_URL (admin: $WP_ADMIN_USER / $WP_ADMIN_PASS)"
