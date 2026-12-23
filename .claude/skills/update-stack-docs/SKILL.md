---
name: update-stack-docs
description: Refresh this repository's stack documentation (component inventory, architecture overview, C4 diagrams, dependency guide, READMEs) from the live MicroK8s cluster and the repository. Use when asked to update or check the docs, or after a deploy, upgrade, or stack change.
---

# Update stack docs

## Steps

1. From the repository root run `./.claude/skills/update-stack-docs/collect.sh`. It is read-only. Save the output to the scratchpad if it is large.
2. Run `git log --oneline -20` and `git status` to see what changed since the inventory's snapshot date.
3. Compare each document below with the output and the repository, and fix what differs.

| Document | Check |
| --- | --- |
| `docs/component_inventory.md` | Snapshot date; Helm chart, app version, revision; MicroK8s version and hold; addons; every workload, replicas, images; mutable-tag digests; CronJob schedules; storage; routes; repository-only stacks |
| `docs/overview.md` | Cluster version; application path table; differences between scripts and live state |
| `docs/c4/*.puml` | Components, images, relationships |
| `docs/dependencies.md` | Tools used by changed scripts and Dockerfiles; which stacks are deployed |
| `docs/README.md`, `README.md` | Links resolve; feature list matches what is deployed |
| `infrastruture/README.md`, stack `README.md` files | Versions, commands, schedules, variables match scripts and `.env.sample` |
| `*/UPGRADE_PLAN.md`, `docs/*plan*.md` | Status line only |

4. Check relative Markdown links and run `git diff --check`.
5. Report what changed, what could not be verified, and any script or manifest that disagrees with the live cluster.

## Rules

- Document what is observed. Keep "desired in repository" and "running live" distinct.
- Never read, print, or copy `.env` files, Secrets, `secrets/` directories, or `values/grafana-values.yaml` credentials.
- Leave dated records (incidents, status, validation, cutover notes, reviews, executed plans) as written; add a status line if one would mislead.
- Change documentation only. Report script or manifest drift instead of fixing it.
- Do not change the cluster. Do not commit unless asked.
- Keep the `infrastruture/` and `keyclock/` spellings.
- Do not infer that a repository directory is deployed.
