#!/bin/bash
# Shared defaults and helpers for every factory script.
# Source this file; do not execute it directly.
#
# Every setting here can be overridden through the environment, so the same
# scripts run unchanged in a GitHub Actions `container:` job and in a local
# `docker compose run`.

# ── Paths ──────────────────────────────────────────────────────────────────────
: "${FACTORY_HOME:=/opt/factory}"
: "${WP_BASE:=/opt/wp-base}"                 # pristine WordPress baked into the image
: "${WP_ROOT:=/var/www/html}"                # live WordPress served for E2E + PHPUnit
: "${WP_TESTS_DIR:=/opt/wp-tests-lib}"       # WordPress PHPUnit test library
# The checkout's directory name must equal the repo slug: WordPress code often
# derives slugs from basename(__DIR__), which resolves through the wp-content
# symlink to the real path. Actions checkouts already end in the repo name.
if [[ -z "${WORKSPACE:-}" ]]; then
    if [[ -n "${GITHUB_WORKSPACE:-}" ]]; then
        WORKSPACE="$GITHUB_WORKSPACE"
    else
        WORKSPACE="/workspace/${GITHUB_REPOSITORY#*/}"
    fi
fi
: "${FACTORY_STATE_DIR:=${RUNNER_TEMP:-/tmp}/factory}"   # logs, prompt, issue context

# ── Database ───────────────────────────────────────────────────────────────────
# A GitHub Actions `container:` job reaches its `services:` by service name, so
# the default `mysql` works in Actions and in docker-compose alike. Use
# 127.0.0.1 only when running the scripts directly on a runner host.
: "${DB_HOST:=mysql}"
: "${DB_NAME:=wordpress_test}"
: "${DB_USER:=root}"
: "${DB_PASS:=root}"

# ── Web server for E2E ─────────────────────────────────────────────────────────
: "${WP_PORT:=8080}"
: "${WP_URL:=http://127.0.0.1:${WP_PORT}}"
: "${WP_ADMIN_USER:=admin}"
: "${WP_ADMIN_PASS:=admin}"

# ── Labels ─────────────────────────────────────────────────────────────────────
: "${LABEL_READY:=agent-ready}"
: "${LABEL_IN_PROGRESS:=agent-in-progress}"
: "${LABEL_REVIEW:=agent-review}"
: "${LABEL_FAILED:=agent-failed}"
: "${LABEL_NEEDS_INFO:=agent-needs-info}"

# ── Behaviour ──────────────────────────────────────────────────────────────────
: "${PROJECT_TYPE:=auto}"
: "${DRY_RUN:=false}"                        # true = no push, PR, comments, or label changes
: "${BOT_SIGNATURE:=🤖 _Automated message from **dt-factory**._}"

# gh reads GH_TOKEN; Actions provides GITHUB_TOKEN.
if [[ -z "${GH_TOKEN:-}" && -n "${GITHUB_TOKEN:-}" ]]; then
    export GH_TOKEN="$GITHUB_TOKEN"
fi

export FACTORY_HOME WP_BASE WP_ROOT WP_TESTS_DIR WORKSPACE FACTORY_STATE_DIR
export DB_HOST DB_NAME DB_USER DB_PASS WP_PORT WP_URL WP_ADMIN_USER WP_ADMIN_PASS
export PROJECT_TYPE DRY_RUN

mkdir -p "$FACTORY_STATE_DIR"

# Agent-written handoff files. They live in the repo root so the agent can write
# them without leaving its working directory, and are excluded from git.
FACTORY_SUMMARY_FILE="FACTORY_SUMMARY.md"
FACTORY_QUESTIONS_FILE="FACTORY_QUESTIONS.md"

# ── Logging ────────────────────────────────────────────────────────────────────
log()  { printf '[factory %s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
warn() { log "WARNING: $*"; }
die()  { log "ERROR: $*"; exit 1; }

# Collapsible log groups in GitHub Actions; plain headers elsewhere.
group_start() {
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then echo "::group::$*"; else log "── $* ──"; fi
}
group_end() {
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then echo "::endgroup::"; fi
}

is_dry_run() { [[ "$DRY_RUN" == "true" ]]; }

# ── WordPress ──────────────────────────────────────────────────────────────────
wp() { command wp --path="$WP_ROOT" --allow-root "$@"; }

mysql_args() {
    printf '%s\n' -h "$DB_HOST" -u "$DB_USER" "-p$DB_PASS"
}

# Repo slug used as the wp-content directory name.
repo_slug() {
    if [[ -n "${GITHUB_REPOSITORY:-}" ]]; then
        echo "${GITHUB_REPOSITORY#*/}"
    else
        basename "$WORKSPACE"
    fi
}

# Resolve PROJECT_TYPE=auto to plugin or theme by inspecting the workspace.
detect_project_type() {
    local dir="${1:-$WORKSPACE}"
    if [[ "$PROJECT_TYPE" == "plugin" || "$PROJECT_TYPE" == "theme" ]]; then
        echo "$PROJECT_TYPE"
        return
    fi
    if [[ -f "$dir/style.css" ]] && grep -qiE '^[[:space:]*#@]*Theme Name:' "$dir/style.css"; then
        echo "theme"
        return
    fi
    if find "$dir" -maxdepth 1 -name '*.php' -exec grep -lE '^[[:space:]*#@]*Plugin Name:' {} + 2>/dev/null | grep -q .; then
        echo "plugin"
        return
    fi
    echo "unknown"
}

# Path where the workspace is linked inside WordPress.
wp_install_dir() {
    local type="$1" slug="$2"
    if [[ "$type" == "theme" ]]; then
        echo "$WP_ROOT/wp-content/themes/$slug"
    else
        echo "$WP_ROOT/wp-content/plugins/$slug"
    fi
}

# Start the PHP built-in server serving WP_ROOT, if not already responding.
ensure_wp_server() {
    if curl -sf --max-time 2 -o /dev/null "$WP_URL/wp-login.php"; then
        return 0
    fi
    pkill -f "php -S 0.0.0.0:${WP_PORT}" 2>/dev/null || true
    log "Starting PHP server at $WP_URL"
    nohup php -S "0.0.0.0:${WP_PORT}" -t "$WP_ROOT" "$FACTORY_HOME/scripts/router.php" \
        > "$FACTORY_STATE_DIR/php-server.log" 2>&1 &
    disown || true
    local _
    for _ in $(seq 1 30); do
        if curl -sf --max-time 2 -o /dev/null "$WP_URL/wp-login.php"; then
            return 0
        fi
        sleep 1
    done
    warn "PHP server did not respond within 30s. Server log:"
    tail -n 40 "$FACTORY_STATE_DIR/php-server.log" >&2 || true
    return 1
}

# ── GitHub ─────────────────────────────────────────────────────────────────────
gh_repo() { echo "$GITHUB_REPOSITORY"; }

run_url() {
    if [[ -n "${GITHUB_RUN_ID:-}" ]]; then
        echo "${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"
    fi
}

# Labels go through the REST endpoints; they are shared by issues and PRs.
# A label hiccup must never abort a run.
add_label() {  # <number> <label>
    is_dry_run && { log "[dry-run] add label '$2' to #$1"; return 0; }
    gh api -X POST "repos/$(gh_repo)/issues/$1/labels" -f "labels[]=$2" >/dev/null 2>&1 \
        || warn "could not add label '$2' to #$1"
}
remove_label() {  # <number> <label>  (404 when not applied is expected)
    is_dry_run && { log "[dry-run] remove label '$2' from #$1"; return 0; }
    gh api -X DELETE "repos/$(gh_repo)/issues/$1/labels/$2" >/dev/null 2>&1 || true
}
swap_label() {  # <number> <from> <to>
    add_label "$1" "$3"
    remove_label "$1" "$2"
}

ensure_labels() {
    is_dry_run && return 0
    local spec name color desc
    for spec in \
        "$LABEL_READY|0075ca|Queue this issue for the dt-factory agent" \
        "$LABEL_IN_PROGRESS|fbca04|dt-factory agent is working on this issue" \
        "$LABEL_REVIEW|0e8a16|dt-factory opened a draft PR for review" \
        "$LABEL_FAILED|d73a4a|dt-factory could not complete this issue" \
        "$LABEL_NEEDS_INFO|d93f0b|dt-factory needs clarification before it can proceed"; do
        IFS='|' read -r name color desc <<< "$spec"
        gh label create "$name" --repo "$(gh_repo)" --color "$color" --description "$desc" --force \
            >/dev/null 2>&1 || warn "could not create label '$name'"
    done
}

issue_comment() {  # <number> <body>
    if is_dry_run; then
        log "[dry-run] comment on #$1:"
        printf '%s\n' "$2" | head -n 40 >&2
        return 0
    fi
    gh issue comment "$1" --repo "$(gh_repo)" --body "$2" >/dev/null \
        || warn "could not comment on #$1"
}

# Run git with the token supplied as an HTTP header for this one command, so it
# is never written to .git/config where the agent could read it.
git_auth() {
    local basic
    basic=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')
    git -c "http.https://github.com/.extraheader=AUTHORIZATION: basic $basic" "$@"
}

# Exclude factory handoff files from git in the given repo.
exclude_factory_files() {
    local repo="$1" exclude
    exclude="$repo/.git/info/exclude"
    mkdir -p "$(dirname "$exclude")"
    local f
    for f in "$FACTORY_SUMMARY_FILE" "$FACTORY_QUESTIONS_FILE" ".factory-tmp/"; do
        grep -qxF "$f" "$exclude" 2>/dev/null || echo "$f" >> "$exclude"
    done
}
