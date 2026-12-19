-- One row per ETL batch run. A batch loads one inclusive order-date window.
CREATE TABLE [etl].[Batch]
(
    [BatchId]       INT            IDENTITY (1, 1) NOT NULL,
    [WindowFrom]    DATE           NOT NULL,
    [WindowTo]      DATE           NOT NULL,
    [Status]        VARCHAR (20)   NOT NULL CONSTRAINT [DF_Batch_Status] DEFAULT ('Running'),
    [StartedAtUtc]  DATETIME2 (3)  NOT NULL CONSTRAINT [DF_Batch_StartedAtUtc] DEFAULT (SYSUTCDATETIME()),
    [EndedAtUtc]    DATETIME2 (3)  NULL,
    [TriggeredBy]   NVARCHAR (128) NOT NULL CONSTRAINT [DF_Batch_TriggeredBy] DEFAULT (ORIGINAL_LOGIN()),
    [RunnerVersion] VARCHAR (50)   NULL,
    [ErrorMessage]  NVARCHAR (4000) NULL,
    CONSTRAINT [PK_Batch] PRIMARY KEY CLUSTERED ([BatchId] ASC),
    -- Written as OR terms in the order SQL Server stores them: an IN (...) list is normalised
    -- by the engine and would make every publish drop and re-create the constraint.
    CONSTRAINT [CK_Batch_Status] CHECK ([Status] = 'Failed' OR [Status] = 'Succeeded' OR [Status] = 'Running'),
    CONSTRAINT [CK_Batch_Window] CHECK ([WindowTo] >= [WindowFrom]),
    CONSTRAINT [CK_Batch_EndedAfterStarted] CHECK ([EndedAtUtc] IS NULL OR [EndedAtUtc] >= [StartedAtUtc]),
    CONSTRAINT [CK_Batch_EndedWhenFinished] CHECK (([Status] = 'Running' AND [EndedAtUtc] IS NULL)
                                                OR ([Status] <> 'Running' AND [EndedAtUtc] IS NOT NULL))
);
GO

-- Database-enforced guarantee that at most one batch is running at a time.
CREATE UNIQUE NONCLUSTERED INDEX [UX_Batch_SingleRunning]
    ON [etl].[Batch] ([Status])
    WHERE [Status] = 'Running';
GO
