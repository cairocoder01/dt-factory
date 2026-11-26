#!/bin/bash
# Deterministic verification gate. Exit 0 = every check passed.
#
# Checks, in order (all run; failures are collected):
#   php-lint   php -l on PHP files changed vs. HEAD (plus untracked)
#   phpcs      vendor/bin/phpcs on the same files (repo ruleset, else WordPress)
#   phpunit    vendor/bin/phpunit in multisite mode, when the repo declares phpunit
#   e2e        headless Playwright: baseline smoke checks + repo specs in .factory/e2e/
#   repo       repo-specific scripts in .factory/verify/*.sh
#
# The agent calls this during its session and run.sh calls it again as the final
# gate. Output is concise: a PASS/FAIL line per check, plus the tail of each
# failing check's log. Full logs: $FACTORY_STATE_DIR/verify/.
#
# Options:  --only <check>[,<check>...]   run a subset (e.g. --only phpcs,phpunit)
set -uo pipefail
# shellcheck source-path=SCRIPTDIR source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"
# shellcheck source=/dev/null
[[ -f "$FACTORY_STATE_DIR/env.sh" ]] && source "$FACTORY_STATE_DIR/env.sh"

ONLY=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --only) ONLY="${2:-}"; shift 2 ;;
        --only=*) ONLY="${1#*=}"; shift ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

: "${VERIFY_TAIL_LINES:=60}"
LOG_DIR="$FACTORY_STATE_DIR/verify"
rm -rf "$LOG_DIR"
mkdir -p "$LOG_DIR"
SUMMARY="$LOG_DIR/summary.txt"
: > "$SUMMARY"

cd "$WORKSPACE" || die "WORKSPACE $WORKSPACE not found"

wanted() { [[ -z "$ONLY" || ",$ONLY," == *",$1,"* ]]; }

FAILED=()
# run_check <name> <function>
run_check() {
    local name="$1" fn="$2" log="$LOG_DIR/$1.log" rc
    wanted "$name" || return 0
    "$fn" > "$log" 2>&1
    rc=$?
    if [[ $rc -eq 0 ]]; then
        if grep -q '^SKIP:' "$log"; then
            printf 'SKIP  %-8s %s\n' "$name" "$(grep -m1 '^SKIP:' "$log" | cut -c7-)" | tee -a "$SUMMARY"
        else
            printf 'PASS  %-8s\n' "$name" | tee -a "$SUMMARY"
        fi
    else
        FAILED+=("$name")
        printf 'FAIL  %-8s (exit %d)\n' "$name" "$rc" | tee -a "$SUMMARY"
    fi
}

# PHP files changed relative to HEAD, including untracked files.
mapfile -t CHANGED_PHP < <(
    {
        git diff --name-only --diff-filter=ACMR HEAD -- '*.php' 2>/dev/null
        git ls-files --others --exclude-standard -- '*.php' 2>/dev/null
    } | sort -u | while read -r f; do [[ -f "$f" ]] && echo "$f"; done
)

check_php_lint() {
    if [[ ${#CHANGED_PHP[@]} -eq 0 ]]; then echo "SKIP: no changed PHP files"; return 0; fi
    local f fail=0
    for f in "${CHANGED_PHP[@]}"; do
        php -l "$f" >/dev/null 2>"$LOG_DIR/.lint-err" || { fail=1; echo "$f:"; cat "$LOG_DIR/.lint-err"; }
    done
    rm -f "$LOG_DIR/.lint-err"
    [[ $fail -eq 0 ]] && echo "${#CHANGED_PHP[@]} file(s) OK"
    return $fail
}

check_phpcs() {
    if [[ ${#CHANGED_PHP[@]} -eq 0 ]]; then echo "SKIP: no changed PHP files"; return 0; fi
    if [[ ! -x vendor/bin/phpcs ]]; then echo "SKIP: vendor/bin/phpcs not installed"; return 0; fi
    local cfg
    for cfg in .phpcs.xml phpcs.xml .phpcs.xml.dist phpcs.xml.dist; do
        if [[ -f "$cfg" ]]; then
            vendor/bin/phpcs -q --report=full "${CHANGED_PHP[@]}"
            return
        fi
    done
    vendor/bin/phpcs -q --report=full --standard=WordPress "${CHANGED_PHP[@]}"
}

check_phpunit() {
    if [[ ! -x vendor/bin/phpunit ]]; then
        if [[ -f composer.json ]] && grep -q '"phpunit/phpunit"' composer.json; then
            echo "phpunit is declared in composer.json but vendor/bin/phpunit is missing (composer install failed?)"
            return 1
        fi
        echo "SKIP: repo does not declare phpunit"
        return 0
    fi
    if [[ ! -f phpunit.xml && ! -f phpunit.xml.dist ]]; then
        echo "SKIP: no phpunit.xml or phpunit.xml.dist"
        return 0
    fi
    WP_TESTS_DIR="$WP_TESTS_DIR" WP_CORE_DIR="$WP_ROOT" WP_MULTISITE="${WP_MULTISITE:-1}" \
        vendor/bin/phpunit --colors=never
}

check_e2e() {
    ensure_wp_server || { echo "WordPress server is not reachable at $WP_URL"; return 1; }
    node "$FACTORY_HOME/scripts/e2e.js"
}

check_repo() {
    local dir="" script fail=0 ran=0
    for d in .factory/verify .loop-engineer/verify; do
        [[ -d "$d" ]] && { dir="$d"; break; }
    done
    if [[ -z "$dir" ]]; then echo "SKIP: no .factory/verify/ scripts"; return 0; fi
    for script in "$dir"/*.sh; do
        [[ -f "$script" ]] || continue
        ran=$((ran + 1))
        echo "── $script"
        bash "$script" || { fail=1; echo "FAILED: $script"; }
    done
    [[ $ran -eq 0 ]] && echo "SKIP: $dir has no .sh scripts"
    return $fail
}

echo "dt-factory verify — $(repo_slug) ($WORKSPACE)"
run_check php-lint check_php_lint
run_check phpcs    check_phpcs
run_check phpunit  check_phpunit
run_check e2e      check_e2e
run_check repo     check_repo

if [[ ${#FAILED[@]} -eq 0 ]]; then
    echo "VERIFY PASSED"
    exit 0
fi

for name in "${FAILED[@]}"; do
    echo ""
    echo "──────── $name (last ${VERIFY_TAIL_LINES} lines of $LOG_DIR/$name.log) ────────"
    tail -n "$VERIFY_TAIL_LINES" "$LOG_DIR/$name.log"
done
echo ""
echo "VERIFY FAILED: ${FAILED[*]}"
exit 1
