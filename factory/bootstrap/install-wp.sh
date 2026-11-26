#!/bin/bash
# Build-time install of WordPress core, the WordPress PHPUnit test library, and
# the Disciple.Tools base theme. Runs during `docker build` so a container is
# ready in seconds; nothing here needs a database.
#
#   /opt/wp-base       WordPress core + disciple-tools-theme (copied to WP_ROOT at runtime)
#   /opt/wp-tests-lib  includes/ and data/ from wordpress-develop for the same version
#
# Build args (passed through as env): WP_VERSION, DT_THEME_REPO, DT_THEME_REF
set -euo pipefail

WP_BASE="${WP_BASE:-/opt/wp-base}"
WP_TESTS_DIR="${WP_TESTS_DIR:-/opt/wp-tests-lib}"
WP_VERSION="${WP_VERSION:-latest}"
DT_THEME_REPO="${DT_THEME_REPO:-DiscipleTools/disciple-tools-theme}"
DT_THEME_REF="${DT_THEME_REF:-latest}"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ── WordPress core ─────────────────────────────────────────────────────────────
echo "Downloading WordPress ($WP_VERSION) to $WP_BASE..."
mkdir -p "$WP_BASE"
wp core download --path="$WP_BASE" --version="$WP_VERSION" --skip-content --allow-root
mkdir -p "$WP_BASE/wp-content/themes" "$WP_BASE/wp-content/plugins" "$WP_BASE/wp-content/uploads"
installed_version=$(wp core version --path="$WP_BASE" --allow-root)
echo "WordPress $installed_version installed."

# ── WordPress PHPUnit test library ────────────────────────────────────────────
# wordpress-develop tags are always x.y.z, while core may report x.y.
tests_ref="$installed_version"
[[ "$tests_ref" =~ ^[0-9]+\.[0-9]+$ ]] && tests_ref="${tests_ref}.0"
echo "Downloading WordPress test library (wordpress-develop $tests_ref)..."
curl -fsSL "https://github.com/WordPress/wordpress-develop/archive/refs/tags/${tests_ref}.tar.gz" \
    -o "$tmp/wordpress-develop.tar.gz"
tar -xzf "$tmp/wordpress-develop.tar.gz" -C "$tmp" \
    "wordpress-develop-${tests_ref}/tests/phpunit/includes" \
    "wordpress-develop-${tests_ref}/tests/phpunit/data"
mkdir -p "$WP_TESTS_DIR"
mv "$tmp/wordpress-develop-${tests_ref}/tests/phpunit/includes" "$WP_TESTS_DIR/"
mv "$tmp/wordpress-develop-${tests_ref}/tests/phpunit/data" "$WP_TESTS_DIR/"
echo "$tests_ref" > "$WP_TESTS_DIR/VERSION"
# wp-tests-config.php is written at runtime by prepare-env.sh (it holds DB credentials).

# ── Disciple.Tools base theme ──────────────────────────────────────────────────
# Prefer a release asset: releases ship compiled Vite assets, while a source
# archive may not.
theme_dir="$WP_BASE/wp-content/themes/disciple-tools-theme"
api="https://api.github.com/repos/${DT_THEME_REPO}/releases"
if [[ "$DT_THEME_REF" == "latest" ]]; then
    release_url="$api/latest"
else
    release_url="$api/tags/$DT_THEME_REF"
fi
auth=()
[[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: Bearer $GITHUB_TOKEN")

echo "Resolving $DT_THEME_REPO release ($DT_THEME_REF)..."
release_json=$(curl -fsSL "${auth[@]}" "$release_url" || echo '{}')
tag=$(jq -r '.tag_name // empty' <<< "$release_json")
asset_url=$(jq -r '[.assets[]? | select(.name | endswith(".zip"))][0].browser_download_url // empty' <<< "$release_json")

mkdir -p "$tmp/theme"
if [[ -n "$asset_url" ]]; then
    echo "Downloading theme release asset $tag..."
    curl -fsSL "${auth[@]}" "$asset_url" -o "$tmp/theme.zip"
elif [[ -n "$tag" ]]; then
    echo "Release $tag has no zip asset; using the source zipball."
    curl -fsSL "${auth[@]}" "https://github.com/${DT_THEME_REPO}/archive/refs/tags/${tag}.zip" -o "$tmp/theme.zip"
else
    ref="$DT_THEME_REF"
    [[ "$ref" == "latest" ]] && ref="HEAD"
    echo "No release found; using the source archive of $ref."
    curl -fsSL "${auth[@]}" "https://codeload.github.com/${DT_THEME_REPO}/zip/${ref}" -o "$tmp/theme.zip"
    tag="$ref"
fi
unzip -q "$tmp/theme.zip" -d "$tmp/theme"

# Zips usually hold a single top-level directory; a flat zip is the theme itself.
mapfile -t inner < <(find "$tmp/theme" -mindepth 1 -maxdepth 1)
if [[ ${#inner[@]} -eq 1 && -d "${inner[0]}" ]]; then
    mv "${inner[0]}" "$theme_dir"
else
    mv "$tmp/theme" "$theme_dir"
fi
[[ -f "$theme_dir/style.css" ]] || { echo "ERROR: theme archive has no style.css" >&2; exit 1; }
echo "$tag" > "$WP_BASE/.dt-theme-version"
echo "disciple-tools-theme $tag installed."

# Runtime may run as root or as the host UID (GitHub Actions); keep it writable.
chmod -R a+rwX "$WP_BASE" "$WP_TESTS_DIR"
