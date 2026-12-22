# 0008: A shared UAT database restored from production rejoins the process

**Status.** Accepted (2026-12-22). Amends [ADR 0007](0007-release-branches-and-shared-uat.md), which said UAT is never restored.

**Context.** From time to time the team asks for one of the two UAT databases to be restored from a production backup, to test on recent data. The DBA team performs the restore; the DWH team cannot. The restore replaces everything in the database:
- the schema is production's release: the features under test and the unreleased part of develop are gone;
- the deployment history is production's, so the database no longer knows its composition;
- the users have production's SIDs, so the pipeline's logins have no access;
- an ETL batch that was running during the backup stays `Running` and blocks every new batch.

The dangerous case was a feature's next `deploy-uatN`: once the database was registered again with `--adopt`, it would have started from an empty composition and silently left every other feature out.

**Decision.**
- The restore stays outside the pipeline. The DBA team also runs `deploy/dba/uat-post-restore.sql`, which maps the two dedicated users. It needs an administrator, and the pipeline never gets one.
- A manual develop job, `restored-uatN` (`scripts/uat-restored.sh`), then:
  1. adopts the database as a production release, only if it equals that release's dacpac exactly;
  2. redeploys the composition UAT held before, on the current develop, as a normal deployment with a rollback script.
- The previous composition is read from the deployment archive, which the restore does not touch. Nothing has to be saved beforehand, so an unannounced restore is handled too.
- Until it is redeployed, the composition is **pending**: kept in the archive manifest, not recorded as deployed (a sign-off must not rest on it). Every composition job starts from it.
- Composition jobs refuse a restored database that has not been adopted.

**Consequences.**
- Restores are for fresh data only. They are not a recovery method (ADR 0003 stands) or a way to clean up UAT. RC is still never restored.
- Test data entered in that UAT database is lost. Code is not.
- The job is also a free check of production: if the copy differs from its release, someone changed production by hand.
- The redeployment runs release → develop + features on production's data, an early rehearsal of the next release.
- Production data reaches UAT. Whether it must be masked is for the data owner and the DBA team, before the hand-over; nothing here masks data.
