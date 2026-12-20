#!/usr/bin/env bash
# Publish DwhDemo.dacpac to the local dev instance.
# Always writes a DeployReport and the deployment script first (artifacts/dev/).
# Usage: scripts/publish.sh dev [--report-only | --assert-no-changes]
#   --assert-no-changes  report only, and fail if the dacpac differs from the database
#                        (used to prove a publish is idempotent)
# UAT is deployed only through scripts/deploy.sh (backup, report checks, smoke tests).
source "$(dirname "$0")/lib.sh"

env="${1:-}"; mode="${2:-}"
[[ "$env" == "dev" ]] || die "publish.sh only targets 'dev'; UAT uses the controlled deploy process"

DACPAC="$REPO_ROOT/artifacts/dacpac/DwhDemo.dacpac"
PROFILE="$REPO_ROOT/deploy/profiles/$env.publish.xml"
OUT="$REPO_ROOT/artifacts/$env"
[[ -f "$DACPAC" ]] || die "dacpac not found; run 'make build' first"
mkdir -p "$OUT"
sqlpackage_target_args "$env"

log "[$env] generating deploy report and script"
dotnet sqlpackage /a:DeployReport /q:True /sf:"$DACPAC" /pr:"$PROFILE" "${TARGET_ARGS[@]}" /op:"$OUT/DeployReport.xml" >/dev/null
dotnet sqlpackage /a:Script /q:True /sf:"$DACPAC" /pr:"$PROFILE" "${TARGET_ARGS[@]}" /op:"$OUT/Deploy.sql" >/dev/null
log "[$env] planned operations:"
if ! report_operations "$OUT/DeployReport.xml" && [[ "$mode" == "--assert-no-changes" ]]; then
    die "[$env] database differs from the dacpac (expected no operations)"
fi

if [[ "$mode" == "--report-only" || "$mode" == "--assert-no-changes" ]]; then
    log "[$env] report only; nothing published (see ${OUT#"$REPO_ROOT"/})"
    exit 0
fi

log "[$env] publishing"
dotnet sqlpackage /a:Publish /q:True /sf:"$DACPAC" /pr:"$PROFILE" "${TARGET_ARGS[@]}"
log "[$env] publish complete"
