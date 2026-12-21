#!/usr/bin/env bash
# Release candidate on the RC database (brief §9.6 steps 4-8), with a release package.
#
#   scripts/rc.sh deploy   <package dir>   RC must be at the package's previous release (the
#                                          production version), without drift; then deploy the
#                                          package's dacpac. Its changes must equal the package's
#                                          forward script (deploy.sh --expect-report).
#   scripts/rc.sh verify   <package dir>   full ETL batch, all DQ checks passed, a rerun of the same
#                                          batch leaves every warehouse table unchanged, totals
#                                          reconciled with the previous release's RC report,
#                                          durations recorded -> RC report.
#   scripts/rc.sh rehearse <package dir>   apply the deployment's rollback script, verify RC equals
#                                          the previous release, deploy the candidate again.
#   scripts/rc.sh signoff  <package dir>   the candidate is deployed, verified and rehearsed: record
#                                          the sign-off; its RC report becomes the reconciliation
#                                          baseline of the next release.
#
# Environment: RC_ENV (default rc; tests use test). ETL_SQL_USER / ETL_SQL_PASSWORD: the login the
# ETL batches run as (CI: dwh_etl); everything else uses DWH_SQL_*. Options, each a decision of
# the person running the job:
#   RC_ALLOW_BASELINE=true       RC has no database yet: create it with this package (the first
#                                release with an RC database).
#   RC_ALLOW_IRREVERSIBLE=true   the package is classified irreversible.
#   RC_RECONCILIATION_NOTE=...   totals differ from the previous release, and this explains why
#                                (an intended change); recorded in the report.
#   CONFIRM_DATABASE=<name>      rehearse: the typed database name (rollback.sh).
#   RC_ETL_FROM / RC_ETL_TO      the batch window (default: all AdventureWorks online orders).
# Records in the archive <DEPLOY_ARCHIVE_DIR>/rc/: reports/, rehearsals/, signoffs/ (per tag),
# and copies in artifacts/rc/ (or $RC_OUT). Exit codes: 0 ok, 1 failed, 2 usage, 4 blocked as
# irreversible.
source "$(dirname "$0")/lib.sh"

cmd="${1:-}"; pkg="${2:-}"
case "$cmd" in deploy|verify|rehearse|signoff) ;; *) echo "usage: scripts/rc.sh deploy|verify|rehearse|signoff <package dir>" >&2; exit 2 ;; esac
[[ -f "$pkg/release.json" && -f "$pkg/DwhDemo.dacpac" ]] || die "not a release package: $pkg"
pkg="$(realpath "$pkg")"
env="${RC_ENV:-rc}"
henv="$(env_history_name "$env")"
root="${DEPLOY_ARCHIVE_DIR:-$REPO_ROOT/.data/deployments}/$henv"
out="${RC_OUT:-$REPO_ROOT/artifacts/rc}"; mkdir -p "$out"; out="$(realpath "$out")"
version="$(jget "$pkg/release.json" version)"
previous_version="$(jget "$pkg/release.json" previous_version)"
classification="$(jget "$pkg/release.json" classification)"
label="$(jget "$pkg/release.json" tag)"; label="${label:-v$version}"
pkg_sha="$(sha256sum "$pkg/DwhDemo.dacpac" | cut -d' ' -f1)"

ensure_dwh_env "$env"
verify_target "$env"
state() { dtool state "$henv" > "$out/state.json"; }
current() { jget "$out/state.json" "$1"; }
etl() {  # the ETL batch, as the ETL login when one is given
    DWH_SQL_USER="${ETL_SQL_USER:-$DWH_SQL_USER}" DWH_SQL_PASSWORD="${ETL_SQL_PASSWORD:-$DWH_SQL_PASSWORD}" \
        uv run --project "$REPO_ROOT" dwh-etl run --from "${RC_ETL_FROM:-2011-05-31}" --to "${RC_ETL_TO:-2014-06-30}" --json "$@"
}
require_candidate() {  # RC holds this package's dacpac, deployed successfully
    state
    [[ "$(current sha256)" == "$pkg_sha" ]] \
        || die "[$env] RC is not at $label (deployed: $(current version), ref $(current ref)): run rc.sh deploy first"
}

deploy_candidate() {
    local args=(--dacpac "$pkg/DwhDemo.dacpac")
    if [[ -n "$previous_version" ]]; then args+=(--expect-report "$pkg/deploy-report.xml"); fi
    if [[ "$classification" == "irreversible" ]]; then
        [[ "${RC_ALLOW_IRREVERSIBLE:-}" == "true" ]] \
            || { log "[$env] $label is classified IRREVERSIBLE (see classification.json); set RC_ALLOW_IRREVERSIBLE=true after approval"; exit 4; }
        args+=(--allow-irreversible)
    fi
    "$REPO_ROOT/scripts/deploy.sh" "$env" "${args[@]}"
}

case "$cmd" in
deploy)
    state
    if [[ "$(current database_exists)" != "true" ]]; then
        [[ "${RC_ALLOW_BASELINE:-}" == "true" ]] \
            || die "[$env] RC has no $DWH_DATABASE database: the first deployment creates it (baseline at $label). Set RC_ALLOW_BASELINE=true to do that."
        log "[$env] baseline: RC starts at $label (the first release with an RC database)"
        "$REPO_ROOT/scripts/deploy.sh" "$env" --dacpac "$pkg/DwhDemo.dacpac"
    elif [[ "$(current sha256)" == "$pkg_sha" ]]; then
        log "[$env] $label is already deployed (ref $(current ref)); nothing to do"
    else
        [[ -n "$previous_version" ]] || die "[$env] the package is a baseline (no previous release), but RC already has a database"
        prev_sha="$(sha256sum "$pkg/previous/DwhDemo.dacpac" | cut -d' ' -f1)"
        if [[ "$(current version)" != "$previous_version" || "$(current sha256)" != "$prev_sha" ]]; then
            die "[$env] RC is at $(current version) (ref $(current ref)), not at the production version $previous_version of the package: roll back the rejected candidate first (rollback-rc), so RC tests the forward script production will run"
        fi
        log "[$env] RC is at the production version $previous_version; deploying $label"
        deploy_candidate
    fi
    ;;

verify)
    require_candidate
    deployment_ref="$(current ref)"
    log "[$env] verifying $label (deployment $deployment_ref): ETL batch"
    t0=$SECONDS; set +e; etl > "$out/etl-1.json"; rc1=$?; set -e; t1=$SECONDS
    dtool fingerprint > "$out/fingerprint-1.json"
    log "[$env] rerun of the same batch"
    set +e; etl > "$out/etl-2.json"; rc2=$?; set -e; t2=$SECONDS
    dtool fingerprint > "$out/fingerprint-2.json"
    dtool totals > "$out/totals.json"
    prev_report="$root/reports/v$previous_version.json"
    [[ -n "$previous_version" && -f "$prev_report" ]] || prev_report=""
    REPO_ROOT="$REPO_ROOT" python3 - "$out" "$prev_report" "$label" "$version" "$deployment_ref" "$rc1" "$rc2" \
        "$((t1 - t0))" "$((t2 - t1))" "$DWH_DATABASE" <<'PY'
import json, os, subprocess, sys
out, prev_report, label, version, dep_ref, rc1, rc2, d1, d2, database = sys.argv[1:]
load = lambda name: json.load(open(os.path.join(out, name)))
etl1, etl2 = load("etl-1.json"), load("etl-2.json")
fp1, fp2 = load("fingerprint-1.json"), load("fingerprint-2.json")
totals = load("totals.json")
checks = []
def check(name, ok, detail):
    checks.append({"check": name, "passed": bool(ok), "detail": detail})
check("ETL batch succeeded", rc1 == "0" and etl1["status"] == "Succeeded",
      f"batch {etl1['batch_id']}: {etl1['status']}")
dq = (etl1.get("dq") or {}).get("checks", [])
failed = [c["check"] for c in dq if not c["passed"]]
check("all data-quality checks passed", dq and not failed,
      f"{len(dq) - len(failed)}/{len(dq)} passed" + (f"; failed: {', '.join(failed)}" if failed else ""))
check("rerun succeeded", rc2 == "0" and etl2["status"] == "Succeeded",
      f"batch {etl2['batch_id']}: {etl2['status']}")
changed = [t for t in fp1 if fp1[t] != fp2.get(t)]
check("rerun leaves the warehouse unchanged", not changed,
      "identical fingerprints" if not changed else f"changed: {', '.join(changed)}")
note = os.environ.get("RC_RECONCILIATION_NOTE") or None
if prev_report:
    previous = json.load(open(prev_report))
    tmp = os.path.join(out, "previous-totals.json")
    json.dump(previous["totals"], open(tmp, "w"))
    diffs = subprocess.run(
        ["uv", "run", "--project", os.environ["REPO_ROOT"], "python",
         os.path.join(os.environ["REPO_ROOT"], "scripts", "deploytool.py"),
         "compare-totals", tmp, os.path.join(out, "totals.json")],
        capture_output=True, text=True).stdout.splitlines()
    check("totals reconcile with the previous release", not diffs or note,
          f"same totals as {previous['tag']}" if not diffs
          else f"{len(diffs)} differences" + (f" (explained: {note})" if note else ": set RC_RECONCILIATION_NOTE if intended"))
    reconciliation = {"previous": previous["tag"], "differences": diffs, "note": note}
else:
    check("totals reconcile with the previous release", True,
          "no previous RC report (first release verified on RC): these totals become the baseline")
    reconciliation = {"previous": None, "differences": [], "note": note}
steps = lambda etl: sum(s["duration_ms"] or 0 for s in etl["steps"])
report = {
    "tag": label, "version": version, "database": database, "deployment_ref": dep_ref,
    "ok": all(c["passed"] for c in checks), "checks": checks,
    "batches": [
        {"batch_id": etl1["batch_id"], "seconds": int(d1), "step_ms": steps(etl1)},
        {"batch_id": etl2["batch_id"], "seconds": int(d2), "step_ms": steps(etl2)},
    ],
    "fingerprint": fp1, "totals": totals, "reconciliation": reconciliation,
}
json.dump(report, open(os.path.join(out, "rc-report.json"), "w"), indent=2)
lines = [f"# RC verification of {label} ({database})", "", "| Check | Result | Detail |", "|---|---|---|"]
lines += [f"| {c['check']} | {'pass' if c['passed'] else 'FAIL'} | {c['detail']} |" for c in checks]
lines += ["", f"Batches: {etl1['batch_id']} ({d1} s), rerun {etl2['batch_id']} ({d2} s).",
          f"Totals: {totals['order_lines']} order lines, {totals['orders']} orders, "
          f"sales {totals['sales_amount']}.", "", "Result: " + ("**passed**" if report["ok"] else "**FAILED**")]
open(os.path.join(out, "rc-report.md"), "w").write("\n".join(lines) + "\n")
for c in checks:
    print(f"    {'ok  ' if c['passed'] else 'FAIL'} {c['check']}: {c['detail']}")
PY
    mkdir -p "$root/reports"
    cp "$out/rc-report.json" "$root/reports/$label.json"
    [[ "$(jget "$out/rc-report.json" ok)" == "true" ]] || die "[$env] RC verification of $label failed (rc-report.md)"
    log "[$env] RC verification of $label passed"
    ;;

rehearse)
    require_candidate
    ref="$(current ref)"
    # The deployment's own record decides what the rollback returns to: a baseline (RC's first
    # release, even with a package that has a previous release) is rolled back to no database.
    was_baseline="$(jget "$root/$ref/deployment.json" baseline)"
    log "[$env] rollback rehearsal of $label: applying the rollback script of $ref"
    "$REPO_ROOT/scripts/rollback.sh" "$env" "$ref" --confirm
    state
    if [[ "$was_baseline" != "true" ]]; then
        prev_sha="$(sha256sum "$pkg/previous/DwhDemo.dacpac" | cut -d' ' -f1)"
        [[ "$(current version)" == "$previous_version" && "$(current sha256)" == "$prev_sha" ]] \
            || die "[$env] after the rollback RC is at $(current version), not $previous_version"
        log "[$env] rolled back to the production version $previous_version (schema verified by rollback.sh)"
        rolled_back_to="$previous_version"
    else
        [[ "$(current database_exists)" != "true" ]] || die "[$env] the baseline rollback left the database"
        log "[$env] baseline rolled back: the database was dropped"
        rolled_back_to="(no database)"
    fi
    log "[$env] deploying $label again"
    if [[ "$was_baseline" != "true" ]]; then deploy_candidate; else "$REPO_ROOT/scripts/deploy.sh" "$env" --dacpac "$pkg/DwhDemo.dacpac"; fi
    require_candidate
    mkdir -p "$root/rehearsals"
    python3 - "$root/rehearsals/$label.json" "$label" "$ref" "$rolled_back_to" "$(current ref)" <<'PY'
import datetime as dt, json, os, sys
target, label, ref, back_to, redeployed = sys.argv[1:]
json.dump({"tag": label, "rolled_back_deployment": ref, "rolled_back_to": back_to,
           "redeployed_as": redeployed, "ok": True,
           "at_utc": dt.datetime.now(dt.UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
           "pipeline_id": os.environ.get("CI_PIPELINE_ID") or None}, open(target, "w"), indent=2)
PY
    cp "$root/rehearsals/$label.json" "$out/rehearsal.json"
    log "[$env] rollback rehearsal of $label passed (redeployed as $(current ref))"
    ;;

signoff)
    require_candidate
    report="$root/reports/$label.json"; rehearsal="$root/rehearsals/$label.json"
    [[ -f "$report" && "$(jget "$report" ok)" == "true" ]] || die "[$env] $label has no passed RC verification: run rc.sh verify"
    [[ -f "$rehearsal" && "$(jget "$rehearsal" ok)" == "true" ]] || die "[$env] $label has no rollback rehearsal: run rc.sh rehearse"
    mkdir -p "$root/signoffs"
    python3 - "$root/signoffs/$label.json" "$label" "$version" "$(current ref)" "$pkg/SHA256SUMS" <<'PY'
import datetime as dt, hashlib, json, os, sys
target, label, version, ref, sums = sys.argv[1:]
json.dump({"tag": label, "version": version, "deployment_ref": ref,
           "package_sha256sums_sha256": hashlib.sha256(open(sums, "rb").read()).hexdigest(),
           "signed_off_by": os.environ.get("GITLAB_USER_LOGIN") or os.environ.get("USER") or "unknown",
           "signed_off_at_utc": dt.datetime.now(dt.UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
           "note": os.environ.get("SIGNOFF_NOTE") or None,
           "pipeline_id": os.environ.get("CI_PIPELINE_ID") or None}, open(target, "w"), indent=2)
PY
    # The accepted candidate's report is the reconciliation baseline of the next release.
    [[ "$report" -ef "$root/reports/v$version.json" ]] || cp "$report" "$root/reports/v$version.json"
    cp "$root/signoffs/$label.json" "$out/signoff.json"
    log "[$env] $label signed off; tag v$version on its commit to release it"
    ;;
esac
