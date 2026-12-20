-- One row per step executed within a batch, with row counts and error details.
CREATE TABLE [etl].[BatchStep]
(
    [BatchStepId]  INT             IDENTITY (1, 1) NOT NULL,
    [BatchId]      INT             NOT NULL,
    [StepName]     VARCHAR (100)   NOT NULL,
    [Status]       VARCHAR (20)    NOT NULL CONSTRAINT [DF_BatchStep_Status] DEFAULT ('Running'),
    [StartedAtUtc] DATETIME2 (3)   NOT NULL CONSTRAINT [DF_BatchStep_StartedAtUtc] DEFAULT (SYSUTCDATETIME()),
    [EndedAtUtc]   DATETIME2 (3)   NULL,
    [RowsInserted] INT             NOT NULL CONSTRAINT [DF_BatchStep_RowsInserted] DEFAULT (0),
    [RowsUpdated]  INT             NOT NULL CONSTRAINT [DF_BatchStep_RowsUpdated] DEFAULT (0),
    [RowsDeleted]  INT             NOT NULL CONSTRAINT [DF_BatchStep_RowsDeleted] DEFAULT (0),
    [ErrorNumber]  INT             NULL,
    [ErrorMessage] NVARCHAR (4000) NULL,
    CONSTRAINT [PK_BatchStep] PRIMARY KEY CLUSTERED ([BatchStepId] ASC),
    CONSTRAINT [FK_BatchStep_Batch] FOREIGN KEY ([BatchId]) REFERENCES [etl].[Batch] ([BatchId]),
    -- Written as OR terms in the order SQL Server stores them: an IN (...) list is normalised
    -- by the engine and would make every publish drop and re-create the constraint.
    CONSTRAINT [CK_BatchStep_Status] CHECK ([Status] = 'Failed' OR [Status] = 'Succeeded' OR [Status] = 'Running'),
    CONSTRAINT [CK_BatchStep_RowCounts] CHECK ([RowsInserted] >= 0 AND [RowsUpdated] >= 0 AND [RowsDeleted] >= 0),
    CONSTRAINT [CK_BatchStep_EndedAfterStarted] CHECK ([EndedAtUtc] IS NULL OR [EndedAtUtc] >= [StartedAtUtc]),
    CONSTRAINT [CK_BatchStep_EndedWhenFinished] CHECK (([Status] = 'Running' AND [EndedAtUtc] IS NULL)
                                                    OR ([Status] <> 'Running' AND [EndedAtUtc] IS NOT NULL))
);
GO

CREATE UNIQUE NONCLUSTERED INDEX [UX_BatchStep_BatchId_StepName]
    ON [etl].[BatchStep] ([BatchId] ASC, [StepName] ASC);
GO
