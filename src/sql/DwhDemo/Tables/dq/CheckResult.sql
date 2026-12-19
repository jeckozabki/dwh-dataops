-- Outcome of each data-quality check. BatchId is NULL for checks run outside an ETL batch.
CREATE TABLE [dq].[CheckResult]
(
    [CheckResultId]  INT              IDENTITY (1, 1) NOT NULL,
    [BatchId]        INT              NULL,
    [CheckName]      VARCHAR (100)    NOT NULL,
    [Severity]       VARCHAR (10)     NOT NULL,
    [Passed]         BIT              NOT NULL,
    [ExpectedValue]  DECIMAL (38, 6)  NULL,
    [ActualValue]    DECIMAL (38, 6)  NULL,
    [FailedRowCount] INT              NOT NULL CONSTRAINT [DF_CheckResult_FailedRowCount] DEFAULT (0),
    [Details]        NVARCHAR (4000)  NULL,
    [CheckedAtUtc]   DATETIME2 (3)    NOT NULL CONSTRAINT [DF_CheckResult_CheckedAtUtc] DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT [PK_CheckResult] PRIMARY KEY CLUSTERED ([CheckResultId] ASC),
    CONSTRAINT [FK_CheckResult_Batch] FOREIGN KEY ([BatchId]) REFERENCES [etl].[Batch] ([BatchId]),
    -- Written as OR terms in the order SQL Server stores them: an IN (...) list is normalised
    -- by the engine and would make every publish drop and re-create the constraint.
    CONSTRAINT [CK_CheckResult_Severity] CHECK ([Severity] = 'Warning' OR [Severity] = 'Error'),
    CONSTRAINT [CK_CheckResult_FailedRowCount] CHECK ([FailedRowCount] >= 0)
);
GO

CREATE NONCLUSTERED INDEX [IX_CheckResult_BatchId]
    ON [dq].[CheckResult] ([BatchId] ASC)
    INCLUDE ([CheckName], [Passed]);
GO
