-- Record the outcome and row counts of a batch step.
CREATE PROCEDURE [etl].[usp_StepEnd]
    @BatchStepId  INT,
    @Status       VARCHAR (20),
    @RowsInserted INT = 0,
    @RowsUpdated  INT = 0,
    @RowsDeleted  INT = 0,
    @ErrorNumber  INT = NULL,
    @ErrorMessage NVARCHAR (4000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    UPDATE [etl].[BatchStep]
    SET [Status]       = @Status,
        [EndedAtUtc]   = SYSUTCDATETIME(),
        [RowsInserted] = @RowsInserted,
        [RowsUpdated]  = @RowsUpdated,
        [RowsDeleted]  = @RowsDeleted,
        [ErrorNumber]  = @ErrorNumber,
        [ErrorMessage] = @ErrorMessage
    WHERE [BatchStepId] = @BatchStepId;
END;
