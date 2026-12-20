---
name: release
description: Cut a release after UAT sign-off - merge develop into main through an MR, tag vX.Y.Z on main, and collect the release package (dacpac, forward and rollback scripts vs the previous tag) from the tag pipeline. Use when asked to release, tag or package a version for production.
---

# Releasing

Production is never deployed by CI. A release is a reviewed `main` commit, a `vX.Y.Z` tag, and the release package the tag pipeline builds. A person deploys it, following the same rules as `deploy.sh`.

**Approval gates:** the MR `develop` → `main`, its merge (by the user), and **creating and pushing the tag**. Ask for each.

## Steps
1. **Preconditions:**
   - The UAT deployment of the release candidate succeeded and was signed off.
   - `make deploy-history` shows it as the current UAT version.
   - The latest `develop` pipeline is green.
2. **Version:** the tag `vX.Y.Z` matches `<DacVersion>` of the release commit, so the package and the deployment history agree. Check:
   ```bash
   grep DacVersion src/sql/DwhDemo/DwhDemo.sqlproj
   ```
3. **MR `develop` → `main`:**
   ```bash
   glab mr create --source-branch develop --target-branch main --title "Release vX.Y.Z"
   ```
   The user merges it.
4. **Tag** on the merged `main` commit, after approval:
   ```bash
   git fetch origin
   git tag -a vX.Y.Z origin/main -m "Release vX.Y.Z"
   git push origin vX.Y.Z
   ```
5. **Tag pipeline:** the jobs `lint`, `unit`, `build` and `integration` run, then `release-package`. Download its artifact `release/DwhDemo-vX.Y.Z/`:
   - `DwhDemo.dacpac`, `AdventureWorksSource.dacpac`;
   - `forward.sql`, `deploy-report.xml`, `classification.json`: changes since the previous tag;
   - `rollback.sql`, `rollback-report.xml`, `rollback-discards.json`;
   - `release.json`, `SHA256SUMS`.
6. **Report:**
   - the tag and the version;
   - the previous release;
   - the classification (reversible or irreversible);
   - the artifact link.

   An irreversible classification must be called out explicitly for the production change board.

## Never
Move or delete a pushed tag, or tag a commit that has not been through UAT.
