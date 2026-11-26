# Security

dt-factory runs AI-generated code against issue text that anyone who can open an issue can
write. This is the threat model and what limits each risk.

## Credentials in the container

| Credential | Scope | Visible to the agent? |
| --- | --- | --- |
| `GITHUB_TOKEN` | The calling repo only: contents, issues, pull-requests write; expires when the job ends | Removed from the agent's environment and kept out of `.git/config` (see residual risk) |
| `FACTORY_TOKEN` (optional PAT) | Whatever you grant it | Same as above |
| Model API key | Model provider | Yes: opencode needs it |
| `DB_*` | Throwaway MySQL service | Yes |

## Prompt injection through issue content

- Only users with triage access or above can apply labels, so only they can start a run.
  Read an issue from an outside contributor before labeling it `agent-ready`.
- The prompt marks the issue as untrusted input, forbids printing credentials, sending data
  out, or touching files outside the repo, and tells the agent to stop and ask instead.
- opencode's `question` tool is denied, and `git commit/push/checkout/reset/rebase` and
  `gh` are denied for its bash tool; the factory does all git and GitHub work itself.
- The checkout uses `persist-credentials: false`, and `deliver.sh` passes the token as a
  one-off HTTP header, so `.git/config` never holds it. `execute.sh` strips `GITHUB_TOKEN`,
  `GH_TOKEN`, `FACTORY_TOKEN`, and the Actions runtime tokens from opencode's environment.
- After the session, files changed under `/var/www/html` or `/opt/factory` are reported.

**Residual risk:** the agent runs as the same user as `run.sh`, so a determined injection
could read the token from a parent process's `/proc/<pid>/environ`. The token is limited to
the one repository and expires with the job, and every result is a Draft PR that a person
must review. Do not give `FACTORY_TOKEN` more scope than one repository needs.

## Secrets written into the code

`deliver.sh` searches the staged diff for the exact values of the GitHub token, model API
keys, and `DB_PASS`, and refuses to commit if one appears. It does not catch encoded or
split values.

## Destructive changes

The agent's instructions forbid dropping tables, renaming field keys or post types, and
removing tests. The database is a throwaway service. Nothing reaches a default branch
without a human approving and merging the Draft PR.

## Reporting a vulnerability

Use GitHub's private vulnerability reporting on this repository, or contact the maintainer
directly. Please do not open a public issue with exploit details.
