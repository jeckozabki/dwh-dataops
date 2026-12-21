-- One row per deployment action on an environment, written by scripts/deploy.sh and
-- scripts/rollback.sh. Rows survive later deployments and rollbacks (schema deployment never
-- touches data). Status = outcome of the action, including smoke tests. The archive
-- (ArchivePath) holds the dacpac, deploy report, forward script, rollback script and the
-- deployment.json manifest.
CREATE TABLE [deploy].[DeploymentHistory]
(
    [DeploymentId]         INT             IDENTITY (1, 1) NOT NULL,
    [Environment]          VARCHAR (20)    NOT NULL,
    [Action]               VARCHAR (20)    NOT NULL,
    [DeploymentRef]        VARCHAR (64)    NOT NULL,
    [DacVersion]           VARCHAR (50)    NOT NULL,
    [DacpacSha256]         CHAR (64)       NOT NULL,
    [PreviousDacVersion]   VARCHAR (50)    NULL,
    [PreviousDacpacSha256] CHAR (64)       NULL,
    [DeployReportSha256]   CHAR (64)       NULL,
    [RollbackScriptSha256] CHAR (64)       NULL,
    [Reversible]           BIT             NULL,
    [CommitSha]            CHAR (40)       NULL,
    [PipelineId]           VARCHAR (50)    NULL,
    [ArchivePath]          NVARCHAR (400)  NULL,
    [Status]               VARCHAR (20)    NOT NULL,
    -- 1 when the target schema equals DacVersion after this action (even if smoke tests then
    -- failed). The latest such row is the environment's current version.
    [SchemaApplied]        BIT             NOT NULL,
    [StartedAtUtc]         DATETIME2 (3)   NOT NULL,
    [CompletedAtUtc]       DATETIME2 (3)   NOT NULL CONSTRAINT [DF_DeploymentHistory_CompletedAtUtc] DEFAULT (SYSUTCDATETIME()),
    [DeployedBy]           NVARCHAR (128)  NOT NULL CONSTRAINT [DF_DeploymentHistory_DeployedBy] DEFAULT (ORIGINAL_LOGIN()),
    [Notes]                NVARCHAR (4000) NULL,
    -- Shared UAT databases (brief §9.3): the composition deployed, as JSON: the develop commit
    -- and each feature branch at its commit (scripts/compose.py). NULL for other deployments.
    [Composition]          NVARCHAR (MAX)  NULL,
    CONSTRAINT [PK_DeploymentHistory] PRIMARY KEY CLUSTERED ([DeploymentId] ASC),
    -- CHECK constraints are written as OR terms in the order SQL Server stores them: an IN (...)
    -- list is normalised by the engine and would make every publish drop and re-create them.
    CONSTRAINT [CK_DeploymentHistory_Action] CHECK ([Action] = 'adopt' OR [Action] = 'rollback' OR [Action] = 'deploy'),
    CONSTRAINT [CK_DeploymentHistory_Status] CHECK ([Status] = 'Failed' OR [Status] = 'Succeeded'),
    -- uat = UAT 1 (its original name, kept so its history stays one chain), uat2 = UAT 2,
    -- rc = release-candidate database (brief §9.3, §9.6; scripts/lib.sh env_history_name).
    CONSTRAINT [CK_DeploymentHistory_Environment]
        CHECK ([Environment] = 'rc' OR [Environment] = 'uat2' OR [Environment] = 'test' OR [Environment] = 'uat'
               OR [Environment] = 'ci' OR [Environment] = 'dev'),
    CONSTRAINT [CK_DeploymentHistory_Completed] CHECK ([CompletedAtUtc] >= [StartedAtUtc])
);
GO
