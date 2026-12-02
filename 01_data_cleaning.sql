/* =====================================================================
   EXP-PODVID-014  |  Podcast Video-First Discovery Feed A/B Test
   01_data_cleaning.sql   (SQLite syntax; needs SQLite >= 3.25 for window functions)

   Tables expected in the database
     users_experiment_map(User_ID, Variant, Region, Premium_Status, Account_Age_Days)
     daily_user_activity(Date, User_ID, Podcast_Minutes_Listened,
                         Music_Minutes_Listened, Discovery_Feed_Clicks, App_Crashes)

   File layout: every statement starts with a "-- @query <name>" marker so the
   notebook can run them one by one. Run top to bottom, or paste any single
   statement into DB Browser for SQLite.

   Cleaning rules (PRD Section 5, Step 1)
     1. Drop exact duplicate user-days (keep one).
     2. Drop orphan rows (User_ID not in the user map; cannot be assigned a variant).
     3. Exclude rows with Podcast_Minutes_Listened > 1,440 (more than 24h in a day).
        NULL podcast minutes are kept in the row (music/clicks/crashes/active day
        still valid) but contribute nothing to podcast sums; they are counted and reported.
     4. Standardize Region with UPPER(TRIM()) and re-map to the 5 canonical names.
     5. Leave Account_Age_Days NULLs as NULL (no imputation).
     6. Users with zero activity rows stay in the analysis as zeros (intent-to-treat).
   ===================================================================== */


/* ---------------------------------------------------------------------
   PART A. AUDIT (run before cleaning)
   --------------------------------------------------------------------- */

-- @query audit_row_counts
-- COUNT(*) vs COUNT(DISTINCT): one row per enrolled user expected in the map.
SELECT
    (SELECT COUNT(*)                FROM users_experiment_map)   AS map_rows,
    (SELECT COUNT(DISTINCT User_ID) FROM users_experiment_map)   AS map_distinct_users,
    (SELECT COUNT(*)                FROM daily_user_activity)    AS activity_rows,
    (SELECT COUNT(DISTINCT User_ID) FROM daily_user_activity)    AS activity_distinct_users;

-- @query audit_orphans
-- Anti-join: activity rows whose User_ID is not in the user map.
SELECT COUNT(*) AS orphan_rows
FROM daily_user_activity a
LEFT JOIN users_experiment_map u ON a.User_ID = u.User_ID
WHERE u.User_ID IS NULL;

-- @query audit_duplicate_user_days
-- User-days that appear more than once. "extra_rows" is what rule 1 removes.
SELECT COUNT(*)            AS duplicated_user_days,
       SUM(n - 1)          AS extra_rows
FROM (
    SELECT User_ID, Date, COUNT(*) AS n
    FROM daily_user_activity
    GROUP BY User_ID, Date
    HAVING COUNT(*) > 1
);

-- @query audit_duplicates_are_exact
-- Confirms duplicates are FULLY identical rows (0 = every duplicated user-day is an exact copy).
SELECT COUNT(*) AS user_days_with_conflicting_values
FROM (
    SELECT User_ID, Date
    FROM daily_user_activity
    GROUP BY User_ID, Date
    HAVING COUNT(*) > 1
       AND COUNT(DISTINCT IFNULL(Podcast_Minutes_Listened, -1) || '|' || Music_Minutes_Listened
                          || '|' || Discovery_Feed_Clicks || '|' || App_Crashes) > 1
);

-- @query audit_value_issues
-- Nulls and impossible values.
SELECT
    SUM(CASE WHEN Podcast_Minutes_Listened IS NULL  THEN 1 ELSE 0 END) AS null_podcast_minutes,
    SUM(CASE WHEN Podcast_Minutes_Listened > 1440   THEN 1 ELSE 0 END) AS podcast_over_1440,
    SUM(CASE WHEN Podcast_Minutes_Listened < 0
              OR Music_Minutes_Listened   < 0
              OR Discovery_Feed_Clicks    < 0
              OR App_Crashes              < 0       THEN 1 ELSE 0 END) AS negative_values
FROM daily_user_activity;

-- @query audit_region_labels
-- Raw Region labels (shows the casing / whitespace problem).
SELECT '[' || Region || ']' AS raw_region_label, COUNT(*) AS users
FROM users_experiment_map
GROUP BY Region
ORDER BY users DESC;

-- @query audit_missing_age
SELECT COUNT(*) AS users_missing_account_age
FROM users_experiment_map
WHERE Account_Age_Days IS NULL;


/* ---------------------------------------------------------------------
   PART B. CLEANING LOG (sequential waterfall; every step reconciles)
   --------------------------------------------------------------------- */

-- @query cleaning_log
WITH ranked AS (
    SELECT *,
           ROW_NUMBER() OVER (
               PARTITION BY User_ID, Date
               ORDER BY IFNULL(Podcast_Minutes_Listened, -1),
                        Music_Minutes_Listened, Discovery_Feed_Clicks, App_Crashes
           ) AS rn
    FROM daily_user_activity
),
after_dedup AS (
    SELECT * FROM ranked WHERE rn = 1
),
after_orphans AS (
    SELECT a.*
    FROM after_dedup a
    INNER JOIN users_experiment_map u ON a.User_ID = u.User_ID
),
after_impossible AS (
    SELECT * FROM after_orphans
    WHERE Podcast_Minutes_Listened IS NULL OR Podcast_Minutes_Listened <= 1440
)
SELECT 1 AS step, 'Raw activity rows'                                  AS stage,
       (SELECT COUNT(*) FROM daily_user_activity)                       AS rows_after,
       0                                                                AS rows_removed
UNION ALL
SELECT 2, 'Drop exact duplicate user-days',
       (SELECT COUNT(*) FROM after_dedup),
       (SELECT COUNT(*) FROM daily_user_activity) - (SELECT COUNT(*) FROM after_dedup)
UNION ALL
SELECT 3, 'Drop orphan rows (User_ID not in map)',
       (SELECT COUNT(*) FROM after_orphans),
       (SELECT COUNT(*) FROM after_dedup) - (SELECT COUNT(*) FROM after_orphans)
UNION ALL
SELECT 4, 'Drop impossible podcast minutes (> 1,440)',
       (SELECT COUNT(*) FROM after_impossible),
       (SELECT COUNT(*) FROM after_orphans) - (SELECT COUNT(*) FROM after_impossible)
UNION ALL
SELECT 5, 'Retained rows with NULL podcast minutes (reported, not dropped)',
       (SELECT COUNT(*) FROM after_impossible),
       0
ORDER BY step;

-- @query cleaning_log_null_podcast_retained
-- Number of NULL podcast-minute rows that remain in the clean table.
WITH ranked AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY User_ID, Date
                                 ORDER BY IFNULL(Podcast_Minutes_Listened, -1)) AS rn
    FROM daily_user_activity
)
SELECT COUNT(*) AS null_podcast_rows_in_clean_table
FROM ranked r
INNER JOIN users_experiment_map u ON r.User_ID = u.User_ID
WHERE r.rn = 1 AND r.Podcast_Minutes_Listened IS NULL;


/* ---------------------------------------------------------------------
   PART C. USER-LEVEL METRIC TABLE (one row per enrolled user, 2,000 rows)
   Metrics are computed over the 14-day window; inactive days count as zero.
   LEFT JOIN from the user table keeps users with no activity (as zeros).
   --------------------------------------------------------------------- */

-- @query user_metrics
WITH clean_users AS (
    SELECT
        User_ID,
        Variant,
        CASE UPPER(TRIM(Region))
            WHEN 'NORTH AMERICA' THEN 'North America'
            WHEN 'EUROPE'        THEN 'Europe'
            WHEN 'LATAM'         THEN 'LATAM'
            WHEN 'APAC'          THEN 'APAC'
            WHEN 'MEA'           THEN 'MEA'
        END AS Region,
        Premium_Status,
        Account_Age_Days                       -- NULLs intentionally left as NULL
    FROM users_experiment_map
),
deduped_activity AS (
    SELECT *,
           ROW_NUMBER() OVER (
               PARTITION BY User_ID, Date
               ORDER BY IFNULL(Podcast_Minutes_Listened, -1),
                        Music_Minutes_Listened, Discovery_Feed_Clicks, App_Crashes
           ) AS rn
    FROM daily_user_activity
),
clean_activity AS (
    SELECT
        d.User_ID,
        d.Date,
        d.Podcast_Minutes_Listened AS podcast_min,
        d.Music_Minutes_Listened   AS music_min,
        d.Discovery_Feed_Clicks    AS clicks,
        d.App_Crashes              AS crashes
    FROM deduped_activity d
    INNER JOIN clean_users u ON d.User_ID = u.User_ID      -- drops orphans
    WHERE d.rn = 1                                          -- drops exact duplicates
      AND (d.Podcast_Minutes_Listened IS NULL
           OR d.Podcast_Minutes_Listened <= 1440)           -- drops impossible values
),
user_totals AS (
    SELECT
        u.User_ID, u.Variant, u.Region, u.Premium_Status, u.Account_Age_Days,
        COALESCE(SUM(a.podcast_min), 0)                                       AS total_podcast_min,
        COALESCE(SUM(a.music_min),   0)                                       AS total_music_min,
        COALESCE(SUM(a.clicks),      0)                                       AS total_clicks,
        COALESCE(SUM(a.crashes),     0)                                       AS total_crashes,
        COUNT(a.Date)                                                         AS active_days,
        COALESCE(SUM(CASE WHEN a.podcast_min > 0 THEN 1 ELSE 0 END), 0)       AS podcast_days
    FROM clean_users u
    LEFT JOIN clean_activity a ON u.User_ID = a.User_ID
    GROUP BY u.User_ID, u.Variant, u.Region, u.Premium_Status, u.Account_Age_Days
),
user_metrics AS (
    SELECT
        User_ID, Variant, Region, Premium_Status, Account_Age_Days,
        total_podcast_min / 14.0                                              AS avg_daily_podcast_min,   -- PRIMARY
        total_music_min   / 14.0                                              AS avg_daily_music_min,     -- guardrail
        total_clicks      / 14.0                                              AS avg_daily_clicks,        -- secondary
        total_crashes     / 14.0                                              AS avg_daily_crashes,       -- guardrail
        active_days       / 14.0                                              AS active_day_rate,         -- secondary + guardrail
        podcast_days                                                          AS podcast_days,            -- secondary
        CASE WHEN total_podcast_min >= 1 THEN 1 ELSE 0 END                    AS is_podcast_listener,     -- secondary (reach)
        CASE WHEN total_podcast_min + total_music_min > 0
             THEN total_podcast_min / (total_podcast_min + total_music_min) END AS podcast_share           -- secondary (NULL if no listening)
    FROM user_totals
)
SELECT * FROM user_metrics;

-- @query variant_summary
-- Quick per-variant read-out, built on the same logic as user_metrics (wrapped as a CTE chain).
WITH clean_users AS (
    SELECT User_ID, Variant FROM users_experiment_map
),
deduped_activity AS (
    SELECT *, ROW_NUMBER() OVER (
               PARTITION BY User_ID, Date
               ORDER BY IFNULL(Podcast_Minutes_Listened, -1),
                        Music_Minutes_Listened, Discovery_Feed_Clicks, App_Crashes) AS rn
    FROM daily_user_activity
),
clean_activity AS (
    SELECT d.User_ID, d.Podcast_Minutes_Listened AS podcast_min,
           d.Discovery_Feed_Clicks AS clicks, d.App_Crashes AS crashes
    FROM deduped_activity d
    INNER JOIN clean_users u ON d.User_ID = u.User_ID
    WHERE d.rn = 1
      AND (d.Podcast_Minutes_Listened IS NULL OR d.Podcast_Minutes_Listened <= 1440)
),
user_metrics AS (
    SELECT u.User_ID, u.Variant,
           COALESCE(SUM(a.podcast_min), 0) / 14.0 AS avg_daily_podcast_min,
           COALESCE(SUM(a.clicks), 0)      / 14.0 AS avg_daily_clicks,
           COALESCE(SUM(a.crashes), 0)     / 14.0 AS avg_daily_crashes
    FROM clean_users u
    LEFT JOIN clean_activity a ON u.User_ID = a.User_ID
    GROUP BY u.User_ID, u.Variant
)
SELECT
    Variant,
    COUNT(*)                                  AS users,
    ROUND(AVG(avg_daily_podcast_min), 2)      AS mean_podcast_min,
    ROUND(AVG(avg_daily_clicks), 3)           AS mean_clicks,
    ROUND(AVG(avg_daily_crashes), 4)          AS mean_crashes
FROM user_metrics
GROUP BY Variant
ORDER BY Variant;

-- @query daily_podcast_by_variant
-- Novelty-effect check (PRD 4f): average podcast minutes per ENROLLED user per calendar day.
-- Denominator is all users in the arm, so inactive users count as zero.
WITH arm_size AS (
    SELECT Variant, COUNT(*) AS n_users FROM users_experiment_map GROUP BY Variant
),
deduped AS (
    SELECT *, ROW_NUMBER() OVER (
               PARTITION BY User_ID, Date
               ORDER BY IFNULL(Podcast_Minutes_Listened, -1),
                        Music_Minutes_Listened, Discovery_Feed_Clicks, App_Crashes) AS rn
    FROM daily_user_activity
),
clean AS (
    SELECT d.Date, u.Variant, d.Podcast_Minutes_Listened AS podcast_min
    FROM deduped d
    INNER JOIN users_experiment_map u ON d.User_ID = u.User_ID
    WHERE d.rn = 1
      AND (d.Podcast_Minutes_Listened IS NULL OR d.Podcast_Minutes_Listened <= 1440)
)
SELECT c.Date, c.Variant,
       SUM(COALESCE(c.podcast_min, 0)) * 1.0 / s.n_users AS avg_podcast_min_per_user
FROM clean c
JOIN arm_size s ON c.Variant = s.Variant
GROUP BY c.Date, c.Variant
ORDER BY c.Date, c.Variant;

-- @query user_week_podcast
-- One row per enrolled user per experiment week (Week 1 = 2025-03-03..09, Week 2 = 03-10..16).
-- Average daily podcast minutes within the week (sum / 7); inactive users are zeros.
WITH deduped AS (
    SELECT *, ROW_NUMBER() OVER (
               PARTITION BY User_ID, Date
               ORDER BY IFNULL(Podcast_Minutes_Listened, -1),
                        Music_Minutes_Listened, Discovery_Feed_Clicks, App_Crashes) AS rn
    FROM daily_user_activity
),
clean AS (
    SELECT d.User_ID, d.Date, d.Podcast_Minutes_Listened AS podcast_min
    FROM deduped d
    INNER JOIN users_experiment_map u ON d.User_ID = u.User_ID
    WHERE d.rn = 1
      AND (d.Podcast_Minutes_Listened IS NULL OR d.Podcast_Minutes_Listened <= 1440)
),
weeks AS (SELECT 1 AS week UNION ALL SELECT 2)
SELECT u.User_ID, u.Variant, w.week,
       COALESCE(SUM(CASE WHEN (CAST(julianday(c.Date) - julianday('2025-03-03') AS INTEGER) / 7) + 1 = w.week
                         THEN c.podcast_min END), 0) / 7.0 AS avg_daily_podcast_min
FROM users_experiment_map u
CROSS JOIN weeks w
LEFT JOIN clean c ON c.User_ID = u.User_ID
GROUP BY u.User_ID, u.Variant, w.week;
