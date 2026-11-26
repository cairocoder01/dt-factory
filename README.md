# dt-factory

A containerized software factory for Disciple.Tools plugins and themes. Label an issue
`agent-ready` and a GitHub Actions job:

1. starts `ghcr.io/cairocoder01/dt-factory` (Ubuntu 24.04 with PHP 8.3, WordPress,
   WP-CLI, the PHPUnit test library, disciple-tools-theme, Playwright, and
   [opencode](https://opencode.ai)) next to a MySQL service,
2. links the repository into a fresh WordPress site and activates it,
3. runs one opencode session that resolves the issue and calls `verify.sh` (PHP lint,
   PHPCS, PHPUnit, Playwright) until it passes,
4. runs `verify.sh` once more as a gate, then opens a **Draft PR** that closes the issue.

The same image runs locally with `docker compose`, including against a local Ollama model.

It replaces [dt-loop-engineer](https://github.com/cairocoder01/dt-loop-engineer)'s polling
daemon, bash retry loop, and `BLUEPRINT.md` handoffs (see
`FACTORY-MIGRATION-PLAN.md` in that repo).

## Adopting it in a repository

1. Copy [`examples/factory.yml`](examples/factory.yml) to `.github/workflows/factory.yml`.
2. Add a repository secret for your model provider: `GEMINI_API_KEY` (default model),
   `ANTHROPIC_API_KEY`, or `OPENAI_API_KEY`.
3. Open a well-scoped issue and apply the `agent-ready` label.

The other labels are created on the first run.

| Label | Meaning |
| --- | --- |
| `agent-ready` | Queue the issue (the trigger) |
| `agent-in-progress` | A run is working on it |
| `agent-review` | A Draft PR is open for review |
| `agent-needs-info` | The agent posted questions; answer them and re-apply `agent-ready` |
| `agent-failed` | The run failed; the issue comment has the reason and a log excerpt |

Re-applying `agent-ready` re-runs the issue and force-updates `factory/issue-<N>`.

### Reusable workflow inputs

| Input | Default | Notes |
| --- | --- | --- |
| `issue-number` | required | |
| `project-type` | `auto` | `plugin`, `theme`, or `auto` (a `style.css` with `Theme Name:` → theme) |
| `agent-model` | `google/gemini-2.5-pro` | Any opencode `provider/model` |
| `fallback-models` | | Comma-separated, tried on rate-limit / timeout / connection errors |
| `max-steps` | `40` | Hard ceiling on agent steps, to bound token spend |
| `base-branch` | default branch | Branch to start from and target with the PR |
| `timeout-minutes` | `60` | Job timeout; the agent gets this minus 12 minutes |
| `image` | `ghcr.io/cairocoder01/dt-factory:latest` | Pin a `sha-…` or version tag for stability |
| `dry-run` | `false` | Everything except push, PR, comments, and labels |

Secrets: `GEMINI_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, and optional
`FACTORY_TOKEN`. `secrets: inherit` only works when the caller has the same owner as this
repository; otherwise pass secrets explicitly as in the example.

**PR checks:** GitHub does not start workflows for pushes made with the default
`GITHUB_TOKEN`, so the Draft PR will not run your CI until someone pushes to it or
closes and reopens it. Pass a `FACTORY_TOKEN` (fine-grained PAT with contents, issues,
and pull-requests write) if you want CI to run automatically.

## Per-repository customization

| Path in the target repo | Effect |
| --- | --- |
| `AGENTS.md` (or `CLAUDE.md`) | Loaded by opencode; overrides the factory's base instructions |
| `.factory/setup.sh` | Runs after WordPress is installed and the repo is activated (seed data, extra plugins) |
| `.factory/verify/*.sh` | Extra checks run by `verify.sh`, e.g. `npm run lint` |
| `.factory/e2e/*.js` | Playwright specs: `module.exports.run = async (page, baseUrl, ctx) => {}` |

`.loop-engineer/verify/` and `.loop-engineer/e2e/` from dt-loop-engineer are still read.

## What `verify.sh` checks

| Check | Runs when |
| --- | --- |
| `php-lint` | `php -l` on PHP files changed vs. `HEAD` (plus untracked) |
| `phpcs` | `vendor/bin/phpcs` exists; changed files only, repo ruleset or `WordPress` |
| `phpunit` | The repo declares `phpunit/phpunit`; runs with `WP_MULTISITE=1` |
| `e2e` | Always: front page, admin login, no PHP fatals in the debug log, plus `.factory/e2e/` specs |
| `repo` | `.factory/verify/*.sh` exists |

Output is one `PASS` / `FAIL` / `SKIP` line per check plus the tail of each failing log.
Use `--only phpcs,phpunit` to run a subset.

## Running locally

```bash
cp .env.example .env          # GITHUB_TOKEN, GITHUB_REPOSITORY, a model key
docker compose build          # or use the published image
ISSUE_NUMBER=12 DRY_RUN=true docker compose run --rm factory
```

The repository is cloned into the `workspace` volume and reset to the base branch on each
run. Logs, the prompt, and verify output land in `./logs/`. With `DRY_RUN=true` the change
is committed locally on `factory/issue-<N>` but nothing is pushed or posted.

Other commands:

```bash
make smoke                                  # prepare-env + verify against a fixture plugin (no LLM)
docker compose run --rm factory bash        # shell in the container
docker compose --profile ollama up -d ollama  # local model; set OLLAMA_HOST=http://ollama:11434
```

## Environment contract (`run.sh`)

| Variable | Default | Description |
| --- | --- | --- |
| `GITHUB_TOKEN` | required | `gh` and `git push` (`GH_TOKEN` also accepted) |
| `GITHUB_REPOSITORY` | required | `owner/repo` |
| `ISSUE_NUMBER` | required | Issue to resolve |
| `PROJECT_TYPE` | `auto` | `plugin`, `theme`, or `auto` |
| `BASE_BRANCH` | repo default branch | |
| `AGENT_MODEL` | `google/gemini-2.5-pro` | opencode `provider/model` |
| `AGENT_FALLBACK_MODELS` | | Comma-separated fallbacks |
| `GEMINI_API_KEY` / `ANTHROPIC_API_KEY` / `OPENAI_API_KEY` | | The one matching `AGENT_MODEL` |
| `OLLAMA_HOST` | | For `ollama/*` models, e.g. `http://host.docker.internal:11434` |
| `MAX_STEPS` | `40` | opencode `agent.build.steps` |
| `AGENT_TIMEOUT` | `3000` | Seconds; `0` disables |
| `DB_HOST` / `DB_NAME` / `DB_USER` / `DB_PASS` | `mysql` / `wordpress_test` / `root` / `root` | Test database |
| `WORKSPACE` | `$GITHUB_WORKSPACE` or `/workspace/<repo>` | Repo checkout, cloned if missing. Its directory name must match the repo slug |
| `DRY_RUN` | `false` | No push, PR, comments, or labels |
| `WP_OPTIONS_FILE` | | `KEY=VALUE` file written to `wp_options` (API keys a plugin needs) |

`DB_HOST=mysql` works both in Actions `container:` jobs (services are reachable by name)
and in docker compose. Use `127.0.0.1` only when running the scripts directly on a host.

## Repository layout

```text
.github/workflows/
  build-image.yml        lint, build, smoke test, publish to ghcr.io (weekly rebuild)
  reusable-factory.yml   workflow_call entry point for target repos
factory/                 copied to /opt/factory in the image
  run.sh                 single-issue orchestrator (container CMD)
  AGENTS.base.md         ambient agent instructions (repo AGENTS.md overrides)
  bootstrap/install-wp.sh  build time: WordPress, test library, disciple-tools-theme → /opt/wp-base
  scripts/
    prepare-env.sh       runtime: DB reset, wp-config, install, link + activate workspace
    execute.sh           opencode config + prompt, headless session, model fallback
    verify.sh            php -l, PHPCS, PHPUnit, Playwright, repo checks
    deliver.sh           secret scan, commit, push, Draft PR, labels
    e2e.js               Playwright baseline + .factory/e2e specs
    router.php           rewrite router for PHP's built-in server
    lib/common.sh        defaults and helpers
  skills/                opencode skills (DT coding standards, E2E testing)
tests/                   smoke test and fixture plugin
examples/factory.yml     caller workflow for target repos
```

## Publishing the image

`build-image.yml` pushes `:latest` and `:sha-<short>` on every push to `main`, and
`:<version>` for `v*` tags. After the first publish, set the package's visibility to
**Public** (GitHub → Packages → dt-factory → Package settings) so other repositories can
pull it without credentials.

See [SECURITY.md](SECURITY.md) for the threat model.
