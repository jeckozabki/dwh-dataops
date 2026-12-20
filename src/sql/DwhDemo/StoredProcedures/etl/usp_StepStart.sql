-- Record the start of a batch step (outside the step's transaction, so it survives a rollback).
CREATE PROCEDURE [etl].[usp_StepStart]
    @BatchId     INT,
    @StepName    VARCHAR (100),
    @BatchStepId INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF NOT EXISTS (SELECT 1 FROM [etl].[Batch] WHERE [BatchId] = @BatchId AND [Status] = 'Running')
    BEGIN
        DECLARE @Msg NVARCHAR (200) = CONCAT(N'Batch ', @BatchId, N' does not exist or is not Running.');
        THROW 50005, @Msg, 1;
    END;

    INSERT INTO [etl].[BatchStep] ([BatchId], [StepName])
    VALUES (@BatchId, @StepName);

    SET @BatchStepId = CAST(SCOPE_IDENTITY() AS INT);
END;
