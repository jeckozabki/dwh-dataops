# Project Brief: SQL Server DWH DataOps Demonstrator

## 1. Project objective

Build a complete, working demonstration of modern DataOps practices for a Microsoft SQL Server data warehouse.

The project must demonstrate how a database development team can use Git, SQL Database Projects, automated testing, CI/CD and AI coding agents to manage warehouse development and deployment.

Claude Code is the primary AI development agent.

This is a personal learning and demonstration project. It must be portable to a future corporate environment.

## 2. Development environment

- Operating system: Linux
- IDE: Visual Studio Code
- Source control: GitLab.com private project
- Database: Microsoft SQL Server 2022 Developer Edition in Docker
- Database deployment: SQL Database Projects and SqlPackage/DACPAC
- ETL: T-SQL stored procedures
- Orchestration: Python
- Testing: pytest and SQL integration tests
- SQL quality: SQLFluff
- CI/CD: GitLab CI/CD

Do not introduce Kubernetes, Airflow, cloud infrastructure or additional platforms unless explicitly approved.

## 3. Sample data

Use Microsoft's AdventureWorks sample databases.

- AdventureWorks: OLTP source.
- AdventureWorksDW: reference warehouse.

Create a separate project-owned database named DwhDemo.

Do not modify the Microsoft sample databases.

Do not commit database backup files to Git.

Provide reproducible setup and restore instructions.

## 4. Target architecture

Implement the following logical architecture:

1. AdventureWorks OLTP source.
2. Staging and warehouse transformations.
3. SQL Server warehouse database.
4. SQL Database Project containing version-controlled database objects.
5. Python ETL runner.
6. Automated SQL and Python testing.
7. DACPAC build and deployment.
8. GitLab CI/CD pipeline.
9. Shared UAT environments (UAT 1 and UAT 2), where several features are tested at the same time, and a release-candidate (RC) environment.
10. Release process: release branches, release candidates and release packages.
11. Rollback, recovery and release documentation.

## 5. Business demonstration scenario

Implement a product and internet sales warehouse workload.

The demonstration must:

- Extract product, category and sales information from AdventureWorks.
- Build a product category dimension.
- Build or update the product dimension.
- Load a representative internet sales fact dataset.
- Track ETL execution using batch IDs, timestamps, status and row counts.
- Support safe reruns of ETL batches.
- Include data-quality checks.

The warehouse should use clear surrogate-key and business-key conventions.

## 6. Database engineering requirements

Use an SDK-style SQL Database Project.

Organize database objects into folders for:

- Tables
- Views
- Stored procedures
- Functions
- Schemas
- Security

The project must compile and generate a DACPAC.

Do not suppress compilation errors indiscriminately.

Do not delete database objects simply to make the project build.

Use explicit schemas, deterministic object names and appropriate constraints.

## 7. ETL requirements

Use T-SQL for transformations and Python for orchestration.

The Python runner must:

- Connect to SQL Server using configurable environment variables.
- Execute transformation procedures in the correct order.
- Capture execution results.
- Return a non-zero exit code on failure.
- Support repeatable execution.
- Avoid storing credentials in source code.

## 8. Testing requirements

Implement:

- SQL project compilation.
- SQL linting.
- Python static checks.
- Python unit tests.
- Database integration tests.
- Data-quality tests.
- Deployment smoke tests.

Data-quality tests must include:

- Duplicate business-key detection.
- Null-key detection.
- Referential integrity.
- Sales reconciliation.

Tests must be repeatable and use deterministic fixtures where possible.

## 9. GitLab workflow and release process

The workflow follows the team's ways of working: one long-lived branch, features developed in parallel and tested together in shared UAT databases, each feature accepted on its own before it is merged, releases whose dates may be coordinated with upstream and downstream teams, and releases tested on a release-candidate database.

### 9.1 Branching model

- **develop**: the only long-lived branch and the default branch. It contains only features that passed acceptance, so it is always releasable. A feature that must not reach production before a coordinated date stays unmerged until its target release (§9.5).
- **feature/<id>-<slug>**: created from develop, one feature per branch, kept short-lived. The merge request targets develop.
- **release/X.Y**: created from develop when a release is cut. After the cut it receives only fixes for that release.
- **hotfix/<id>-<slug>**: created from a release branch at a release tag. The merge request targets that release branch.
- **Tags**, on release branches only: `vX.Y.Z-rc.N` for release candidates, `vX.Y.Z` for accepted releases.
- **main** is retired: it stays read-only as the history up to v0.3.1 and receives no new commits.

Rules:

- **Rebase before merge.** Merge requests use a merge commit with semi-linear history: a branch must be up to date with its target before it is merged. The commit that was accepted is then exactly the commit that is merged, and each feature lands as one merge commit that can be reverted as a unit.
- **Fixes flow back.** Every change merged into a release branch is merged back into develop, and into any newer release branch, before the release is closed. The pipeline reports release commits that are missing from develop.
- **Versions are set at release time.** Feature branches do not change `DacVersion`. The version is set when the release branch is cut, so parallel features do not conflict on it.

### 9.2 Feature lifecycle

1. Create the feature branch from develop. Record the feature's target release and its dependencies in the repository (§9.5).
2. The merge request pipeline validates the code, builds the dacpac, runs the CI tests on a disposable SQL Server, and reports the feature's change set and overlaps (§9.4).
3. A manual job deploys the feature to a shared UAT database (UAT 1 or UAT 2), as part of that database's composition (§9.3). Every deployment follows §10: deployment report, rollback script, history.
4. An ETL batch is run in UAT and the data-quality checks must pass.
5. A change to documentation only (docs, site, feature records) skips the tests, and steps 3 to 5: there is nothing to accept in UAT. Otherwise, acceptance is recorded with a manual sign-off job. The sign-off is valid only for the feature commit in the composition currently deployed in its UAT database.
6. The merge request can be merged only when the pipeline is green, the sign-off matches the head commit, the branch is up to date with develop, and the target release allows the merge (§9.5). If develop moved after the sign-off, the branch is rebased and redeployed to UAT. Acceptance is repeated when the overlap report shows shared objects with the changes merged in the meantime, or with other features changed in the same UAT database since the sign-off. Otherwise a passing smoke test and ETL batch are enough.
7. After the merge, the feature reaches UAT through develop, and no clean-up is needed. A feature that is abandoned or rejected is removed from its UAT database by a manual job (§9.3).

### 9.3 Shared UAT environments

The team tests features in two shared UAT databases, UAT 1 and UAT 2. Several features are deployed to the same database and tested at the same time. UAT databases are never restored or reset between features: that is too slow, and other features are still under test in them. The one exception is a refresh of the data from production (below).

- **Composition.** The state of a UAT database is its composition: the current develop, plus the features under test in it, each at a recorded commit. A UAT deployment always builds and deploys the whole composition as one dacpac. It never deploys a single feature's dacpac. A dacpac describes the whole database, so deploying one feature's dacpac would remove or revert the other features under test.
- **Recorded with each deployment.** The develop commit and each feature commit are recorded in the deployment history and archive. Deploying a feature updates only that feature's commit. The other features stay at the commits already deployed.
- **Joining and leaving.** A feature joins a UAT database on its first deployment there, and is updated by redeploying. It leaves when it is merged into develop, because it then arrives through develop. It also leaves when a manual job removes it. Removing a feature drops its objects. If that loses data, the deployment is classified as irreversible and needs approval, like any other (§10).
- **Develop moves on.** After a merge into develop, the next deployment to each UAT database brings in the new develop. The change is usually small, because the merged feature was already there.
- **Conflicts.** If the features of a composition cannot be merged together in Git, or do not build together, the deployment stops and reports the conflicting features. They must be coordinated: one is rebased onto the other, or moved to the other UAT database.
- **Restored from production.** From time to time, at the team's request, the DBA team restores one UAT database from a production backup, to get recent data. The team cannot do this itself. Afterwards a manual job checks that the copy equals a production release, registers it, and redeploys the composition the database held before. No feature under test may be lost silently, whether or not the restore was announced (ADR 0008).
- **Tested alongside other features.** An accepted feature was tested together with the other features in its UAT database. A feature must not depend on another unmerged feature unless the dependency is declared (§9.4). The merge request pipeline still tests each feature on its own, against develop.
- **Demo.** UAT 1 and UAT 2 are two databases on the UAT instance.

### 9.4 Coordinating parallel features

Features are developed in parallel. Overlapping features must be detected by the pipeline, not only by team coordination.

- **Change set.** For each feature, the pipeline lists the database objects it adds, changes or drops compared with develop, and the objects that depend on them.
- **Overlap report.** The merge request pipeline compares the change set with every other open feature branch, including held features (§9.5) and the other features in the same UAT database, and with any release branch in stabilisation. It reports the shared objects. An overlap does not block the pipeline. It requires an agreed merge order: the second feature is rebased after the first one is merged, then redeployed and accepted again.
- **Dependent features.** When a feature needs another unmerged feature, it is created from that feature's branch and declares the dependency. It is merged only after that feature, and is rebased onto develop first.
- Features that change a shared object should be small and merged quickly. Destructive changes to shared objects follow expand, migrate, contract (§10).

### 9.5 Target releases and coordinated features

Acceptance and release are separate decisions. A feature can be accepted but still depend on another team's date: an upstream team changing the source, or a downstream team adopting a changed view.

- **Target release.** Each feature records in the repository, in a file of its own: its target release (or "unscheduled"), and any dependency on another feature or another team, with the agreed date. Release notes and the release checks are built from these files.
- **Merge only for the next release.** A feature is merged into develop only when its target release is the next release to be cut.
- **Hold the branch.** An accepted feature targeted at a later release stays unmerged. A held feature keeps its sign-off and can stay in its UAT composition, and is rebased at least whenever develop changes an object it overlaps. When its target release is next, it is rebased, redeployed and accepted again if needed (§9.2, step 6), then merged before the cut.
- **Never** merge a feature and plan to revert it on the release branch to keep it out. A revert on a release branch is for defects found on RC (§9.6).
- **Release cut check.** When a release branch is cut, the pipeline reports:
  - features targeted at the release that are not merged;
  - merged features targeted at a later release (an error);
  - held features, with their target release, dependencies and dates.
- **Out of scope:** dark features, meaning features merged with their effect switched off and turned on later.

### 9.6 Release process

1. **Cut** `release/X.Y` from develop and set `DacVersion` to `X.Y.0` on it. Develop moves on to the next version.
2. **Release notes** list the features merged since the previous release, their dependencies on other teams with the agreed dates, and the features held for a later release. They are generated from the repository.
3. **Release candidate.** A tag `vX.Y.Z-rc.N` runs the full pipeline and builds the release package once: the dacpac, and the forward and rollback scripts against the previous release. The previous release is the highest `vX.Y.Z` tag below this version, whatever branch it is on.
4. **RC at the production version.** Before deployment, the RC database must be at the previous release's version (the production version) and free of drift, so the forward script tested is the one production will run. RC is never restored. After an accepted release it is already at the production version. After a rejected candidate, the candidate's rollback script returns it there.
5. **Deploy to RC** with the release package, through a manual job.
6. **Verify on RC.** Run the smoke tests and a full ETL batch on the full AdventureWorks data. All data-quality checks must pass. A rerun of the batch must give the same results. Reconcile the results with the previous release, and record the deployment and batch durations.
7. **Rehearse the rollback.** Apply the package's rollback script on RC, verify the schema equals the previous release, then deploy the candidate again.
8. **Sign off** the candidate with a manual job.
9. **Fix or drop.** A defect found on RC is fixed by a merge request into the release branch, followed by a new candidate (`rc.N+1`). A feature can be dropped from a release by reverting its merge commit on the release branch. That revert must not reach develop when the release branch is merged back.
10. **Release.** Tag `vX.Y.Z` on the accepted candidate's commit. The pipeline promotes the candidate's package, with SHA-256 checksums verified, instead of building it again.
11. **Merge back** the release branch into develop.
12. **Hotfix.** Branch from the release tag, merge into the release branch, run the release candidate steps, tag `vX.Y.(Z+1)`, and merge back.

### 9.7 Pipeline

The pipeline must:

1. Validate source code.
2. Build the SQL Database Project.
3. Produce a DACPAC artifact.
4. Deploy to a disposable SQL Server in CI.
5. Execute integration and data-quality tests.
6. Report each feature's change set and overlaps, and run the release cut check.
7. Provide manually approved deployments: UAT compositions (from feature branches and develop), and release candidates to RC (release candidate tags).
8. Record acceptance and release-candidate sign-offs.
9. Build, and then promote, the release package.

UAT and RC use separate deployment logins: the UAT login cannot change RC.

Do not implement automatic production deployment. Production is deployed by a person from the release package.

### 9.8 Definitions of done for features and releases

A feature is done when:
- the pipeline is green, including the overlap report, which has been reviewed;
- it is reversible, or its irreversible step has been approved and moved to a later release;
- it is deployed to a UAT database as part of its composition, an ETL batch has run, and the data-quality checks pass;
- the sign-off matches the merged commit;
- its target release and dependencies are recorded;
- it is merged, or held with a target release and a reason;
- the documentation is updated.

A release is done when:
- the release cut check is clean;
- RC was at the production version, then was deployed, verified, rolled back and deployed again;
- the candidate is signed off;
- the final tag points to the accepted commit, and its package matches the candidate's checksums;
- the release notes are published;
- the release branch is merged back into develop.

## 10. Recovery requirements

Implement a documented recovery strategy based on rollback scripts, not database backups.

Taking a full backup before each deployment, and restoring it after a failure, is not feasible for real warehouse databases:
- Backups are large and slow.
- Restoring one discards every change made after it, including ETL loads and other teams' work.
- Backups are usually owned by a separate platform or DBA function.

Deployment pipelines must not depend on them. Each deployment instead carries its own rollback script, which returns the database schema to the version deployed before it.

Every deployment to a UAT or RC environment, and every release package intended for production, must include a rollback script:

- **Generated automatically** for each deployment, from the version currently deployed on the target to the version being deployed. The rollback script is the reverse of the deployment script.
- **Scope of the rollback script:**
  - It removes objects the deployment adds.
  - It redeploys the previous definitions of changed views, stored procedures and functions.
  - It reverts changed tables and constraints.
  - It undoes any data changes made by deployment scripts, such as reference data.
- **Reviewed and archived** together with the deployment report and the deployment script. It is also recorded in the deployment metadata.
- **Tested automatically** in CI on a disposable database. The test deploys the new version over the previous one, applies the rollback script, and verifies two things: the schema equals the previous version, and existing data is preserved.

Before a deployment to a UAT or RC environment:

- Verify target database.
- Generate a deployment report and deployment script.
- Generate the rollback script and classify the deployment as reversible or irreversible.
- Publish the DACPAC.
- Run smoke tests.
- Record deployment metadata, including the rollback script.

**Irreversible changes.** A change is irreversible when its rollback script cannot restore the previous state without losing data. Examples are dropping a column or table, narrowing a data type, and destructive data migrations.

Do not assume DACPAC publishing can always be reversed. Irreversible changes:
- must be identified automatically;
- must be blocked unless explicitly approved by a human;
- should be avoided by splitting them into reversible steps (expand, then migrate, then contract) across releases.

**Data loaded after a deployment** (for example ETL batches) is not removed by a rollback. When a rollback removes objects or columns, data stored in them is lost. The rollback script and the runbook must state this.

Provide a tested rollback procedure and a runbook covering two options after a failed deployment: rollback, or fix-forward.

The rollback script of every release package is rehearsed on RC before the release is accepted (§9.6).

Require explicit human approval for irreversible deployments and for applying a rollback script.

## 11. AI development requirements

Claude Code must work as a disciplined software engineering agent.

For each significant task:

1. Inspect the existing repository.
2. Identify dependencies.
3. Explain the proposed implementation.
4. Define acceptance criteria.
5. Identify risks.
6. Implement in small increments.
7. Run tests and builds.
8. Fix failures.
9. Review the Git diff.
10. Report completed work and remaining issues.

Do not claim tests passed unless they were actually executed.

Do not make assumptions about database objects without inspecting the source database or schema definitions.

## 12. Security requirements

This is a personal demonstration environment.

Use only public or sample data.

Never access corporate databases, repositories, credentials, internal documentation or systems.

Never commit:

- Passwords
- API keys
- Tokens
- Environment files
- Database backups
- Personal information

Do not push, merge or deploy without explicit approval.

## 13. Expected deliverables

The completed repository must contain:

- Docker Compose environment.
- SQL Database Project.
- Warehouse schema.
- ETL stored procedures.
- Python orchestration code.
- Automated tests.
- GitLab CI/CD pipeline.
- DACPAC deployment scripts.
- Rollback script generation, rollback and recovery scripts.
- Scripts and pipeline jobs to compose and deploy the shared UAT databases, and to add, update and remove features in them.
- Change-set and overlap report for feature branches.
- Release candidate deployment, verification and release notes.
- Release process documentation.
- A ways-of-working guide with process recommendations and common pitfalls (§14).
- Claude Code instructions and skills.
- Architecture documentation.
- Development guide.
- Deployment runbook.
- End-to-end demonstration script.

## 14. Definition of done

A developer must be able to clone the repository, follow the documented setup instructions, start SQL Server, restore the sample databases, build the SQL project, execute the ETL process, run tests, and deploy to a shared UAT database and to RC.

The demonstration must show:

- Features developed in parallel, one of them overlapping another, with the overlap reported by the pipeline.
- A feature accepted but coordinated with another team, held unmerged for a later release while other features are merged and released.
- Features going from their branches through CI validation, deployment to the same shared UAT database, ETL batch, sign-off and merge, while other features remain under test.
- A feature removed from a UAT database, and a composition conflict between two features reported by the deployment.
- A simulated failed deployment, recovered by applying the deployment's rollback script.
- A release branch, a release candidate on RC with a full ETL batch and a rollback rehearsal, a defect fixed on the release branch, the final tag, the release package, and the merge back into develop.

The project is also done only when its ways-of-working guide gives recommendations for improving the process and lists common pitfalls, each with the check or rule in this project that prevents it. It must cover at least the following.

**Recommendations:**
- Small, short-lived features. Rebase often, at least whenever develop changes an overlapping object.
- A limit on parallel work that touches the same object.
- Put features that change the same objects into the same UAT database, so their conflicts show up when they are composed, not on RC.
- Review the overlap report in planning, not only at merge.
- Name owners for shared objects, such as `dw.DimProduct`.
- A fixed release calendar, with a cut date, and a target release for each feature.
- Contracts with downstream teams: versioned or additive views, and a deprecation period before a contract step.
- Automate a check instead of relying on coordination, wherever possible.
- Measure lead time, change failure rate, time to restore, rollbacks and RC defects per release.
- A retrospective after each release, whose findings update the guide.

**Common pitfalls:**
- Accepting a feature against an outdated develop, and merging without a rebase.
- Long-held branches that drift until the release cut.
- Deploying one feature's dacpac to a shared UAT database, which removes or reverts the other features under test.
- Accepting a feature that only works because another unmerged feature is in the same UAT database.
- Restoring a shared UAT database to clean it up, which discards every other feature's test state.
- Merging a feature that is not ready, then reverting it on the release branch. The merge back then reverts it on develop as well.
- Release fixes never merged back into develop.
- Every feature bumping the version.
- Rebuilding at tag time, so the shipped package was not the tested one.
- RC not at the production version, so the forward script was never tested.
- Changes made by hand in UAT or RC (drift), which make rollback scripts inexact.
- An irreversible step shipped in the same release as its expand step.
- Renaming or removing columns that downstream consumers use, without a contract period.
- Depending on source objects that production does not have yet.
- Tests that pass on fixtures and fail on full data volumes.
- Deployment scripts that change data without being idempotent or undone by the rollback.
- Forgetting to rerun ETL windows after a rollback.
- The developer signing off their own feature instead of the business tester.

Prioritize a working, tested and reproducible implementation over architectural complexity.