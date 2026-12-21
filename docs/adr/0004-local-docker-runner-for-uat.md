# 0004: UAT is deployed by a local GitLab runner container

**Status.** Accepted; amended by [ADR 0007](0007-release-branches-and-shared-uat.md). The runner now also serves RC and the protected `feature/*`, `hotfix/*` and `release/*` branches and release tags. The UAT jobs are per database (`deploy-uatN`, `remove-from-uatN`, `refresh-uatN`, `etl-uatN`, `rollback-uatN`, `uat-signoff`, `resource_group: uat1` / `uat2`), and the RC jobs run on release candidate tags (`resource_group: rc`). Protected feature branches mean anyone who can push one can reach the UAT variables (runbook §8). Since M17 the same container also holds a second registration, the CI runner, for all other jobs (untagged, any ref, no UAT network, no archive, only the SQL Server service), and the gitlab.com instance runners are off: the free CI minutes ran out during the demo run.

**Context.** UAT is a container on the developer machine, which shared runners cannot reach. The deployment must be a manual, approved pipeline job from `develop`.

**Decision.**
- A `gitlab/gitlab-runner` container (pinned by digest, compose profile `runner`) uses the docker executor.
- Jobs run in the pinned CI image, attached to the `dwh-uat` network, with the deployment archive volume mounted at `/deployments`.
- The runner is a project runner: locked, protected branches only (`access_level = ref_protected`), tag `uat-local`, no untagged jobs, concurrency 1, unprivileged, an image allowlist, and no services.
- The UAT jobs (`deploy-uat`, `etl-uat`, `rollback-uat`) are manual, on `develop` only, and share `resource_group: uat`.
- Considered and not chosen: a user-level shell runner. It would need no socket mount, but jobs would run on the host toolchain, outside the pinned image.

**Consequences.**
- UAT jobs use exactly the CI toolchain, and the archive lives in a volume instead of a working copy.
- The Docker socket mount gives the runner root-equivalent access to this host. That is accepted for a personal demo machine, given the controls above.
- `gitlab-runner list` prints the runner token, so `scripts/runner.sh` never calls it.
