#!/usr/bin/env bash
# Interim, SQL-only ETL run for development and verification of the T-SQL procedures.
# The supported orchestrator is the Python runner (dwh-etl); this script exists so the
# procedures can be exercised directly. Runs every step in order inside one batch.
# Usage: scripts/run-etl-sql.sh <dev|uat> <window-from YYYY-MM-DD> <window-to YYYY-MM-DD>
source "$(dirname "$0")/lib.sh"

env="${1:-}"; from="${2:-}"; to="${3:-}"
[[ "$from" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && "$to" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] \
    || die "usage: $0 <dev|uat> <from YYYY-MM-DD> <to YYYY-MM-DD>"

sql_exec "$env" -W <<SQL
SET NOCOUNT ON;
USE [DwhDemo];
DECLARE @BatchId INT, @DqErrors INT, @Msg NVARCHAR (4000);
EXEC etl.usp_StartBatch @WindowFrom = '$from', @WindowTo = '$to', @RunnerVersion = 'run-etl-sql', @BatchId = @BatchId OUTPUT;
PRINT CONCAT('batch ', @BatchId, ' started for $from .. $to');
BEGIN TRY
    EXEC etl.usp_StageSource @BatchId = @BatchId;
    EXEC etl.usp_LoadDimDate @BatchId = @BatchId;
    EXEC etl.usp_LoadDimProductCategory @BatchId = @BatchId;
    EXEC etl.usp_LoadDimProduct @BatchId = @BatchId;
    EXEC etl.usp_LoadFactInternetSales @BatchId = @BatchId;
    EXEC dq.usp_RunChecks @BatchId = @BatchId, @ErrorCount = @DqErrors OUTPUT;
    IF @DqErrors > 0
    BEGIN
        SET @Msg = CONCAT(@DqErrors, N' data-quality check(s) failed');
        EXEC etl.usp_EndBatch @BatchId = @BatchId, @Status = 'Failed', @ErrorMessage = @Msg;
        SELECT * FROM etl.vBatchSummary WHERE BatchId = @BatchId;
        THROW 50010, @Msg, 1;
    END;
    EXEC etl.usp_EndBatch @BatchId = @BatchId, @Status = 'Succeeded';
END TRY
BEGIN CATCH
    IF EXISTS (SELECT 1 FROM etl.Batch WHERE BatchId = @BatchId AND Status = 'Running')
    BEGIN
        SET @Msg = ERROR_MESSAGE();
        EXEC etl.usp_EndBatch @BatchId = @BatchId, @Status = 'Failed', @ErrorMessage = @Msg;
    END;
    THROW;
END CATCH;
SELECT StepName, Status, RowsInserted, RowsUpdated, RowsDeleted,
       DATEDIFF(MILLISECOND, StartedAtUtc, EndedAtUtc) AS ms
FROM etl.BatchStep WHERE BatchId = @BatchId ORDER BY BatchStepId;
SELECT * FROM etl.vBatchSummary WHERE BatchId = @BatchId;
SQL
