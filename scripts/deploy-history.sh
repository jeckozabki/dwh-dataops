#!/usr/bin/env bash
# Show the deployment history of a deployment environment (deploy.DeploymentHistory).
# Usage: scripts/deploy-history.sh <uat1|uat2|rc>   (uat = uat1)
source "$(dirname "$0")/lib.sh"

env="${1:-uat1}"
[[ "$env" != dev && "$env" != test ]] || die "history is kept for uat1, uat2 and rc"
db="$(env_database "$env")"
sql_exec "$env" -W <<SQL
SET NOCOUNT ON;
IF DB_ID(N'$db') IS NULL
    SELECT '$db not deployed on $(env_instance "$env")' AS info;
ELSE
    EXEC (N'SELECT DeploymentId, Environment AS Env, Action, Status, SchemaApplied AS Applied,
                DacVersion, PreviousDacVersion AS Prev, Reversible AS Rev, CompletedAtUtc, DeploymentRef
            FROM [$db].deploy.DeploymentHistory ORDER BY DeploymentId');
SQL
