-- Calendar dimension, one row per day. DateKey = yyyymmdd; -1 = unknown member.
-- Names are fixed English literals so results do not depend on the session language.
CREATE TABLE [dw].[DimDate]
(
    [DateKey]    INT          NOT NULL,
    [Date]       DATE         NOT NULL,
    [Year]       SMALLINT     NOT NULL,
    [Quarter]    TINYINT      NOT NULL,
    [Month]      TINYINT      NOT NULL,
    [MonthName]  VARCHAR (10) NOT NULL,
    [DayOfMonth] TINYINT      NOT NULL,
    [DayOfWeek]  TINYINT      NOT NULL,  -- ISO: 1 = Monday ... 7 = Sunday
    [DayName]    VARCHAR (10) NOT NULL,
    [IsWeekend]  BIT          NOT NULL,
    CONSTRAINT [PK_DimDate] PRIMARY KEY CLUSTERED ([DateKey] ASC),
    CONSTRAINT [CK_DimDate_Quarter] CHECK ([Quarter] >= (1) AND [Quarter] <= (4)),
    CONSTRAINT [CK_DimDate_Month] CHECK ([Month] >= (1) AND [Month] <= (12)),
    CONSTRAINT [CK_DimDate_DayOfWeek] CHECK ([DayOfWeek] >= (1) AND [DayOfWeek] <= (7))
);
GO

CREATE UNIQUE NONCLUSTERED INDEX [UX_DimDate_Date]
    ON [dw].[DimDate] ([Date] ASC);
GO
