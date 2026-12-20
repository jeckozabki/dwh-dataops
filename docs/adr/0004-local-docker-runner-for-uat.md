# 0004: UAT is deployed by a local GitLab runner container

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
