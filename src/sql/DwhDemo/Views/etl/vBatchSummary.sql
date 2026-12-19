-- One row per batch with step totals, for monitoring and the runner's status command.
CREATE VIEW [etl].[vBatchSummary]
AS
-- ST06 suppressed: the column order is the view's public contract (used by dwh-etl status).
SELECT -- noqa: ST06
    b.[BatchId],
    b.[WindowFrom],
    b.[WindowTo],
    b.[Status],
    b.[StartedAtUtc],
    b.[EndedAtUtc],
    DATEDIFF(MILLISECOND, b.[StartedAtUtc], b.[EndedAtUtc]) AS [DurationMs],
    b.[TriggeredBy],
    b.[RunnerVersion],
    COUNT(s.[BatchStepId])                                   AS [StepCount],
    SUM(CASE WHEN s.[Status] = 'Failed' THEN 1 ELSE 0 END)   AS [FailedSteps],
    SUM(s.[RowsInserted])                                    AS [RowsInserted],
    SUM(s.[RowsUpdated])                                     AS [RowsUpdated],
    SUM(s.[RowsDeleted])                                     AS [RowsDeleted],
    b.[ErrorMessage]
FROM [etl].[Batch] AS b
LEFT JOIN [etl].[BatchStep] AS s ON s.[BatchId] = b.[BatchId]
GROUP BY b.[BatchId], b.[WindowFrom], b.[WindowTo], b.[Status], b.[StartedAtUtc], b.[EndedAtUtc],
         b.[TriggeredBy], b.[RunnerVersion], b.[ErrorMessage];
