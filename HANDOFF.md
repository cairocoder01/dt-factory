# dt-factory handoff (status as of 2026-12-03)

Built from `dt-loop-engineer/FACTORY-MIGRATION-PLAN.md`. Plan steps 1–4 are done and
verified locally. Steps 5–7 are outward-facing and waiting on the owner.

## State

- Branch `feat/initial-factory`, **not pushed**. Commits:
  - `38ce00f` Build dt-factory: containerized single-issue software factory
  - `fb61c97` Fix local workspace path and slow builds; skip DT setup wizard
- Local image `dt-factory:local` builds (about 2.5 min cached, about 3 GB).

## Verified locally

- `make smoke` passes: prepare-env and verify against `tests/fixtures/sample-plugin`, and a
  broken PHP file correctly fails `--only php-lint`.
- Plugin starter template: the browser checks pass and PHPCS catches an injected violation.
- disciple-tools-theme (develop): PHPUnit multisite passes (131 tests) and the browser checks pass.
- opencode 1.19.6 accepts the generated config: instructions, skills, 40 steps, and the bash
  deny rules. A run against an unreachable Ollama failed cleanly.
- shellcheck (warning level) and actionlint are clean.

## Not yet tested

- A real agent session solving an issue.
- `deliver.sh` pushing a branch and opening a Draft PR.
- Either workflow running on GitHub.

## Remaining steps (each needs the owner's OK and inputs)

1. **Step 5, live local run.** Pick a test repo and issue and a model API key, fill in `.env`, then:
   `ISSUE_NUMBER=<n> DRY_RUN=true docker compose run --rm factory`. Then repeat without
   DRY_RUN to test deliver.
2. **Step 6, publish.** Push `feat/initial-factory`, then open a PR or merge to `main`.
   `build-image.yml` then publishes `ghcr.io/cairocoder01/dt-factory:latest`. After the first
   publish, set the package to **Public** in GitHub Packages settings.
3. **Step 7, cloud end-to-end run.** In a test repo: copy `examples/factory.yml` to
   `.github/workflows/`, add the model key secret (plus an optional `FACTORY_TOKEN`), and label
   an issue `agent-ready`.

## Decisions that differ from the plan

- `DB_HOST=mysql` everywhere: the Actions job runs inside the container, so it reaches the
  database service by name, not `127.0.0.1`.
- opencode has no `--max-steps` flag; the limit is set with `agent.build.steps` in the config.
- Secrets are passed explicitly. `secrets: inherit` only works for callers with the same owner.
- Pushes made with `GITHUB_TOKEN` don't start PR CI. The optional `FACTORY_TOKEN` secret fixes that.
- The agent's environment has no GitHub token. It remains readable via `/proc` (see SECURITY.md).
- Kept from v1: `agent-needs-info` with FACTORY_QUESTIONS.md, model fallback, the secret scan,
  and `.factory/` hooks (`.loop-engineer/` is still read).
- The checkout directory name must equal the repo slug. Local runs use `/workspace/<repo>`;
  otherwise the DT theme loops forever in wp-admin because of `basename(__DIR__)`.
- Images are amd64-only. Apple Silicon runs them emulated, or builds locally with `docker compose build`.

## Gotchas found during the build

- The `# syntax=docker/dockerfile:1` line stalled local builds for 10–20 minutes, so it was removed.
- `pgrep -f` wait loops match their own command line. Don't use them.
- A fresh DT install redirects admin pages to the setup wizard; prepare-env sets
  `dt_setup_wizard_completed`.
