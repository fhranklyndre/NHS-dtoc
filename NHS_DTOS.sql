-- SCHEMA DESIGN
--CREATE DATABASE NHS_DTOC;

USE NHS_DTOC;

-- Creating Dimension Tables
CREATE TABLE dim_region(
    region_id    INT PRIMARY KEY,
	region_name  VARCHAR(100) NOT NULL
);

CREATE TABLE dim_local_authority (
    local_authority_id   INT PRIMARY KEY,
    la_name               VARCHAR(100) NOT NULL,
    region_id             INT FOREIGN KEY REFERENCES dim_region(region_id)
);

CREATE TABLE dim_hospital (
    hospital_id     INT PRIMARY KEY,
    hospital_name   VARCHAR(100) NOT NULL,
    region_id       INT FOREIGN KEY REFERENCES dim_region(region_id),
    hospital_type   VARCHAR(100)
);

CREATE TABLE dim_gp_practice( 
    gp_practice_id INT PRIMARY KEY, 
    practice_name VARCHAR(100) NOT NULL, 
    local_authority_id INT FOREIGN KEY REFERENCES dim_local_authority(local_authority_id ), 
    region_id INT FOREIGN KEY REFERENCES dim_region(region_id), 
    practice_list_size INT
);

CREATE TABLE dim_condition_cluster(
    condition_cluster_id     INT PRIMARY KEY,
    cluster_name             VARCHAR(100) NOT NULL,
    diagnosis_group          VARCHAR(100) NOT NULL

);

CREATE TABLE dim_discharge_pathway(
discharge_pathway_id         INT PRIMARY KEY,
pathway_name                         VARCHAR(60) NOT NULL,
pathway_description            VARCHAR(100) NOT NULL
);

CREATE TABLE dim_delay_reason(
    delay_reason_id                  INT PRIMARY KEY, 
	reason_name                      VARCHAR(100) NOT NULL, 
	responsible_system_category      VARCHAR(100) NOT NULL 
);

CREATE TABLE dim_bed_type(
bed_type_id              INT PRIMARY KEY,
bed_type_name        VARCHAR(50) NOT NULL
);

CREATE TABLE dim_community_service_type(
community_service_type_id            INT PRIMARY KEY,
service_name                         VARCHAR(50) NOT NULL
);

CREATE TABLE dim_patient( 
patient_id                                 INT PRIMARY KEY, 
age_band                                   VARCHAR(20) NOT NULL, 
gender                                     VARCHAR(20) NOT NULL, 
deprivation_decile                         INT CHECK(deprivation_decile BETWEEN 1 AND 10),
lives_alone_flag                           BIT, 
has_informal_carer_flag                    BIT,
gp_practice_id                             INT FOREIGN KEY REFERENCES dim_gp_practice(gp_practice_id ), 
days_to_first_gp_contact_post_discharge    INT
);

CREATE TABLE dim_date( 
date_key         INT PRIMARY KEY, 
full_date        DATE, 
year             INT, 
month            INT, 
month_name       VARCHAR(20), 
day_of_week      VARCHAR(20), 
week_start_date  DATE, 
Is_weekend       BIT,
financial_year   VARCHAR(10)
);

--Creating Fact Tables
CREATE TABLE fact_admission_episode( 
    admission_id                INT PRIMARY KEY, 
    patient_id                  INT FOREIGN KEY REFERENCES dim_patient(patient_id ), 
    hospital_id                 INT FOREIGN KEY REFERENCES dim_hospital(hospital_id ), 
    admission_date              DATE NOT NULL, 
    admission_source            VARCHAR(50) NOT NULL, 
    primary_diagnosis_code      VARCHAR(15), 
    condition_cluster_id        INT FOREIGN KEY REFERENCES dim_condition_cluster(condition_cluster_id ), 
    discharge_ready_date        DATE, 
    actual_discharge_date       DATE, 
    discharge_pathway_id        INT FOREIGN KEY REFERENCES dim_discharge_pathway(discharge_pathway_id ), 
    los_days                    INT, 
    delayed_days                INT, 
    bed_type_id                 INT FOREIGN KEY REFERENCES dim_bed_type(bed_type_id )
);

CREATE TABLE fact_discharge_delay_event (
    delay_event_id        INT PRIMARY KEY,
    admission_id          INT FOREIGN KEY REFERENCES fact_admission_episode(admission_id),
    delay_reason_id       INT FOREIGN KEY REFERENCES dim_delay_reason(delay_reason_id),
    delay_start_date      DATE NOT NULL,
    delay_end_date        DATE,
    delay_days            INT,
    responsible_system    VARCHAR(30)
);

CREATE TABLE fact_social_care_capacity(
    capacity_snapshot_id           INT PRIMARY KEY, 
    local_authority_id             INT FOREIGN KEY REFERENCES dim_local_authority(local_authority_id),
    week_start_date                DATE NOT NULL, 
    care_home_beds_available       INT, 
    home_care_hours_available      INT, 
    home_care_hours_requested      INT, 
    care_assessment_backlog_count  INT
);


CREATE TABLE fact_community_capacity(
    community_capacity_id         INT PRIMARY KEY, 
    community_service_type_id     INT FOREIGN KEY REFERENCES dim_community_service_type(community_service_type_id), 
    region_id                     INT FOREIGN KEY REFERENCES dim_region(region_id),
    week_start_date               DATE NOT NULL, 
    caseload_current              INT, 
    caseload_capacity             INT NOT NULL, 
    equipment_waitlist_count      INT, 
    avg_wait_days                 DECIMAL(5,2)
);

CREATE TABLE fact_readmission(
    readmission_id                  INT PRIMARY KEY, 
    original_admission_id           INT FOREIGN KEY REFERENCES fact_admission_episode(admission_id),
    patient_id                      INT FOREIGN KEY REFERENCES dim_patient(patient_id),
    readmission_date                DATE NOT NULL,
    days_since_discharge            INT NOT NULL, 
    readmission_diagnosis_code      VARCHAR(15) NOT NULL
);

CREATE TABLE fact_patient_feedback( 
    feedback_id               INT PRIMARY KEY, 
    admission_id              INT FOREIGN KEY REFERENCES fact_admission_episode(admission_id), 
	patient_id                INT FOREIGN KEY REFERENCES dim_patient(patient_id), 
    feedback_date             DATE NOT NULL, 
    fft_rating                INT CHECK(fft_rating BETWEEN 1 AND 5), 
    free_text_comment         VARCHAR(MAX), 
    feedback_channel          VARCHAR(30) NOT NULL
);

USE NHS_DTOC;

SELECT COUNT(*) FROM dim_region;
SELECT COUNT(*) FROM dim_local_authority;
SELECT COUNT(*) FROM dim_hospital;
SELECT COUNT(*) FROM dim_gp_practice;
SELECT COUNT(*) FROM dim_condition_cluster;
SELECT COUNT(*) FROM dim_discharge_pathway;
SELECT COUNT(*) FROM dim_delay_reason;
SELECT COUNT(*) FROM dim_bed_type;
SELECT COUNT(*) FROM dim_community_service_type;
SELECT COUNT(*) FROM dim_patient;

SELECT COUNT(*) FROM dim_date;

SELECT * FROM fact_community_capacity;

SELECT COUNT(*) FROM fact_community_capacity;
SELECT TOP 10 * FROM fact_community_capacity;

SELECT 
         week_start_date 
FROM     fact_community_capacity 
ORDER BY week_start_date ASC;

USE NHS_DTOC;
SELECT COUNT(*) 
FROM fact_social_care_capacity;

SELECT COLUMN_NAME, IS_NULLABLE 
FROM INFORMATION_SCHEMA.COLUMNS 
WHERE TABLE_NAME = 'fact_admission_episode' AND COLUMN_NAME = 'hospital_id';


SELECT COLUMN_NAME, IS_NULLABLE 
FROM INFORMATION_SCHEMA.COLUMNS 
WHERE TABLE_NAME = 'fact_admission_episode' 
AND COLUMN_NAME IN ('admission_source', 'primary_diagnosis_code');

SELECT COUNT(*) FROM fact_admission_episode;
SELECT TOP 10 * FROM fact_admission_episode;
SELECT COUNT(*) FROM fact_admission_episode WHERE discharge_ready_date > actual_discharge_date;

-- Rows loaded into the delay event table
SELECT COUNT(*) AS rows_loaded
FROM fact_discharge_delay_event;
--Observation : 29896 rows loaded

-- Total bed-days across all loaded events
SELECT SUM(delay_days) AS total_event_days
FROM   fact_discharge_delay_event;
-- Observation : 157454 total bed days across all loaded events



-- Test whether los_days could be the same thing as delayed_days
USE NHS_DTOC;

-- Among admissions whose los_days is CORRECT (agrees with its dates), count those where
-- los_days also equals delayed_days
SELECT COUNT(*) AS correct_rows_where_los_equals_delayed
FROM fact_admission_episode
WHERE los_days = DATEDIFF(day, admission_date, actual_discharge_date)
  AND los_days = delayed_days;

-- What would deleting those admissions do to this many delay events and bed-days?
-- Count the delay events attached to thise admissions, and bed-days they hold
SELECT COUNT(*) AS events, 
       SUM(e.delay_days) AS bed_days
FROM   fact_discharge_delay_event e
WHERE  e.admission_id IN (
       SELECT admission_id
	   FROM   fact_admission_episode
	   WHERE  los_days <> DATEDIFF(day, admission_date, actual_discharge_date)
);
-- Observation : Deleting the 336 rows would remove 561 events and 2,691 bed-days from the delay totals, 
-- so the cost of each bottleneck would be understated. The readmission and feedback tables 
-- aren’t loaded yet. Both point at admissions, so deleting these 366 would lose their 
-- readmissions and feedback too.

-- DATA QUALITY LOGGING TABLES
-- Two data quality logging tables. the dq_issue_log is the "case file" (1 row per known issue)
-- dq_flgged_admissions is the "evidence list" (1 row per affected admission per issue).
-- The log table must exist first, because the flag table has a foreign key to it.
CREATE TABLE dq_issue_log(
    issue_id                INT PRIMARY KEY,                -- unique ID for each issue
	table_affected          VARCHAR(100) NOT NULL,          -- table where the problem sits
	column_affected         VARCHAR(100) NOT NULL,          -- column where the problem sits
	issue_description       VARCHAR(500) NOT NULL,          -- whats wrong in plain words
	rows_affected           INT NOT NULL,                   -- how man rows are problematic
	bed_days_affected       INT NULL,                       -- size of the effect in bed-days; NULL if not measured
	action_taken            VARCHAR(500) NOT NULL,          -- what was done about it
	usage_rule              VARCHAR(500) NOT NULL,          -- advice for anyone querying the data
	status                  VARCHAR(20) NOT NULL            -- where the issue stands
	    CHECK (status IN ('Open','Documented','Repaired')), -- only these 3 values are allowed
	logged_at               DATETIME2 NOT NULL DEFAULT SYSDATETIME()  -- date and time of logging, filled in automatically
);

CREATE TABLE dq_flagged_admissions (
    issue_id       INT NOT NULL FOREIGN KEY REFERENCES dq_issue_log(issue_id),            -- which issue; must exist in the log
    admission_id   INT NOT NULL FOREIGN KEY REFERENCES fact_admission_episode(admission_id), -- which admission; must exist
    stored_value   INT NOT NULL,                              -- the problem value, as it is stored today
    correct_value  INT NOT NULL,                              -- the value we believe is correct
    PRIMARY KEY (issue_id, admission_id)                      -- the PAIR must be unique
);

-- Confirm both tables exist, and show their columns in order. Read-only.
SELECT TABLE_NAME, COLUMN_NAME, IS_NULLABLE
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_NAME IN ('dq_issue_log', 'dq_flagged_admissions')
ORDER BY TABLE_NAME, ORDINAL_POSITION;

-- Quick Check to confirm tables are empty and picks up delay_event numbers
-- Row counts of the two new tables and delay event table
SELECT 'dq_issue_log' AS table_name, COUNT(*) AS n FROM dq_issue_log
UNION ALL
SELECT 'dq_flagged_admissions', COUNT(*) FROM dq_flagged_admissions
UNION ALL
SELECT 'fact_discharge_delay_event', COUNT(*) FROM fact_discharge_delay_event;

-- Total bed-days across the loaded delay events
SELECT SUM(delay_days) AS total_event_days FROM fact_discharge_delay_event;


--Assumption_log table
-- Create the assumption_log table in NHS_DTOC.
-- Purpose: one row per assumption the analysis depends on (cost per bed-day, readmission window),
-- with its unit, its source and a rule for how to use it, so a reader can see and change each one in one place.

CREATE TABLE assumption_log (
    assumption_id     INT PRIMARY KEY,               -- unique ID for each assumption (1, 2, 3...)
    assumption_name   VARCHAR(50) NOT NULL UNIQUE,   -- short lookup name, e.g. cost_per_bed_day_central; UNIQUE stops the same assumption being added twice
    assumption_value  DECIMAL(10,2) NOT NULL         -- the number itself; DECIMAL so the cost can carry pence
        CHECK (assumption_value > 0),                -- a cost or a window of zero or less makes no sense, so refuse it
    unit              VARCHAR(30) NOT NULL,          -- what the number means, e.g. GBP per bed-day or days
    description       VARCHAR(500) NOT NULL,         -- what the assumption is, in plain words
    source            VARCHAR(500) NOT NULL,         -- where the figure came from; long enough for a full citation
    usage_rule        VARCHAR(500) NOT NULL,         -- advice for anyone querying the data
    status            VARCHAR(20) NOT NULL           -- how firmly the figure stands
        CHECK (status IN ('Published', 'Chosen')),   -- Published = taken from a cited source; Chosen = our own decision
    logged_at         DATETIME2 NOT NULL DEFAULT SYSDATETIME()  -- date and time of logging, filled in automatically
);

-- Confirm the table exists, and show its columns in order
SELECT COLUMN_NAME, DATA_TYPE, IS_NULLABLE
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_NAME = 'assumption_log'
ORDER BY ORDINAL_POSITION;


-- DQ_ISSUE_LOG
-- Filling the dq_issue_log
-- Record the two known data issues in dq_issue_log.
-- This give anyone who queries this database a written account of each issue, what was
-- done about it, and how to use the data safely.
-- Run once only: issue_id is the primary key, so a second run fails with a duplicate-key error.

INSERT INTO dq_issue_log  -- add rows to the log table
    (issue_id, table_affected, column_affected, issue_description, rows_affected,
	bed_days_affected, action_taken, usage_rule, status)
VALUES
    (1,  -- issue 1: delay events add up to more than the admission total
     'fact_discharge_delay_event',  -- table where the overstated figures sit
     'delay_days',  -- column where they sit
     'For 208 admissions the delay events add up to 1 or 2 days more than delayed_days recorded on the admission. The last event ends 1 or 2 days after actual_discharge_date, so the events overstate the delay. delayed_days agrees with the admission dates.',  -- what is wrong
     208,  -- admissions affected
     238,  -- extra bed-days: 157,454 events minus 157,216 at admission level
     'Loaded as received. Trimming events was not possible for 190 of the 208 admissions because every event lasts at least 1 day, and it would have removed delay reasons. Gap documented here and in dq_flagged_admissions.',  -- what we did
     'For admission-level delay questions use fact_admission_episode.delayed_days. For questions by delay reason use fact_discharge_delay_event, whose total is 238 bed-days (about 0.15 percent) above the admission total (157,454 versus 157,216).',  -- advice for users
     'Documented'),  -- status: known and recorded, nothing to repair
    (2,  -- issue 2: inflated length of stay
     'fact_admission_episode',  -- table where the wrong values sit
     'los_days',  -- column where they sit
     'For 366 admissions los_days was stored as exactly 8, 10 or 15 times the stay implied by the dates (actual_discharge_date minus admission_date). The dates agree with delayed_days in every row, so the dates are the trusted source.',  -- what is wrong
     366,  -- admissions affected
     (SELECT SUM(los_days - DATEDIFF(day, admission_date, actual_discharge_date))  -- excess bed-days, measured from the data
      FROM fact_admission_episode
      WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date)),  -- only the wrong rows
     'Original values recorded in dq_flagged_admissions (issue 2); los_days then recalculated from the dates for those 366 admissions only. See status for progress.',  -- what we do
     'After the repair los_days equals DATEDIFF(day, admission_date, actual_discharge_date) for every admission. The original wrong values are kept in dq_flagged_admissions where issue_id = 2.',  -- advice for users
     'Open'); -- status: repair not done yet

-- Show what was written
SELECT issue_id, table_affected, column_affected, rows_affected, bed_days_affected, status, logged_at
FROM dq_issue_log; 

-- Record the day-29 pile-up in dq_issue_log as issue 3. Run once only (issue_id is the primary key).
USE NHS_DTOC;  -- point this tab at the project database

INSERT INTO dq_issue_log  -- add one row to the log table
    (issue_id, table_affected, column_affected, issue_description, rows_affected,
     bed_days_affected, action_taken, usage_rule, status)  -- 9 columns; logged_at fills itself in
VALUES
    (3,  -- issue 3: day-29 pile-up in readmissions
     'fact_readmission',  -- table where it sits
     'days_since_discharge',  -- column where it sits
     'Day 29 after discharge holds 61 readmissions, against 7 to 16 on each neighbouring day (26 to 33). The excess, roughly 50 rows, comes from how the synthetic data was generated: return times above 29 days were capped at 29. It is not a real-world pattern.',  -- what is wrong
     61,  -- rows on the pile-up day (the excess alone is an estimate, so the countable figure is used)
     NULL,  -- bed-days not measured: this affects counts by day, not bed-day totals
     'Data left as loaded. Documented only: the rows are valid readmissions, and the cap only changes which day they fall on.',  -- what we did
     'Do not read the day-29 spike as a finding, and do not build day-level charts or thresholds around day 29. The 30-day count includes these rows, because day 29 lies inside the window.',  -- advice for users
     'Documented');  -- status: known and recorded, nothing to repair

-- Show the log: expect 3 rows, with issue 3 marked Documented
SELECT issue_id, table_affected, rows_affected, status FROM dq_issue_log ORDER BY issue_id;
/* Observation: readmissions by day, days 26-33: 7, 12, 9, 61, 11, 14, 12, 16. Day 29 is a spike
   (about 50 rows above its neighbours), caused by the generator capping return times at 29 days.
   Day 30 holds 11 rows, so including day 30 in "30-day readmission" adds about 0.6% (1,854 -> 1,865).
   Definition chosen: a 30-day readmission includes day 30 (days_since_discharge <= 30). */



-- DQ_FLAGGED_ADMISSIONS
--Record every affected admission, with the wrong value and the correct value side by side.
-- Run once only: the pair (issue_id, admission_id) is the primary key, so a second run fails.

-- Issue 1: admissions whose events add up to more than delayed_days
INSERT INTO dq_flagged_admissions (issue_id, admission_id, stored_value, correct_value)  -- the 4 columns we fill
SELECT 1,  -- tag every row below as issue 1
       a.admission_id,  -- the affected admission
       SUM(e.delay_days),  -- stored_value: what the events add up to (overstated)
       a.delayed_days  -- correct_value: the admission figure, which matches its dates
FROM fact_admission_episode a
JOIN fact_discharge_delay_event e ON e.admission_id = a.admission_id  -- attach each admission to its events
GROUP BY a.admission_id, a.delayed_days  -- one row per admission
HAVING SUM(e.delay_days) <> a.delayed_days;  -- keep only admissions where the two disagree

-- Issue 2: admissions whose los_days disagrees with their dates
INSERT INTO dq_flagged_admissions (issue_id, admission_id, stored_value, correct_value)  -- the same 4 columns
SELECT 2,  -- tag every row below as issue 2
       admission_id,  -- the affected admission
       los_days,  -- stored_value: the inflated value as it is stored today
       DATEDIFF(day, admission_date, actual_discharge_date)  -- correct_value: the stay implied by the dates
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date); 

--VERIFY THE EVIDENCE
-- Check 1: rows flagged per issue must equal rows_affected in the log
SELECT l.issue_id, l.rows_affected, COUNT(f.admission_id) AS flagged_rows
FROM dq_issue_log l
LEFT JOIN dq_flagged_admissions f ON f.issue_id = l.issue_id  -- LEFT JOIN so an issue with no flags would still show
GROUP BY l.issue_id, l.rows_affected;

-- Check 2: issue 1 extra bed-days (stored minus correct)
SELECT SUM(stored_value - correct_value) AS extra_bed_days
FROM dq_flagged_admissions
WHERE issue_id = 1;

-- Check 3: issue 2 ratios must reproduce what pandas found
SELECT stored_value / correct_value AS ratio, COUNT(*) AS n  -- whole-number division is exact: the ratios are clean multiples
FROM dq_flagged_admissions
WHERE issue_id = 2
GROUP BY stored_value / correct_value
ORDER BY ratio;

-- Quick checks before the repair commences
-- Capture the "before" figures for the los_days repair. 

-- Excess measured directly from the admissions table; expect 54,242
SELECT SUM(los_days - DATEDIFF(day, admission_date, actual_discharge_date)) AS excess_los_days
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

-- Excess measured from the evidence list, an independent check; expect 54,242
SELECT SUM(stored_value - correct_value) AS excess_from_flags
FROM dq_flagged_admissions
WHERE issue_id = 2;

-- Total length of stay across all admissions as it is stored today
SELECT SUM(los_days) AS total_los_before FROM fact_admission_episode;


-- Repair los_days for the 366 admissions in dq_flagged_admissions
-- Nothing is permanent until COMMIT; ROLLBACK undoes everything since BEGIN.

BEGIN TRANSACTION;  -- start the safety net

UPDATE a  -- change rows in the admissions table, referred to as "a"
SET a.los_days = f.correct_value  -- set los_days to the date-based value in the evidence list
FROM fact_admission_episode a
JOIN dq_flagged_admissions f ON f.admission_id = a.admission_id  -- match each admission to its evidence row
WHERE f.issue_id = 2;  -- only the los_days issue

SELECT @@ROWCOUNT AS rows_updated;  -- rows t
he UPDATE changed; must come immediately after it


-- check the result while the transaction is still open
SELECT COUNT(*) AS remaining_mismatches  -- admissions whose los_days still disagrees with the dates
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

SELECT SUM(los_days) AS total_los_after FROM fact_admission_episode;  

SELECT @@TRANCOUNT AS open_transactions;  -- this tab still holds the open transaction

-- Undo everything since BEGIN TRANSACTION: los_days returns to its original values
ROLLBACK TRANSACTION;

-- Confirm the rollback worked. 
SELECT @@TRANCOUNT AS open_transactions;  -- expect 0: no transaction left open

-- Admissions whose los_days disagrees with the dates
SELECT COUNT(*) AS mismatches_restored
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

-- Capture the figures needed to check the repair
-- Excess measured directly from the admissions table; expect 54,242
SELECT SUM(los_days - DATEDIFF(day, admission_date, actual_discharge_date)) AS excess_los_days
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

-- Excess measured from the evidence list, an independent check; expect 54,242
SELECT SUM(stored_value - correct_value) AS excess_from_flags
FROM dq_flagged_admissions
WHERE issue_id = 2;

-- Total length of stay across all admissions as it is stored today
SELECT SUM(los_days) AS total_los_before FROM fact_admission_episode;


-- Confirm the table is back to its original state before repeating the repair. 

-- Transactions open in this tab; expect 0 (if 1, run ROLLBACK TRANSACTION first)
SELECT @@TRANCOUNT AS open_transactions;

-- Admissions whose los_days disagrees with the dates; expect 366 (if 0, the repair is still applied)
SELECT COUNT(*) AS mismatches_restored
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

-- Repair los_days for the 366 admissions in dq_flagged_admissions (issue 2),
-- with the before-and-after reconciliation built in.
-- Run as ONE highlighted block. It leaves the transaction OPEN: nothing is permanent
-- until you run COMMIT, and ROLLBACK undoes it.

-- Variables hold values for the length of this batch only
DECLARE @mismatches_before INT;  -- wrong rows before the repair
DECLARE @total_before BIGINT;    -- total los_days before the repair
DECLARE @excess_expected BIGINT; -- excess recorded in the evidence list
DECLARE @rows_updated INT;       -- rows the UPDATE changes
DECLARE @total_after BIGINT;     -- total los_days after the repair
DECLARE @mismatches_after INT;   -- wrong rows after the repair

-- Safety gate 1: refuse to run if a transaction is already open in this tab
IF @@TRANCOUNT > 0
BEGIN
    PRINT 'STOPPED: a transaction is already open. Run ROLLBACK TRANSACTION first.';  -- tell the user why
    RETURN;  -- end the batch without changing anything
END

-- Count the wrong rows as the table stands now
SELECT @mismatches_before = COUNT(*)
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

-- Safety gate 2: refuse to run unless the table is in its original state (366 wrong rows)
IF @mismatches_before <> 366
BEGIN
    PRINT 'STOPPED: expected 366 wrong rows before the repair.';  -- tell the user why
    RETURN;  -- end the batch without changing anything
END

-- Capture the totals BEFORE changing anything
SELECT @total_before = SUM(CAST(los_days AS BIGINT)) FROM fact_admission_episode;  -- measured, not derived
SELECT @excess_expected = SUM(CAST(stored_value - correct_value AS BIGINT))        -- excess recorded in the evidence list
FROM dq_flagged_admissions WHERE issue_id = 2;

BEGIN TRANSACTION;  -- start the safety net

UPDATE a  -- change rows in the admissions table, referred to as "a"
SET a.los_days = f.correct_value  -- set los_days to the date-based value from the evidence list
FROM fact_admission_episode a
JOIN dq_flagged_admissions f ON f.admission_id = a.admission_id  -- match each admission to its evidence row
WHERE f.issue_id = 2;  -- only the los_days issue

SET @rows_updated = @@ROWCOUNT;  -- save the row count immediately, before any other statement resets it

-- Measure the state after the change, inside the open transaction
SELECT @total_after = SUM(CAST(los_days AS BIGINT)) FROM fact_admission_episode;
SELECT @mismatches_after = COUNT(*)
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

-- Show every check in one table
SELECT @rows_updated AS rows_updated,                                    -- expect 366
       @mismatches_after AS remaining_mismatches,                        -- expect 0
       @total_before AS total_before,                                    -- compare with your 365,928
       @total_after AS total_after,                                      -- compare with 311,686
       @excess_expected AS excess_expected,                              -- expect 54,242
       @total_before - @total_after AS actual_drop,                      -- how much the total fell
       CASE WHEN @total_before - @total_after = @excess_expected         -- did the drop equal the excess exactly?
            THEN 'RECONCILES' ELSE 'DOES NOT RECONCILE' END AS verdict,
       @@TRANCOUNT AS open_transactions;                                 -- expect 1: transaction still open



-- Make the los_days repair permanent and update the log to match.
-- Run in the SAME tab as the repair script, because the open transaction belongs to this tab.
-- Both changes sit inside the same transaction, so they commit together or not at all.

-- Mark issue 2 as repaired, so the log matches the data
UPDATE dq_issue_log
SET status = 'Repaired'  -- was 'Open' until now
WHERE issue_id = 2;      -- only the los_days issue

-- Safety check before committing: exactly one log row should have changed
SELECT @@ROWCOUNT AS log_rows_updated;

-- Make both changes permanent
COMMIT TRANSACTION;

-- Confirm no transaction is left open
SELECT @@TRANCOUNT AS open_transactions;

/* Observation: los_days repaired for the 366 admissions logged under issue 2.
   Method: originals recorded first in dq_flagged_admissions (stored_value), then an UPDATE inside
   a transaction using the date-based value (correct_value), with the checks built into one script.
   Results: rows_updated = 366, remaining mismatches = 0, total los_days fell from 365,928 to
   311,686, a drop of exactly 54,242 = the excess recorded in the log, so no other row changed.
   Committed together with the dq_issue_log status change to 'Repaired'.
   Lesson: capture the "before" figures from the table BEFORE the repair; the first attempt had no
   measured "before" total, so it was rolled back and redone. */


-- Prove the repair is permanent and the evidence survived. Read-only.
-- Wrong rows left in the admissions table;
SELECT COUNT(*) AS remaining_mismatches
FROM fact_admission_episode
WHERE los_days <> DATEDIFF(day, admission_date, actual_discharge_date);

-- The flag table must still hold the ORIGINAL inflated values, not the repaired ones;
-- ratio = original / now, so every row should show 8, 10 or 15
SELECT TOP 5 f.admission_id,
       f.stored_value AS original_los,           -- the value before the repair
       a.los_days AS los_now,                    -- the value now
       f.stored_value / a.los_days AS ratio      -- should be 8, 10 or 15
FROM dq_flagged_admissions f
JOIN fact_admission_episode a ON a.admission_id = f.admission_id
WHERE f.issue_id = 2;

-- Final state of the log
SELECT issue_id, table_affected, column_affected, rows_affected, bed_days_affected, status
FROM dq_issue_log
ORDER BY issue_id;  -- Issue 1 Documented and issue 2 Repaired

/* Observation: post-commit verification of the los_days repair (issue 2).
   remaining mismatches = 0; dq_flagged_admissions still holds the original inflated values
   (original / current los_days = 8, 10 or 15 on every row sampled); dq_issue_log shows issue 1
   'Documented' (208 admissions, 238 bed-days) and issue 2 'Repaired' (366 admissions, 54,242 bed-days).
   Both issues are recorded in the database itself, so anyone querying it can find them. */


-- ASSUMPTION_LOG INSERT
-- Record the three assumptions in assumption_log.
-- Purpose: store the central and low cost of a bed-day and the 30-day readmission window,
-- each with its unit, source and a usage rule, so the analysis reads them from one place.
-- Run once only: assumption_id is the primary key and assumption_name is UNIQUE.

INSERT INTO assumption_log  -- add rows to the assumptions table
    (assumption_id, assumption_name, assumption_value, unit, description, source, usage_rule, status)  -- 8 columns; logged_at fills itself in
VALUES
    (1,  -- assumption 1: central cost of a bed-day
     'cost_per_bed_day_central',  -- lookup name the analysis queries will use
     562.00,  -- value, in pounds
     'GBP per bed-day',  -- what the number means
     'Central estimate of the cost of one hospital bed-day, used to turn bed-days lost into a money figure.',  -- what it is
     'The King''s Fund, press release "Delayed discharges cost to NHS rises 7.5% to 2.7bn", 7 July 2026: latest NHS cost of a bed day, GBP 562 (2025/26). The release does not name the underlying NHS source or say whether this is an average or an excess bed-day cost.',  -- where it came from
     'Estimated cost = bed-days x this value. It is an average cost of a bed-day, not specifically the cost of an excess bed-day, so treat totals as indicative. One unit cost applies to every bottleneck, so the order of bottlenecks by cost is the same as by bed-days; the cost only changes the scale.',  -- how to use it
     'Published'),  -- taken from a cited source
    (2,  -- assumption 2: low cost of a bed-day
     'cost_per_bed_day_low',  -- lookup name
     512.00,  -- value, in pounds
     'GBP per bed-day',  -- what the number means
     'Lower estimate of the cost of one hospital bed-day (the 2022/23 figure), shown beside the central figure to give a sourced range.',  -- what it is
     'The King''s Fund, press release "Delayed discharges cost to NHS rises 7.5% to 2.7bn", 7 July 2026: the 2022/23 cost of a bed day, GBP 512. Same caveats as the central figure.',  -- where it came from
     'Use beside cost_per_bed_day_central to show a range. It is an earlier-year average, not a measured cost of an excess bed-day, so it is a plausible lower bound and not a floor.',  -- how to use it
     'Published'),  -- taken from a cited source
    (3,  -- assumption 3: the readmission window
     'readmission_window_days',  -- lookup name
     30.00,  -- value, in days
     'days',  -- what the number means
     'Number of days after discharge within which a return to hospital counts as a readmission.',  -- what it is
     'Chosen for this project, not taken from a published NHS definition. Including day 30 changes the count by 11 readmissions (1,854 to 1,865).',  -- where it came from
     'Read this value instead of typing 30 into queries. A 30-day readmission includes day 30 (days_since_discharge <= this value). Day 29 holds 61 readmissions, about 50 more than its neighbours, because the synthetic data generator capped return times at 29 days (see dq_issue_log, issue 3). Do not read the day-29 spike as a finding.',  -- how to use it, with the day-29 warning
     'Chosen');  -- our own decision
/* Observation: assumption_log created and filled with three rows: cost_per_bed_day_central (GBP 562, King's
   Fund, 7 July 2026), cost_per_bed_day_low (GBP 512, the 2022/23 figure from the same release) and
   readmission_window_days (30, a chosen definition that includes day 30). No high cost row was added,
   because no published high figure exists and a made-up one would look like data.
   The window row carries the day-29 artefact warning (dq_issue_log issue 3). */

-- Show what was written with logged_at filled in automatically
SELECT assumption_id, assumption_name, assumption_value, unit, status, logged_at
FROM assumption_log
ORDER BY assumption_id;
/* Observation: assumption_log created and filled with three rows (central cost GBP 562, low cost GBP 512,
   30-day readmission window). A test insert with a duplicate assumption_name under a new ID was refused with a
   UNIQUE KEY violation, so each assumption can exist only once. No high-cost row was added: no published
   figure exists, and an invented one would look like data. */


-- Transactions open in this tab
USE NHS_DTOC;

SELECT COUNT(*) AS rows_now FROM fact_readmission;

SELECT @@TRANCOUNT AS open_transactions;

-- Verify the load of fact_readmission against the pandas reference figures.
-- Rows loaded
SELECT COUNT(*) AS rows_loaded FROM fact_readmission;

-- Readmissions within 30 days
SELECT COUNT(*) AS within_30_days FROM fact_readmission WHERE days_since_discharge < 30;

-- Placeholder rows; expect 88
SELECT COUNT(*) AS not_recorded FROM fact_readmission WHERE readmission_diagnosis_code = 'Not Recorded';

-- Sum of days_since_discharge
SELECT SUM(days_since_discharge) AS sum_of_days FROM fact_readmission;

-- Readmissions whose date disagrees with the admission's discharge date plus the day count
SELECT COUNT(*) AS date_mismatches
FROM fact_readmission r
JOIN fact_admission_episode a ON a.admission_id = r.original_admission_id  -- attach the original admission
WHERE r.readmission_date <> DATEADD(day, r.days_since_discharge, a.actual_discharge_date);


-- FACT_PATIENT_FEEDBACK
-- Confirm fact_patient_feedback is empty before loading, and that no transaction is open. Read-only.
-- Rows currently in the table
SELECT COUNT(*) AS rows_now FROM fact_patient_feedback;

-- Transactions open in this tab
SELECT @@TRANCOUNT AS open_transactions;

-- Rows loaded; 11071
SELECT COUNT(*) AS rows_loaded FROM fact_patient_feedback;

-- Missing ratings; 340
SELECT COUNT(*) AS missing_ratings FROM fact_patient_feedback WHERE fft_rating IS NULL;

-- Missing comments; 2,015
SELECT COUNT(*) AS missing_comments FROM fact_patient_feedback WHERE free_text_comment IS NULL;

-- Sum of ratings; 31,902
SELECT SUM(fft_rating) AS sum_of_ratings FROM fact_patient_feedback;

-- Ratings of 1; 2,782
SELECT COUNT(*) AS ratings_of_1 FROM fact_patient_feedback WHERE fft_rating = 1;

-- SMS rows; 2,201
SELECT COUNT(*) AS sms_rows FROM fact_patient_feedback WHERE feedback_channel = 'SMS';

-- Distinct comments; 329 (SQL Server's default comparison ignores capital letters,
-- so a count a hair lower would be a collation effect, not a load error)
SELECT COUNT(DISTINCT free_text_comment) AS distinct_comments FROM fact_patient_feedback;

-- Longest comment in characters; 129
SELECT MAX(LEN(free_text_comment)) AS longest_comment FROM fact_patient_feedback;

-- Feedback dated before the admission's discharge; 0
SELECT COUNT(*) AS feedback_before_discharge
FROM fact_patient_feedback f
JOIN fact_admission_episode a ON a.admission_id = f.admission_id  -- attach each feedback row to its admission
WHERE f.feedback_date < a.actual_discharge_date;

-- Feedback whose patient differs from its admission's patient; 0
SELECT COUNT(*) AS patient_mismatches
FROM fact_patient_feedback f
JOIN fact_admission_episode a ON a.admission_id = f.admission_id  -- attach each feedback row to its admission
WHERE f.patient_id <> a.patient_id;

/* Observation: fact_patient_feedback verified after load. Rows, missing ratings and comments, sum of ratings,
   ratings of 1, SMS rows, distinct comments and longest comment all matched the pandas reference figures.
   Joined to fact_admission_episode: 0 feedback rows dated before discharge and 0 patient mismatches. */



-- Final row-count check across every table in NHS_DTOC
-- Purpose: confirm the whole database holds what we expect before moving to analysis.
USE NHS_DTOC;  -- point this tab at the project database

-- One row per table, with its row count and the figure we expect
SELECT 'dim_region' AS table_name, COUNT(*) AS n, 7 AS expected FROM dim_region
UNION ALL SELECT 'dim_local_authority', COUNT(*), 15 FROM dim_local_authority
UNION ALL SELECT 'dim_hospital', COUNT(*), 12 FROM dim_hospital
UNION ALL SELECT 'dim_gp_practice', COUNT(*), 90 FROM dim_gp_practice
UNION ALL SELECT 'dim_condition_cluster', COUNT(*), 12 FROM dim_condition_cluster
UNION ALL SELECT 'dim_discharge_pathway', COUNT(*), 5 FROM dim_discharge_pathway
UNION ALL SELECT 'dim_delay_reason', COUNT(*), 16 FROM dim_delay_reason
UNION ALL SELECT 'dim_bed_type', COUNT(*), 8 FROM dim_bed_type
UNION ALL SELECT 'dim_community_service_type', COUNT(*), 8 FROM dim_community_service_type
UNION ALL SELECT 'dim_patient', COUNT(*), 15500 FROM dim_patient
UNION ALL SELECT 'dim_date', COUNT(*), 1096 FROM dim_date
UNION ALL SELECT 'fact_admission_episode', COUNT(*), 20000 FROM fact_admission_episode
UNION ALL SELECT 'fact_discharge_delay_event', COUNT(*), 29896 FROM fact_discharge_delay_event
UNION ALL SELECT 'fact_social_care_capacity', COUNT(*), 7512 FROM fact_social_care_capacity
UNION ALL SELECT 'fact_community_capacity', COUNT(*), 8792 FROM fact_community_capacity
UNION ALL SELECT 'fact_readmission', COUNT(*), 2728 FROM fact_readmission
UNION ALL SELECT 'fact_patient_feedback', COUNT(*), 11071 FROM fact_patient_feedback
UNION ALL SELECT 'dq_issue_log', COUNT(*), 2 FROM dq_issue_log
UNION ALL SELECT 'dq_flagged_admissions', COUNT(*), 574 FROM dq_flagged_admissions;  -- 208 + 366

/* Observation: final row-count check run across all 19 tables in NHS_DTOC (10 dimensions plus dim_date,
   5 fact tables, fact_readmission, fact_patient_feedback, dq_issue_log, dq_flagged_admissions).
   Every count matched its expected figure. The loading phase is complete and verified. */