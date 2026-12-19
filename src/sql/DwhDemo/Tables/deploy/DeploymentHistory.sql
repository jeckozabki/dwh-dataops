-- One row per DACPAC deployment, written by scripts/deploy.sh after publish and smoke tests.
-- Rows survive later publishes (data is never touched by schema deployment).
CREATE TABLE [deploy].[DeploymentHistory]
(
    [DeploymentId]       INT             IDENTITY (1, 1) NOT NULL,
    [Environment]        VARCHAR (20)    NOT NULL,
    [DacVersion]         VARCHAR (50)    NOT NULL,
    [CommitSha]          CHAR (40)       NULL,
    [PipelineId]         VARCHAR (50)    NULL,
    [DacpacSha256]       CHAR (64)       NOT NULL,
    [DeployReportSha256] CHAR (64)       NULL,
    [BackupFile]         NVARCHAR (400)  NULL,
    [Status]             VARCHAR (20)    NOT NULL,
    [StartedAtUtc]       DATETIME2 (3)   NOT NULL,
    [CompletedAtUtc]     DATETIME2 (3)   NOT NULL CONSTRAINT [DF_DeploymentHistory_CompletedAtUtc] DEFAULT (SYSUTCDATETIME()),
    [DeployedBy]         NVARCHAR (128)  NOT NULL CONSTRAINT [DF_DeploymentHistory_DeployedBy] DEFAULT (ORIGINAL_LOGIN()),
    [Notes]              NVARCHAR (4000) NULL,
    CONSTRAINT [PK_DeploymentHistory] PRIMARY KEY CLUSTERED ([DeploymentId] ASC),
    -- Written as OR terms in the order SQL Server stores them: an IN (...) list is normalised
    -- by the engine and would make every publish drop and re-create the constraint.
    CONSTRAINT [CK_DeploymentHistory_Status] CHECK ([Status] = 'Restored' OR [Status] = 'Failed' OR [Status] = 'Succeeded'),
    -- Written as OR terms in the order SQL Server stores them: an IN (...) list is normalised
    -- by the engine and would make every publish drop and re-create the constraint.
    CONSTRAINT [CK_DeploymentHistory_Environment] CHECK ([Environment] = 'uat' OR [Environment] = 'ci' OR [Environment] = 'dev'),
    CONSTRAINT [CK_DeploymentHistory_Completed] CHECK ([CompletedAtUtc] >= [StartedAtUtc])
);
GO
