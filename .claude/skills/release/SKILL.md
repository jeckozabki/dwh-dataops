---
name: release
description: Run a release - readiness and release cut (release/X.Y and the next version on develop), release candidate tags vX.Y.Z-rc.N and their package, fixes and dropped features on the release branch, the final tag vX.Y.Z that promotes the accepted candidate's package, the merge back into develop, and hotfixes. Use when asked to cut, tag, release, package or hotfix a version.
---

# Releasing

Production is never deployed by CI. A release is a release branch, a candidate tested on RC, a final tag on the accepted candidate's commit, and the package that candidate's pipeline built, promoted unchanged. Steps and reasons: `docs/release-process.md`; branching: ADR 0007.

**Approval gates.** Ask for each, naming the branch or tag: pushing `release/X.Y` and `chore/start-*`, each tag (`rc.N` and final), each MR merge (normally by the user), every RC job (the `deploy-rc` skill). Never move or delete a pushed tag.

## Steps
1. **Readiness:**
   ```bash
   git fetch origin
   make release-cut-check RELEASE=0.4
   ```
   Report: merged features (in the release), targeted but not merged (left out), held features with their dependencies and dates, branches without a record. A failure (a merged feature that targets another release) is resolved before the cut: re-target its record, or revert its merge on develop.
2. **Cut** (local; nothing is pushed): `make release-cut RELEASE=0.4` creates `release/0.4` (DacVersion 0.4.0, `docs/releases/v0.4.0.md`, records removed, trailer `Release-Cut: 0.4`) and `chore/start-0.5` (DacVersion 0.5.0). Show both, then push after approval; open the MR `chore/start-0.5` → develop.
3. **Candidate:** `git tag -a v0.4.0-rc.1 origin/release/0.4 -m "Release candidate 0.4.0-rc.1"`, push after approval. The tag must equal `DacVersion`. `release-package` builds the package against the previous release (by semver) and uploads it as `DwhDemo/0.4.0-rc.1`.
4. **RC:** the `deploy-rc` skill (`rc-deploy` → `rc-verify` → `rc-rehearse` → `rc-signoff`).
5. **Defect on RC:** reject the candidate (`rollback-rc`), fix by MR into `release/0.4`, tag `rc.2`, repeat 3–4.
   **Dropping a feature:** revert its merge commit on `release/0.4` with the trailer `Dropped-Feature: feature/<branch>`; after the merge back, revert the revert on develop.
6. **Release:** `git tag -a v0.4.0 'v0.4.0-rc.2^{commit}' -m "Release 0.4.0"`, push after approval. `release-promote` verifies the candidate's package (checksums, commit) and publishes it with `promotion.json` (`"rebuilt": false`). It fails if no candidate is on that commit.
7. **Merge back:** `chore/merge-back-0.4` from `origin/develop`, `git merge --no-ff origin/release/0.4`, push, MR into develop (an MR straight from `release/0.4` is blocked by semi-linear merges, and the release branch is never rebased). `make merge-back-check` (and the `merge-back-check` job) lists fixes missing from develop and drops still to undo. On a `DacVersion` conflict (after a hotfix), keep develop's.
8. **Report:** the tag, the previous release, the classification (call out `irreversible` for the production change board), the package link, the release notes, held features carried to the next release.

## Hotfix
`hotfix/<id>-<slug>` from the release tag, `DacVersion` set to the patch version (0.4.1) on the hotfix, MR into `release/0.4`, tag `v0.4.1-rc.1`. RC must be at 0.4.0, and reconciliation compares with 0.4.0's report. Then steps 4, 6 and 7.

## Never
Tag a commit that has not been through RC as a final release; rebuild a package for the final tag; deploy to production; cut while a merged feature targets another release; push to `main` (frozen).
