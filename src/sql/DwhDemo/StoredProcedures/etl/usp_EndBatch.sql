-- Close a Running batch as Succeeded or Failed. Also used manually to release a batch
-- left Running by a crashed runner.
CREATE PROCEDURE [etl].[usp_EndBatch]
    @BatchId      INT,
    @Status       VARCHAR (20),
    @ErrorMessage NVARCHAR (4000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    IF @Status NOT IN ('Succeeded', 'Failed')
        THROW 50003, N'Status must be Succeeded or Failed.', 1;

    UPDATE [etl].[Batch]
    SET [Status]       = @Status,
        [EndedAtUtc]   = SYSUTCDATETIME(),
        [ErrorMessage] = @ErrorMessage
    WHERE [BatchId] = @BatchId
      AND [Status] = 'Running';

    IF @@ROWCOUNT = 0
    BEGIN
        DECLARE @Msg NVARCHAR (200) = CONCAT(N'Batch ', @BatchId, N' does not exist or is not Running.');
        THROW 50004, @Msg, 1;
    END;
END;
