-- Open a new ETL batch for an inclusive order-date window and return its id.
-- Only one batch may be Running at a time (enforced by UX_Batch_SingleRunning).
CREATE PROCEDURE [etl].[usp_StartBatch]
    @WindowFrom    DATE,
    @WindowTo      DATE,
    @RunnerVersion VARCHAR (50) = NULL,
    @BatchId       INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @WindowFrom IS NULL OR @WindowTo IS NULL OR @WindowTo < @WindowFrom
        THROW 50001, N'Invalid batch window: WindowFrom and WindowTo are required and WindowTo must be >= WindowFrom.', 1;

    IF EXISTS (SELECT 1 FROM [etl].[Batch] WHERE [Status] = 'Running')
    BEGIN
        DECLARE @Running INT = (SELECT TOP (1) [BatchId] FROM [etl].[Batch] WHERE [Status] = 'Running');
        DECLARE @Msg NVARCHAR (400) = CONCAT(N'Batch ', @Running,
            N' is still Running. Wait for it, or mark it failed with etl.usp_EndBatch @Status = ''Failed''.');
        THROW 50002, @Msg, 1;
    END;

    -- The filtered unique index also rejects a concurrent insert that passes the check above.
    INSERT INTO [etl].[Batch] ([WindowFrom], [WindowTo], [RunnerVersion])
    VALUES (@WindowFrom, @WindowTo, @RunnerVersion);

    SET @BatchId = CAST(SCOPE_IDENTITY() AS INT);
END;
