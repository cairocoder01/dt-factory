#!/bin/bash
# Smoke-test a dt-factory image without an LLM or GitHub access:
# prepare-env.sh + verify.sh against tests/fixtures/sample-plugin, then confirm
# verify.sh fails on a PHP syntax error.
#
#   ./tests/smoke-test.sh [image]     (default: dt-factory:local)
set -euo pipefail

IMAGE="${1:-dt-factory:local}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
NAME="dtf-smoke-$$"
NET="$NAME-net"

cleanup() {
    docker rm -f "$NAME-mysql" >/dev/null 2>&1 || true
    docker network rm "$NET" >/dev/null 2>&1 || true
    rm -rf "$WORK"
}
WORK=$(mktemp -d)
trap cleanup EXIT

# Fixture as a fresh git repo (verify.sh lints files changed vs. HEAD).
cp -R "$ROOT/tests/fixtures/sample-plugin/." "$WORK/"
git -C "$WORK" init -q
git -C "$WORK" -c user.name=smoke -c user.email=smoke@example.org add -A
git -C "$WORK" -c user.name=smoke -c user.email=smoke@example.org commit -qm fixture
# An uncommitted change so php-lint has something to check.
printf '<?php\n// changed by smoke test\n' > "$WORK/changed.php"
chmod -R a+rwX "$WORK"

docker network create "$NET" >/dev/null
docker run -d --name "$NAME-mysql" --network "$NET" --network-alias mysql \
    -e MYSQL_ROOT_PASSWORD=root -e MYSQL_DATABASE=wordpress_test \
    --tmpfs /var/lib/mysql mysql:8.0 >/dev/null

run() {
    docker run --rm --network "$NET" --shm-size=1g \
        -e GITHUB_REPOSITORY=example/sample-plugin \
        -e WORKSPACE=/workspace/sample-plugin -e DB_HOST=mysql \
        -v "$WORK:/workspace/sample-plugin" "$IMAGE" bash -c "$1"
}

echo "── prepare-env + verify (expect PASS)"
run '/opt/factory/scripts/prepare-env.sh && /opt/factory/scripts/verify.sh'

echo "── verify with a syntax error (expect FAIL)"
if run '/opt/factory/scripts/prepare-env.sh >/dev/null 2>&1 && printf "<?php\nfunction (\n" > /workspace/sample-plugin/broken.php && /opt/factory/scripts/verify.sh --only php-lint'; then
    echo "SMOKE TEST FAILED: verify.sh passed despite a syntax error" >&2
    exit 1
fi

echo "SMOKE TEST PASSED"
