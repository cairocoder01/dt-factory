#!/bin/bash
# dt-factory entrypoint: resolve ONE GitHub issue and exit.
#
#   validate → fetch issue → prepare-env → execute (agent) → verify gate → deliver
#
# Runs identically in a GitHub Actions `container:` job and in
# `docker compose run factory`. See README.md for the environment contract.
#
# Exit codes: 0 delivered (or needs-info posted), 1 failure.
set -euo pipefail
FACTORY_HOME="${FACTORY_HOME:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
# shellcheck source=scripts/lib/common.sh
source "$FACTORY_HOME/scripts/lib/common.sh"
SCRIPTS="$FACTORY_HOME/scripts"

# ── 1. Validate inputs ─────────────────────────────────────────────────────────
[[ -n "${GH_TOKEN:-}" ]] || die "GITHUB_TOKEN (or GH_TOKEN) is required"
[[ "${GITHUB_REPOSITORY:-}" =~ ^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$ ]] \
    || die "GITHUB_REPOSITORY must be owner/repo (got '${GITHUB_REPOSITORY:-}')"
[[ "${ISSUE_NUMBER:-}" =~ ^[0-9]+$ ]] || die "ISSUE_NUMBER must be numeric (got '${ISSUE_NUMBER:-}')"
[[ "$PROJECT_TYPE" =~ ^(auto|plugin|theme)$ ]] || die "PROJECT_TYPE must be auto, plugin, or theme"
[[ "${MAX_STEPS:-40}" =~ ^[0-9]+$ ]] || die "MAX_STEPS must be an integer"
export GITHUB_REPOSITORY ISSUE_NUMBER
: "${AGENT_MODEL:=google/gemini-2.5-pro}"
# In Actions, leave ~12 minutes of the job timeout for setup, verify, and delivery.
if [[ -z "${AGENT_TIMEOUT:-}" && "${JOB_TIMEOUT_MINUTES:-}" =~ ^[0-9]+$ ]]; then
    AGENT_TIMEOUT=$(( (JOB_TIMEOUT_MINUTES - 12) * 60 ))
    (( AGENT_TIMEOUT < 300 )) && AGENT_TIMEOUT=300
fi
: "${AGENT_TIMEOUT:=3000}"
export AGENT_MODEL AGENT_TIMEOUT

log "dt-factory: $GITHUB_REPOSITORY#$ISSUE_NUMBER (model $AGENT_MODEL)"
is_dry_run && log "DRY_RUN=true: no pushes, PRs, comments, or label changes"

# ── Failure handling ───────────────────────────────────────────────────────────
# Any unexpected exit after the issue is claimed marks it agent-failed with a
# diagnostic comment. Expected outcomes set HANDLED=true before exiting.
HANDLED=false
CLAIMED=false
fail_issue() {  # <headline> <details-file-or-empty>
    local headline="$1" details="${2:-}" body link
    link=$(run_url)
    body="${BOT_SIGNATURE}

**dt-factory could not complete this issue.** ${headline}"
    [[ -n "$link" ]] && body="${body}

Run log: ${link}"
    if [[ -n "$details" && -s "$details" ]]; then
        body="${body}

<details><summary>Details</summary>

\`\`\`
$(tail -n 80 "$details" | cut -c1-400)
\`\`\`
</details>"
    fi
    issue_comment "$ISSUE_NUMBER" "$body"
    swap_label "$ISSUE_NUMBER" "$LABEL_IN_PROGRESS" "$LABEL_FAILED"
    remove_label "$ISSUE_NUMBER" "$LABEL_READY"
}
on_exit() {
    local rc=$?
    if [[ $rc -ne 0 && "$HANDLED" != "true" && "$CLAIMED" == "true" ]]; then
        fail_issue "The run stopped unexpectedly (exit $rc) before a PR could be opened." ""
    fi
}
trap on_exit EXIT

# ── 2. Fetch issue and claim it ────────────────────────────────────────────────
ISSUE_JSON="$FACTORY_STATE_DIR/issue.json"
gh issue view "$ISSUE_NUMBER" --repo "$GITHUB_REPOSITORY" \
    --json number,title,body,labels,comments,state,url > "$ISSUE_JSON" \
    || die "could not read issue #$ISSUE_NUMBER in $GITHUB_REPOSITORY"
[[ "$(jq -r .state "$ISSUE_JSON")" == "OPEN" ]] || { log "Issue #$ISSUE_NUMBER is not open — nothing to do."; exit 0; }
log "Issue: $(jq -r .title "$ISSUE_JSON")"

ensure_labels
swap_label "$ISSUE_NUMBER" "$LABEL_READY" "$LABEL_IN_PROGRESS"
remove_label "$ISSUE_NUMBER" "$LABEL_FAILED"
remove_label "$ISSUE_NUMBER" "$LABEL_NEEDS_INFO"
CLAIMED=true

# ── Workspace ──────────────────────────────────────────────────────────────────
# In Actions the caller has already checked out the repo into GITHUB_WORKSPACE.
# Locally (docker compose) the workspace is an empty volume: clone into it.
if [[ ! -d "$WORKSPACE/.git" ]]; then
    group_start "Clone $GITHUB_REPOSITORY"
    mkdir -p "$WORKSPACE"
    git_auth clone -q "https://github.com/${GITHUB_REPOSITORY}.git" "$WORKSPACE"
    group_end
fi
if [[ -z "${BASE_BRANCH:-}" ]]; then
    BASE_BRANCH=$(gh repo view "$GITHUB_REPOSITORY" --json defaultBranchRef --jq .defaultBranchRef.name)
fi
[[ "$BASE_BRANCH" =~ ^[A-Za-z0-9._/-]+$ ]] || die "invalid BASE_BRANCH '$BASE_BRANCH'"
# A reused local clone (docker compose volume) is reset to a pristine base branch.
if [[ "${FACTORY_RESET_WORKSPACE:-false}" == "true" ]]; then
    git_auth -C "$WORKSPACE" fetch -q origin "+refs/heads/${BASE_BRANCH}:refs/remotes/origin/${BASE_BRANCH}"
    git -C "$WORKSPACE" checkout -q --force -B "$BASE_BRANCH" "origin/$BASE_BRANCH"
    git -C "$WORKSPACE" clean -fdq
fi
export BASE_BRANCH
[[ -z "$(git -C "$WORKSPACE" status --porcelain)" ]] || die "workspace $WORKSPACE has uncommitted changes before the agent started"
log "Workspace: $WORKSPACE (base branch $BASE_BRANCH @ $(git -C "$WORKSPACE" rev-parse --short HEAD))"

# ── 3. Prepare environment ─────────────────────────────────────────────────────
PREP_LOG="$FACTORY_STATE_DIR/prepare-env.log"
if ! bash "$SCRIPTS/prepare-env.sh" 2>&1 | tee "$PREP_LOG"; then
    HANDLED=true
    fail_issue "Environment preparation failed (WordPress/database setup)." "$PREP_LOG"
    exit 1
fi

# Dependency installs can leave files behind (e.g. a new composer.lock). Keep them
# out of the agent's diff: exclude new untracked files, restore modified ones.
while IFS= read -r line; do
    path="${line:3}"
    case "${line:0:2}" in
        '??') echo "/${path}" >> "$WORKSPACE/.git/info/exclude"; log "Excluding setup artifact: $path" ;;
        *)    git -C "$WORKSPACE" checkout -q -- "$path" 2>/dev/null && log "Restored setup-modified file: $path" ;;
    esac
done < <(git -C "$WORKSPACE" status --porcelain --untracked-files=normal)

# ── 4/5. Run the agent ─────────────────────────────────────────────────────────
agent_rc=0
bash "$SCRIPTS/execute.sh" || agent_rc=$?

# ── Agent asked for clarification ──────────────────────────────────────────────
if [[ -s "$WORKSPACE/$FACTORY_QUESTIONS_FILE" ]]; then
    HANDLED=true
    questions=$(head -c 6000 "$WORKSPACE/$FACTORY_QUESTIONS_FILE")
    issue_comment "$ISSUE_NUMBER" "${BOT_SIGNATURE}

**dt-factory needs more information before it can work on this issue.**

${questions}

Reply in a comment, then re-apply the \`${LABEL_READY}\` label."
    swap_label "$ISSUE_NUMBER" "$LABEL_IN_PROGRESS" "$LABEL_NEEDS_INFO"
    remove_label "$ISSUE_NUMBER" "$LABEL_READY"
    log "Agent requested clarification; posted questions to the issue."
    exit 0
fi

if [[ -z "$(git -C "$WORKSPACE" status --porcelain)" ]]; then
    HANDLED=true
    fail_issue "The agent finished (exit $agent_rc) without changing any files." "$FACTORY_STATE_DIR/agent.log"
    exit 1
fi

# ── 6. Final verification gate ─────────────────────────────────────────────────
group_start "Final verification gate"
VERIFY_LOG="$FACTORY_STATE_DIR/verify-final.log"
verify_rc=0
bash "$SCRIPTS/verify.sh" > "$VERIFY_LOG" 2>&1 || verify_rc=$?
cat "$VERIFY_LOG"
group_end
if [[ $verify_rc -ne 0 ]]; then
    HANDLED=true
    reason="Verification failed after the agent finished"
    [[ $agent_rc -eq 124 ]] && reason="$reason (the agent hit its ${AGENT_TIMEOUT:-3000}s time limit)"
    fail_issue "${reason}, so no PR was opened." "$VERIFY_LOG"
    exit 1
fi

# ── 7. Deliver ─────────────────────────────────────────────────────────────────
deliver_rc=0
bash "$SCRIPTS/deliver.sh" || deliver_rc=$?
case $deliver_rc in
    0) HANDLED=true; log "Done." ;;
    3) HANDLED=true; fail_issue "There were no changes to deliver." ""; exit 1 ;;
    4) HANDLED=true; fail_issue "A credential value was found in the agent's changes; delivery was blocked." ""; exit 1 ;;
    *) HANDLED=true; fail_issue "Delivery (push / pull request) failed." ""; exit 1 ;;
esac
