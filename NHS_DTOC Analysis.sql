-- Header: how much does including day 30 change the 30-day readmission count? Read-only.
-- Purpose: check that up_to_day_29 reproduces the 1,854 from pandas, and measure what day 30 adds.
USE NHS_DTOC;  -- point this tab at the project database

-- Readmissions on each day from 26 to 33 after discharge, to see what sits around the boundary
SELECT days_since_discharge, COUNT(*) AS readmissions  -- one row per day, with how many patients came back that day
FROM fact_readmission
WHERE days_since_discharge BETWEEN 26 AND 33           -- a window around the 30-day boundary
GROUP BY days_since_discharge                          -- count rows per day
ORDER BY days_since_discharge;                         -- show the days in order

-- The two candidate definitions side by side
SELECT SUM(CASE WHEN days_since_discharge <= 29 THEN 1 ELSE 0 END) AS up_to_day_29,  -- stops at day 29
       SUM(CASE WHEN days_since_discharge <= 30 THEN 1 ELSE 0 END) AS up_to_day_30,  -- includes day 30
       COUNT(*) AS all_readmissions                                                   -- every readmission
FROM fact_readmission;

/* Observation: readmissions pile up on day 29 (61 rows, against roughly 10-15 on neighbouring days).
   Cause: the synthetic generator capped the short-return group at 29 days, so every draw above 29 landed
   on day 29. This is an artefact of how the data was built, not a real-world pattern, and should not be
   interpreted as a finding. Definition chosen: a 30-day readmission includes day 30 (days_since_discharge <= 30). */


--ANALYSIS PHASE
-- 1. Which delay reason costs the most bed-days, and what is that worth in money?
-- Purpose: rank every delay reason by total bed-days lost, show its category and its share of all
-- bed-days, and give an indicative cost using the unit costs stored in assumption_log.
-- Control total: the bed-days column must add up to 157,454.
USE NHS_DTOC;

SELECT dr.reason_name,                                  -- the delay reason
       dr.responsible_system_category,                  -- which system the reason belongs to
       SUM(de.delay_days) AS total_bed_days,            -- bed-days lost to this reason
       CAST(SUM(de.delay_days) * 100.0                  -- this reason's bed-days as a percentage; 100.0 forces decimal division
            / SUM(SUM(de.delay_days)) OVER ()           -- divided by the bed-days of ALL reasons together
            AS DECIMAL(5,1)) AS share_of_total_pct,     -- share of the total, to one decimal place
       SUM(de.delay_days) *                             -- bed-days multiplied by the central unit cost
           (SELECT assumption_value FROM assumption_log
            WHERE assumption_name = 'cost_per_bed_day_central') AS est_cost_central_gbp,  -- central cost, read from assumption_log
       SUM(de.delay_days) *                             -- bed-days multiplied by the low unit cost
           (SELECT assumption_value FROM assumption_log
            WHERE assumption_name = 'cost_per_bed_day_low') AS est_cost_low_gbp           -- low cost, read from assumption_log
FROM fact_discharge_delay_event de                      -- one row per delay event
LEFT JOIN dim_delay_reason dr                           -- attach the reason name and category
       ON dr.delay_reason_id = de.delay_reason_id       -- match each event to its reason
GROUP BY dr.reason_name, dr.responsible_system_category -- one result row per reason
ORDER BY total_bed_days DESC;                           -- biggest first

-- Control total: bed-days across all events; the total_bed_days column above must add up to this
SELECT SUM(delay_days) AS control_total   -- expect 157,454
FROM fact_discharge_delay_event;

SELECT SUM(total_bed_days) AS total   -- expect 157,454
FROM fact_discharge_delay_event;


-- 1. Bed-days and indicative cost by responsible system (category).
-- Purpose: roll the 16 delay reasons up into 5 categories, with each category's share of all bed-days
-- and an indicative cost using the unit costs stored in assumption_log. Read-only.
-- Control total: the bed-days column must add up to 157,454.

SELECT dr.responsible_system_category,                  -- the system responsible for the delay (one row per category)
       SUM(de.delay_days) AS total_bed_days,            -- bed-days lost to this category
       CAST(SUM(de.delay_days) * 100.0                  -- this category's bed-days as a percentage; 100.0 forces decimal division
            / SUM(SUM(de.delay_days)) OVER ()           -- divided by the bed-days of ALL categories together
            AS DECIMAL(5,1)) AS share_of_total_pct,     -- share of the total, to one decimal place
       SUM(de.delay_days) *                             -- bed-days multiplied by the central unit cost
           (SELECT assumption_value FROM assumption_log                    -- look up a value in the assumptions table
            WHERE assumption_name = 'cost_per_bed_day_central')            -- the row holding the central cost
           AS est_cost_central_gbp,                     -- indicative central cost in pounds
       SUM(de.delay_days) *                             -- bed-days multiplied by the low unit cost
           (SELECT assumption_value FROM assumption_log                    -- look up a value in the assumptions table
            WHERE assumption_name = 'cost_per_bed_day_low')                -- the row holding the low cost
           AS est_cost_low_gbp                          -- indicative low cost in pounds
FROM fact_discharge_delay_event de                      -- one row per delay event
LEFT JOIN dim_delay_reason dr                           -- attach each event's reason and its category
       ON dr.delay_reason_id = de.delay_reason_id       -- match each event to its reason
GROUP BY dr.responsible_system_category                 -- one result row per category
ORDER BY total_bed_days DESC;                           -- biggest category first

/* Observation: bed-days and indicative cost by responsible system. Social Care accounts for 63,030 bed-days
   (40% of 157,454), followed by Community Health (42,954), Hospital Internal (25,894), Patient-Family
   (19,409) and Primary Care (6,167). Indicative cost: GBP [central total] at the central unit cost of GBP 562
   per bed-day, or GBP [low total] at GBP 512. The category totals reconcile to the control total of 157,454.
   The shares were computed with SUM(SUM(...)) OVER (), which divides each category by the grand total;
   100.0 (not 100) is needed so SQL Server does decimal and not whole-number division. */


-- 2. Bed-days by Category within each age band
-- Do different kinds of patients get held up for different reasons?

-- Check the three-table join does not repeat or lose events.
-- Count events and bed-days after joining events -> admissions -> patients; both must equal the event table's own figures
SELECT COUNT(*) AS events_after_join,              
       SUM(de.delay_days) AS bed_days_after_join   
FROM fact_discharge_delay_event de                 -- one row per delay event
JOIN fact_admission_episode a                      -- attach each event's admission
  ON a.admission_id = de.admission_id              -- match on the admission id
JOIN dim_patient p                                 -- attach each admission's patient
  ON p.patient_id = a.patient_id;                  -- match on the patient id

-- Share of each delay category's bed-days within each age band.
-- Purpose: test whether different age groups are held up for different reasons.
-- Method: join events -> admissions -> patients -> reasons, group by age band and category, and divide
-- each group's bed-days by its own age band's total (PARTITION BY restarts the total for each band).
-- Checks: 30 rows; bed-days add up to 157,454; each band's shares add up to about 100.
SELECT p.age_band,                                                  -- the patient's age group
       dr.responsible_system_category,                              -- the system responsible for the delay
       SUM(de.delay_days) AS total_bed_days,                        -- bed-days lost for this age band and category
       CAST(SUM(de.delay_days) * 100.0                              -- this group's bed-days as a percentage; 100.0 forces decimal division
            / SUM(SUM(de.delay_days)) OVER (PARTITION BY p.age_band) -- divided by the total of the SAME age band
            AS DECIMAL(5,1)) AS share_within_band_pct               -- share within the band, one decimal place
FROM fact_discharge_delay_event de                                  -- one row per delay event
JOIN fact_admission_episode a                                       -- attach each event's admission
  ON a.admission_id = de.admission_id                               -- match on the admission id
JOIN dim_patient p                                                  -- attach each admission's patient
  ON p.patient_id = a.patient_id                                    -- match on the patient id
JOIN dim_delay_reason dr                                            -- attach each event's reason and its category
  ON dr.delay_reason_id = de.delay_reason_id                        -- match on the delay reason id
GROUP BY p.age_band, dr.responsible_system_category                 -- one row per age band and category
ORDER BY p.age_band, total_bed_days DESC;                           -- bands in order, biggest category first within each

/* Observation:
   Method: bed-days by age band and responsible-system category, each as a share of its own band (PARTITION BY).
   Result: the mix is essentially the same in every band: Social Care 39.2-40.8% (overall 40.0%), Community
   Health 25.9-28.2% (27.3%), Hospital Internal 16.2-17.3% (16.4%), Patient-Family 11.5-12.9% (12.3%),
   Primary Care 3.4-4.3% (3.9%). The largest gap from the overall share is 1.4 points (Community Health in
   18-39, the smallest band, where chance alone moves a share by roughly 1 point).
   Bed-days by band follow the age mix of patients (75-84: 30.4% of bed-days, 30.0% of patients), so raw
   totals by band would mislead and shares are the right measure.
   Checks: 30 rows; bed-days add up to 157,454; Social Care (63,030) and Community Health (42,954) reproduce
   the category roll-up. */


-- 3. How much delay does each discharge pathway generate per admission?
-- Anchor figures for the pathway analysis, taken from the admissions table alone. 
SELECT COUNT(*) AS admissions,                                   -- every admission
       SUM(CASE WHEN delayed_days > 0 THEN 1 ELSE 0 END)         -- count 1 for each admission that was delayed at all
           AS delayed_admissions,                                
       SUM(delayed_days) AS delayed_days_total                   -- admission-level bed-days lost
FROM fact_admission_episode;                                     -- one row per admission


-- Delay by discharge pathway, from the admissions table alone.
-- Question: which discharge pathways are delayed most often, and how many bed-days does each lose per admission?
-- Method: group admissions by pathway; delay rate = delayed admissions / that pathway's own admissions.
-- Control totals: admissions 20,000; delayed admissions 13,998; delayed bed-days 157,216.

SELECT p.pathway_name,                                        -- the pathway's name
       p.pathway_description,                                 -- what the pathway means in plain words
       COUNT(*) AS admissions,                                -- admissions on this pathway
       SUM(CASE WHEN a.delayed_days > 0 THEN 1 ELSE 0 END)    -- count 1 for each admission that was delayed at all
           AS delayed_admissions,                             -- admissions on this pathway that were delayed
       CAST(SUM(CASE WHEN a.delayed_days > 0 THEN 1 ELSE 0 END) * 100.0  -- delayed count as a percentage; 100.0 forces decimal division
            / COUNT(*)                                        -- divided by ALL admissions on the SAME pathway
            AS DECIMAL(5,1)) AS pct_delayed,                  -- the pathway's delay rate, one decimal place
       SUM(a.delayed_days) AS delayed_bed_days,               -- bed-days lost on this pathway
       CAST(SUM(a.delayed_days) * 1.0 / COUNT(*)              -- bed-days lost, times 1.0 so the division is decimal, over admissions
            AS DECIMAL(5,1)) AS bed_days_per_admission        -- average bed-days lost per admission on this pathway
FROM fact_admission_episode a                                 -- one row per admission
JOIN dim_discharge_pathway p                                  -- attach the pathway's name and description
  ON p.discharge_pathway_id = a.discharge_pathway_id          -- match on the pathway id
GROUP BY p.discharge_pathway_id, p.pathway_name, p.pathway_description  -- one row per pathway; selected non-aggregated columns must be listed
ORDER BY p.discharge_pathway_id;                              -- pathways in their natural order
/* Observation: 
   Which discharge pathways are delayed most often, and how many bed-days does each lose per admission?
   Method: fact_admission_episode joined to dim_discharge_pathway only (the events table is deliberately not
   used, so each admission is counted once); delay rate = delayed admissions / that pathway's own admissions.
   Result: delay rate rises with the support a discharge needs: Pathway 0 21.1%, Pathway 1 67.8%, Pathway 2
   84.6%, Pathway 3 91.8%, Complex Discharge 89.5%. Bed-days per admission: 2.3, 7.5, 9.6, 10.3, 10.2.
   Among delayed admissions the average delay is about 11 days on every pathway (10.9-11.4), so the difference
   comes from how often delays occur, not how long they last. Pathway 2 loses the most bed-days in total
   (50,387, 32.0% of 157,216) because it is the largest pathway; Pathway 3 is worst per admission.
   Checks: admissions 20,000; delayed admissions 13,998; delayed bed-days 157,216 (the admission-level total,
   238 below the event-level 157,454, see dq_issue_log issue 1).
   Caveat: synthetic data in which delay probability was set per pathway (about 22/68/85/92/90%), so this shows
   the method recovers a built-in pattern, not a finding about the real NHS. */


-- 3. Are patients on different pathways held up for different reasons?
-- Check the four-table join neither repeats nor loses events. Read-only.
-- Count events and bed-days after joining events -> admissions -> pathways -> reasons
SELECT COUNT(*) AS events_after_join,                       
       SUM(de.delay_days) AS bed_days_after_join            
FROM fact_discharge_delay_event de                          -- one row per delay event
JOIN fact_admission_episode a                               -- attach each event's admission
  ON a.admission_id = de.admission_id                       -- match on the admission id
JOIN dim_discharge_pathway p                                -- attach each admission's pathway
  ON p.discharge_pathway_id = a.discharge_pathway_id        -- match on the pathway id
JOIN dim_delay_reason dr                                    -- attach each event's reason and category
  ON dr.delay_reason_id = de.delay_reason_id;               -- match on the delay reason id

-- Share of each delay category's bed-days within each discharge pathway.
-- Question: are patients on different discharge pathways held up for different reasons?
-- Method: join events -> admissions -> pathways -> reasons, group by pathway and category, and divide
-- each group's bed-days by its own pathway's total (PARTITION BY restarts the total for each pathway).
-- Checks: 25 rows; bed-days add up to 157,454; each pathway's shares add up to about 100.
SELECT p.pathway_name,                                                  -- the discharge pathway
       dr.responsible_system_category,                                  -- the system responsible for the delay
       SUM(de.delay_days) AS total_bed_days,                            -- bed-days lost for this pathway and category
       CAST(SUM(de.delay_days) * 100.0                                  -- this group's bed-days as a percentage; 100.0 forces decimal division
            / SUM(SUM(de.delay_days)) OVER (PARTITION BY p.discharge_pathway_id)  -- divided by the total of the SAME pathway
            AS DECIMAL(5,1)) AS share_within_pathway_pct                -- share within the pathway, one decimal place
FROM fact_discharge_delay_event de                                      -- one row per delay event
JOIN fact_admission_episode a                                           -- attach each event's admission
  ON a.admission_id = de.admission_id                                   -- match on the admission id
JOIN dim_discharge_pathway p                                            -- attach each admission's pathway
  ON p.discharge_pathway_id = a.discharge_pathway_id                    -- match on the pathway id
JOIN dim_delay_reason dr                                                -- attach each event's reason and category
  ON dr.delay_reason_id = de.delay_reason_id                            -- match on the delay reason id
GROUP BY p.discharge_pathway_id, p.pathway_name, dr.responsible_system_category  -- one row per pathway and category
ORDER BY p.discharge_pathway_id, total_bed_days DESC;                   -- pathways in order, biggest category first within each

/* Observation: 
   Are patients on different discharge pathways held up for different reasons?
   Method: delay-event bed-days by pathway and responsible-system category, each as a share of its own pathway.
   Result: the mix is essentially the same on every pathway. Social Care is 39.3-42.2% (overall 40.0%),
   Community Health 26.5-27.9%, Hospital Internal 15.7-17.1%, Patient-Family 11.5-12.7%, Primary Care 3.4-4.3%.
   Pathway 0 (simple discharge, no new support needed) has 42.2% Social Care, which a real simple discharge
   would not. Its 2-point excess is within chance (about 1,700 events; chance moves a 40% share by about 1.2
   points, and 25 cells were compared).
   Checks: 25 rows; bed-days add up to 157,454; category totals match the roll-up; each pathway's total here
   exceeds its admission-level delayed_bed_days by 17/43/86/48/44 = 238, the issue 1 gap.
   Limitation: in this synthetic dataset, delay category does not depend on the patient's profile or pathway
   (only the delay rate does, see the pathway delay-rate query), so "which bottleneck for which patient
   profile" has no signal to find. */


-- 4. does delayed GP follow-up correlate with 30-day readmission?
-- Pre-checks for the GP-wait and readmission question. 
-- Check 1: can one admission have more than one readmission row? Equal counts mean no, so a join cannot repeat an admission
SELECT COUNT(*) AS readmission_rows,                                    -- every readmission row
       COUNT(DISTINCT original_admission_id) AS admissions_readmitted   -- different admissions that came back
FROM fact_readmission;                                                  -- one row per readmission

-- Check 2: the GP wait column, so the buckets can be designed around its real range and gaps
SELECT COUNT(*) AS patients,                                            -- every patient
       SUM(CASE WHEN days_to_first_gp_contact_post_discharge IS NULL   -- count 1 for each patient with no recorded wait
                THEN 1 ELSE 0 END) AS missing_waits,                   -- a missing wait would fall into the wrong bucket
       MIN(days_to_first_gp_contact_post_discharge) AS shortest_wait,  
       MAX(days_to_first_gp_contact_post_discharge) AS longest_wait    
FROM dim_patient;                                                       -- one row per patient


-- 30-day readmission rate by how long patients waited for their first GP contact.
-- Question: does a longer wait for the first GP contact go with a higher 30-day readmission rate?
-- Method: an inner query builds one row per admission (its GP-wait bucket, and whether it was readmitted
-- inside the window); the outer query then groups by bucket. The window is read from assumption_log.
-- Control totals: admissions add up to 20,000; readmitted-in-window adds up to 1,865.

SELECT x.gp_wait_bucket,                                    -- the wait group, as a readable label
       COUNT(*) AS admissions,                              -- admissions in this group
       SUM(x.readmitted_in_window) AS readmitted_in_window, -- of those, how many came back inside the window
       CAST(SUM(x.readmitted_in_window) * 100.0             -- that count as a percentage; 100.0 forces decimal division
            / COUNT(*)                                      -- divided by all admissions in the same group
            AS DECIMAL(5,1)) AS readmission_rate_pct        -- the group's readmission rate, one decimal place
FROM (                                                      -- inner query: one row per admission
    SELECT a.admission_id,                                  -- the admission
           CASE WHEN p.days_to_first_gp_contact_post_discharge <= 2  THEN 1   -- sort number for ordering: waited 0-2 days
                WHEN p.days_to_first_gp_contact_post_discharge <= 7  THEN 2   -- waited 3-7 days
                WHEN p.days_to_first_gp_contact_post_discharge <= 14 THEN 3   -- waited 8-14 days
                WHEN p.days_to_first_gp_contact_post_discharge >= 15 THEN 4   -- waited 15 or more days
                ELSE 5 END AS bucket_no,                    -- 5 catches a missing wait, so it cannot land in the 15+ group
           CASE WHEN p.days_to_first_gp_contact_post_discharge <= 2  THEN '0-2 days'    -- label for the same group
                WHEN p.days_to_first_gp_contact_post_discharge <= 7  THEN '3-7 days'    -- label
                WHEN p.days_to_first_gp_contact_post_discharge <= 14 THEN '8-14 days'   -- label
                WHEN p.days_to_first_gp_contact_post_discharge >= 15 THEN '15+ days'    -- label
                ELSE 'Not recorded' END AS gp_wait_bucket,  -- label for a missing wait
           CASE WHEN r.days_since_discharge <=              -- came back within the window?
                     (SELECT assumption_value FROM assumption_log      -- read the window from the assumptions table
                      WHERE assumption_name = 'readmission_window_days') -- the row holding the 30-day window
                THEN 1 ELSE 0 END AS readmitted_in_window   -- 1 = readmitted in window; 0 = not (a NULL comparison also gives 0)
    FROM fact_admission_episode a                           -- one row per admission
    JOIN dim_patient p                                      -- attach the patient (where the GP wait lives)
      ON p.patient_id = a.patient_id                        -- match on the patient id
    LEFT JOIN fact_readmission r                            -- keep admissions that never came back
      ON r.original_admission_id = a.admission_id           -- match a readmission to its original admission
) AS x                                                      -- the inner query behaves like a small table called x
GROUP BY x.bucket_no, x.gp_wait_bucket                      -- one row per wait group
ORDER BY x.bucket_no;                                       -- shortest wait first (labels alone would sort as text)

/* Observation: 
   Does a longer wait for the first GP contact go with a higher 30-day readmission rate?
   Method: admissions bucketed by days_to_first_gp_contact_post_discharge; LEFT JOIN to fact_readmission so
   admissions that never came back stay in the denominator; readmitted = days_since_discharge <= the window read
   from assumption_log (30).
   Result: the rate rises at every step: 0-2 days 5.0% (171/3,412), 3-7 days 7.5% (642/8,535), 8-14 days 11.7%
   (680/5,796), 15+ days 16.5% (372/2,257). Patients waiting 15+ days were readmitted at 3.3 times the rate of
   those seen within 2 days; the gap is more than ten times what chance would produce at these group sizes.
   Checks: admissions add up to 20,000; readmissions in window add up to 1,865; no missing waits (no 'Not
   recorded' row); no admission repeated by the join.
   Caveat: synthetic data in which readmission risk was multiplied by 0.7/1.0/1.6/2.3 across these groups, so
   this shows the method recovers a built-in effect. The wait was generated independently of age and
   condition, so the comparison is not confounded here; in real data it would need adjusting.
   Association, not proof of cause. */


-- 5. Does strained social or community care capacity go with worse delays?
-- Which regions have hospitals, and which have local authorities? 
-- Question: can delays and capacity be matched by region? A region with capacity data but no hospital cannot be matched.

SELECT r.region_id,                                          -- the region's id
       r.region_name,                                        -- the region's name
       COUNT(DISTINCT h.hospital_id) AS hospitals,           -- hospitals in the region (DISTINCT because the two joins below can repeat rows)
       COUNT(DISTINCT la.local_authority_id) AS local_authorities  -- local authorities in the region
FROM dim_region r                                            -- one row per region
LEFT JOIN dim_hospital h                                     -- keep a region even if it has no hospital
  ON h.region_id = r.region_id                               -- match hospitals to their region
LEFT JOIN dim_local_authority la                             -- keep a region even if it has no local authority
  ON la.region_id = r.region_id                              -- match local authorities to their region
GROUP BY r.region_id, r.region_name                          -- one row per region
ORDER BY r.region_id;                                        -- regions in order

-- How many submission rows does each local authority have per week? 
-- Purpose: several rows per week would repeat every delay row in a join, so capacity must be reduced first.

SELECT COUNT(*) AS la_week_pairs,                            -- different local authority + week pairs; expect about 2,340 (15 x 156)
       MIN(n) AS fewest_rows,                                -- fewest rows any pair has; expect 1
       MAX(n) AS most_rows,                                  -- most rows any pair has; expect 5
       CAST(AVG(n * 1.0) AS DECIMAL(4,2)) AS average_rows    -- average rows per pair; 1.0 forces decimal division; expect about 3.2
FROM (
    SELECT local_authority_id, week_start_date,              -- the pair
           COUNT(*) AS n                                     -- rows (submissions) for that pair
    FROM fact_social_care_capacity                           -- one row per submission
    GROUP BY local_authority_id, week_start_date             -- one row per pair
) AS per_week;                                               -- the inner query behaves like a small table


-- Contrast the largest value with the typical value in four capacity columns. 
-- Purpose: a column with a multiplied outlier shows a maximum many times its average
-- Can the capacity columns I plan to use as strain gauges be trusted?(Outlier check)

SELECT 'care_home_beds_available' AS column_name,         -- label for the column being tested
       AVG(care_home_beds_available * 1.0) AS avg_value,  -- typical value; * 1.0 stops whole-number averaging
       MAX(care_home_beds_available) AS max_value         -- largest value
FROM fact_social_care_capacity                            -- social care weekly returns
UNION ALL                                                 -- stack the next column's row underneath
SELECT 'home_care_hours_requested',                       -- label
       AVG(home_care_hours_requested * 1.0),              -- typical value
       MAX(home_care_hours_requested)                     -- largest value
FROM fact_social_care_capacity                            -- same table
UNION ALL                                                 -- stack
SELECT 'equipment_waitlist_count',                        -- label
       AVG(equipment_waitlist_count * 1.0),               -- typical value
       MAX(equipment_waitlist_count)                      -- largest value
FROM fact_community_capacity                              -- community weekly capacity
UNION ALL                                                 -- stack
SELECT 'caseload_current',                                -- label
       AVG(caseload_current * 1.0),                       -- typical value
       MAX(caseload_current)                              -- largest value
FROM fact_community_capacity;                             -- same table
/* Observation: 
   Question: are the capacity columns planned as strain gauges free of multiplied outliers?
   Method: compared each column's maximum with its average.
   Result: care_home_beds_available max 2,180 vs average 143.1 (15.2x) and equipment_waitlist_count max 552 vs
   average 15.6 (35.5x) contain multiplied outliers; home_care_hours_requested (2.4x) and caseload_current (2.5x) do not.
   Decision: strain is measured with home-care hours requested / available and caseload / capacity, avoiding the
   damaged columns. The outliers are already loaded in SQL Server and have no second column to recompute them
   from, so they will be logged as data-quality issues (flag or exclude), not repaired. */

-- Contrast the largest value with the typical value in both strain denominators. 
-- Purpose: strain = requested / available and caseload / capacity, so an inflated bottom number would make a ratio look too relaxed.
SELECT 'home_care_hours_available' AS column_name,         -- label for the column being tested
       AVG(home_care_hours_available * 1.0) AS avg_value,  -- typical value; * 1.0 stops whole-number averaging
       MAX(home_care_hours_available) AS max_value,        -- largest value
       CAST(MAX(home_care_hours_available) * 1.0           -- largest value as a decimal
            / AVG(home_care_hours_available * 1.0)         -- divided by the typical value
            AS DECIMAL(5,1)) AS max_over_avg               -- the largest as a multiple of the typical
FROM fact_social_care_capacity                             -- social care weekly returns
UNION ALL                                                  -- stack the next column's row underneath
SELECT 'caseload_capacity',                                -- label
       AVG(caseload_capacity * 1.0),                       -- typical value
       MAX(caseload_capacity),                             -- largest value
       CAST(MAX(caseload_capacity) * 1.0 / AVG(caseload_capacity * 1.0) AS DECIMAL(5,1))  -- the largest as a multiple of the typical
FROM fact_community_capacity;                              -- community weekly capacity
/* Observation: 
   Question: are the strain-ratio denominators free of multiplied outliers?
   Result: home_care_hours_available max 6,889 vs average 2,906.2 (2.4x); caseload_capacity max 383 vs average
   180.24 (2.1x), matching the earlier pandas check. Together with home_care_hours_requested (2.4x) and
   caseload_current (2.5x), all four columns used for strain (hours requested / available, caseload / capacity)
   are sound. care_home_beds_available (15.2x) and equipment_waitlist_count (35.5x) are not, and are not used. */

--	Bed-days lost by hospital region and week
-- Question: how much delay does each region lose in each week?
-- Method: a CTE (a named inner query) groups admissions by the hospital's region and the Monday of the week
-- the patient became fit to leave.
-- Controls: about 948 region-weeks (6 regions x 158 weeks; fewer if a thin edge week is empty);

WITH delay_week AS (                                    -- name the inner query delay_week
    SELECT h.region_id,                                 -- region of the hospital the patient was in
           d.week_start_date,                           -- Monday of the week the patient became fit to leave
           COUNT(*) AS admissions,                      -- admissions that became ready that week
           SUM(a.delayed_days) AS delayed_days_total    -- delay days lost by those admissions
    FROM fact_admission_episode a                       -- one row per admission
    JOIN dim_hospital h                                 -- attach the hospital's region
      ON h.hospital_id = a.hospital_id                  -- match on the hospital id
    JOIN dim_date d                                     -- attach the calendar week
      ON d.full_date = a.discharge_ready_date           -- match on the day the patient became fit to leave
    GROUP BY h.region_id, d.week_start_date             -- one row per region and week
)
SELECT COUNT(*) AS region_weeks,                        -- region-week rows; expect up to 948
       COUNT(DISTINCT region_id) AS regions,            -- (South West has no hospital)
       COUNT(DISTINCT week_start_date) AS weeks,        
       SUM(admissions) AS admissions,                   
       (SELECT COUNT(*) FROM fact_admission_episode)    -- all admissions in the table
           - SUM(admissions) AS admissions_lost_to_join, -- admissions whose ready date falls outside dim_date; expect a handful
       SUM(delayed_days_total) AS delayed_days_total,   -- expect a little under 157,216
       MIN(admissions) AS fewest_admissions,            -- thinnest region-week, probably an edge week
       MAX(admissions) AS most_admissions               -- busiest region-week
FROM delay_week;                                        -- read the CTE like a table
/* Observation: delay by hospital region and week. All 20,000 admissions matched a calendar week (0 lost),
   delayed days add up to 157,216 (the admission-level total). 920 region-weeks across 6 regions (South West has
   no hospital) and 155 weeks; busiest region-week 37 admissions, thinnest 1. The weeks stop short of the 157
   capacity weeks (cause not yet confirmed). */

-- Social care strain by region and week
-- Question: how stretched was home care in each region in each week?
-- Method: two chained CTEs. la_week reduces the resubmitted returns to one row per local authority per week;
-- social_week adds those up by region and week and divides hours requested by hours available.
-- Assumption: a week's figure is the AVERAGE across that authority's submissions, because there is no
-- submission date from which to pick the latest.
-- Controls: social_week has 1,099 rows (7 regions x 157 weeks, South West included for now).
WITH la_week AS (                                            -- first CTE: one row per local authority per week
    SELECT s.local_authority_id,                             -- the local authority
           s.week_start_date,                                -- the Monday of the week
           AVG(s.home_care_hours_requested * 1.0) AS avg_requested,  -- average hours requested across submissions; * 1.0 stops whole-number averaging
           AVG(s.home_care_hours_available * 1.0) AS avg_available   -- average hours available across the same submissions
    FROM fact_social_care_capacity s                         -- one row per weekly submission
    WHERE s.home_care_hours_requested IS NOT NULL            -- keep only submissions with BOTH figures, so the top and bottom
      AND s.home_care_hours_available IS NOT NULL            -- of the ratio come from the same submissions
    GROUP BY s.local_authority_id, s.week_start_date         -- one row per local authority and week
),
social_week AS (                                             -- second CTE: one row per region per week
    SELECT la.region_id,                                     -- the region
           w.week_start_date,                                -- the Monday of the week
           SUM(w.avg_requested) AS requested_total,          -- hours requested across the region's authorities
           SUM(w.avg_available) AS available_total,          -- hours available across the region's authorities
           SUM(w.avg_requested)                              -- strain = requested hours ...
               / NULLIF(SUM(w.avg_available), 0) AS social_strain  -- ... divided by available; NULLIF turns a zero divisor into NULL, not an error
    FROM la_week w                                           -- read the first CTE like a table
    JOIN dim_local_authority la                              -- attach each authority's region
      ON la.local_authority_id = w.local_authority_id        -- match on the local authority id
    GROUP BY la.region_id, w.week_start_date                 -- one row per region and week
)
SELECT COUNT(*) AS region_weeks,                             -- expect 1,099
       COUNT(DISTINCT region_id) AS regions,                 -- expect 7
       COUNT(DISTINCT week_start_date) AS weeks,             -- expect 157
       (SELECT COUNT(*) FROM la_week) AS la_weeks,           -- authority-weeks kept; at most 2,355, a few fewer if every submission in one was missing a figure
       CAST(MIN(social_strain) AS DECIMAL(5,2)) AS lowest_strain,   -- calmest region-week
       CAST(MAX(social_strain) AS DECIMAL(5,2)) AS highest_strain,  -- most strained region-week
       CAST(AVG(social_strain) AS DECIMAL(5,2)) AS average_strain   -- typical region-week
FROM social_week;                                            -- read the second CTE like a table
/* Observation: Social care strain (home-care hours requested / available) by region and week: 1,099 region-weeks (7 x 157);
   2,343 of 2,355 authority-weeks kept (12 dropped because every submission lacked one of the two figures);
   strain 0.83 to 1.61, average 1.21. 
   Assumption: a week's figure is the average across an authority's
   resubmitted returns, because there is no submission date from which to pick the latest. */


-- 6. do delays rise with strain?
-- Delay per admission by quartile of social care strain.
-- Question: are the region-weeks when home care was most strained also the weeks with more delay per admission?
-- Method: chained CTEs build delay by region-week, strain by region-week, the two joined on region and week,
-- and a strain quartile for each region-week (NTILE(4): quartile 1 = least strained, 4 = most strained).
-- Delay per admission is then taken from SUMMED totals in each quartile, never from an average of weekly averages.
-- Controls: admissions across the four quartiles add up to 20,000 less any admissions in weeks present on only
-- one side (expect only a handful); the four region_weeks counts differ by at most 1.

WITH delay_week AS (                                        -- CTE 1: delay by hospital region and week
    SELECT h.region_id,                                     -- region of the hospital the patient was in
           d.week_start_date,                               -- Monday of the week the patient became fit to leave
           COUNT(*) AS admissions,                          -- admissions that became ready that week
           SUM(a.delayed_days) AS delayed_days_total        -- delay days lost by those admissions
    FROM fact_admission_episode a                           -- one row per admission
    JOIN dim_hospital h                                     -- attach the hospital's region
      ON h.hospital_id = a.hospital_id                      -- match on the hospital id
    JOIN dim_date d                                         -- attach the calendar week
      ON d.full_date = a.discharge_ready_date               -- match on the day the patient became fit to leave
    GROUP BY h.region_id, d.week_start_date                 -- one row per region and week
),
la_week AS (                                                -- CTE 2: one row per local authority per week
    SELECT s.local_authority_id,                            -- the local authority
           s.week_start_date,                               -- the Monday of the week
           AVG(s.home_care_hours_requested * 1.0) AS avg_requested,  -- average hours requested across submissions
           AVG(s.home_care_hours_available * 1.0) AS avg_available   -- average hours available across the same submissions
    FROM fact_social_care_capacity s                        -- one row per weekly submission
    WHERE s.home_care_hours_requested IS NOT NULL           -- keep only submissions with BOTH figures,
      AND s.home_care_hours_available IS NOT NULL           -- so top and bottom of the ratio come from the same rows
    GROUP BY s.local_authority_id, s.week_start_date        -- one row per local authority and week
),
social_week AS (                                            -- CTE 3: one row per region per week
    SELECT la.region_id,                                    -- the region
           w.week_start_date,                               -- the Monday of the week
           SUM(w.avg_requested)                             -- strain = hours requested across the region's authorities ...
               / NULLIF(SUM(w.avg_available), 0) AS social_strain  -- ... divided by hours available; NULLIF turns a zero divisor into NULL
    FROM la_week w                                          -- read CTE 2 like a table
    JOIN dim_local_authority la                             -- attach each authority's region
      ON la.local_authority_id = w.local_authority_id       -- match on the local authority id
    GROUP BY la.region_id, w.week_start_date                -- one row per region and week
),
joined AS (                                                 -- CTE 4: delay and strain side by side
    SELECT dw.region_id,                                    -- the region
           dw.week_start_date,                              -- the week
           dw.admissions,                                   -- admissions that became ready that week
           dw.delayed_days_total,                           -- delay days they lost
           sw.social_strain                                 -- home care strain in that region and week
    FROM delay_week dw                                      -- delay side
    JOIN social_week sw                                     -- strain side; the inner join keeps only region-weeks on BOTH sides
      ON sw.region_id = dw.region_id                        -- match on region
     AND sw.week_start_date = dw.week_start_date            -- and on week
    WHERE sw.social_strain IS NOT NULL                      -- a missing strain cannot be ranked
),
quartiled AS (                                              -- CTE 5: add the strain quartile
    SELECT j.region_id,                                     -- the region
           j.week_start_date,                               -- the week
           j.admissions,                                    -- admissions that week
           j.delayed_days_total,                            -- delay days that week
           j.social_strain,                                 -- the strain
           NTILE(4) OVER (ORDER BY j.social_strain) AS strain_quartile  -- rank by strain, cut into 4 equal groups
    FROM joined j                                           -- read CTE 4 like a table
)
SELECT q.strain_quartile,                                   -- 1 = least strained quarter of region-weeks, 4 = most strained
       COUNT(*) AS region_weeks,                            -- region-weeks in this quartile
       CAST(MIN(q.social_strain) AS DECIMAL(5,2)) AS lowest_strain,   -- calmest week in the quartile
       CAST(MAX(q.social_strain) AS DECIMAL(5,2)) AS highest_strain,  -- most strained week in the quartile
       SUM(q.admissions) AS admissions,                     -- admissions in this quartile
       SUM(q.delayed_days_total) AS delayed_days_total,     -- delay days in this quartile
       CAST(SUM(q.delayed_days_total) * 1.0                 -- delay days as a decimal ...
            / SUM(q.admissions) AS DECIMAL(5,2)) AS delay_days_per_admission  -- ... divided by admissions: the delay measure
FROM quartiled q                                            -- read CTE 5 like a table
GROUP BY q.strain_quartile                                  -- one row per quartile
ORDER BY q.strain_quartile;                                 -- least strained first

-- Account for the one region-week and one admission the join dropped, and measure the noise.
-- Purpose: the quartile query covered 919 of 920 region-weeks and 19,999 of 20,000 admissions; this tests the explanation.

-- Admissions that became ready before the first capacity week (3 Jan 2022)
SELECT COUNT(*) AS admissions_before_capacity_starts,   -- admissions in the week beginning 27 Dec 2021
       SUM(delayed_days) AS delay_days                  -- their delay days
FROM fact_admission_episode                             -- one row per admission
WHERE discharge_ready_date < '2022-01-03';              -- ready date before the first capacity week

-- Spread of delay days across admissions, to judge how much a quartile average moves by chance
SELECT CAST(AVG(delayed_days * 1.0) AS DECIMAL(5,2)) AS mean_delay,  
       CAST(STDEV(delayed_days) AS DECIMAL(5,2)) AS sd_delay        
FROM fact_admission_episode;                            -- one row per admission

/* Observation: 
   Question: are the region-weeks when home care was most strained also the weeks with more delay
   per admission?
   Method: delay (admission-level delayed_days, by hospital region and week of becoming fit to leave) joined to
   social care strain (home-care hours requested / available, by region and week) on region and week; region-weeks
   ranked into strain quartiles with NTILE(4); delay per admission taken from summed totals in each quartile.
   Result: delay days per admission 7.88, 7.80, 7.86, 7.91 across quartiles 1-4 (overall 7.86): no trend. The gap
   between the most and least strained quartiles is +0.03 and the spread across all four is 0.11, within chance
   (margin of error of about 0.12 per quartile on a rough estimate).
   Controls: 919 of 920 region-weeks, 19,999 of 20,000 admissions and 157,212 of 157,216 delay days matched; the
   dropped week is probably the one beginning 27 Dec 2021, before capacity data starts (to be confirmed).
   Caveat: synthetic data in which, by my reading of the generator, delay events never read the capacity tables.
   This is a recovered null, not a finding about the real NHS. Strain and delay were compared in the same week
   only; no lag was tested, and South West is excluded because it has no hospital. */

-- Is calendar time hiding a link between strain and delay?
WITH delay_week AS (                                        -- CTE 1: delay by hospital region and week
    SELECT h.region_id,                                     -- region of the hospital the patient was in
           d.week_start_date,                               -- Monday of the week the patient became fit to leave
           COUNT(*) AS admissions,                          -- admissions that became ready that week
           SUM(a.delayed_days) AS delayed_days_total        -- delay days lost by those admissions
    FROM fact_admission_episode a                           -- one row per admission
    JOIN dim_hospital h                                     -- attach the hospital's region
      ON h.hospital_id = a.hospital_id                      -- match on the hospital id
    JOIN dim_date d                                         -- attach the calendar week
      ON d.full_date = a.discharge_ready_date               -- match on the day the patient became fit to leave
    GROUP BY h.region_id, d.week_start_date                 -- one row per region and week
),
la_week AS (                                                -- CTE 2: one row per local authority per week
    SELECT s.local_authority_id,                            -- the local authority
           s.week_start_date,                               -- the Monday of the week
           AVG(s.home_care_hours_requested * 1.0) AS avg_requested,  -- average hours requested across submissions
           AVG(s.home_care_hours_available * 1.0) AS avg_available   -- average hours available across the same submissions
    FROM fact_social_care_capacity s                        -- one row per weekly submission
    WHERE s.home_care_hours_requested IS NOT NULL           -- keep only submissions with BOTH figures,
      AND s.home_care_hours_available IS NOT NULL           -- so top and bottom of the ratio come from the same rows
    GROUP BY s.local_authority_id, s.week_start_date        -- one row per local authority and week
),
social_week AS (                                            -- CTE 3: one row per region per week
    SELECT la.region_id,                                    -- the region
           w.week_start_date,                               -- the Monday of the week
           SUM(w.avg_requested)                             -- strain = hours requested across the region's authorities ...
               / NULLIF(SUM(w.avg_available), 0) AS social_strain  -- ... divided by hours available; NULLIF turns a zero divisor into NULL
    FROM la_week w                                          -- read CTE 2 like a table
    JOIN dim_local_authority la                             -- attach each authority's region
      ON la.local_authority_id = w.local_authority_id       -- match on the local authority id
    GROUP BY la.region_id, w.week_start_date                -- one row per region and week
),
joined AS (                                                 -- CTE 4: delay and strain side by side
    SELECT dw.region_id,                                    -- the region
           dw.week_start_date,                              -- the week
           dw.admissions,                                   -- admissions that became ready that week
           dw.delayed_days_total,                           -- delay days they lost
           sw.social_strain                                 -- home care strain in that region and week
    FROM delay_week dw                                      -- delay side
    JOIN social_week sw                                     -- strain side; the inner join keeps only region-weeks on BOTH sides
      ON sw.region_id = dw.region_id                        -- match on region
     AND sw.week_start_date = dw.week_start_date            -- and on week
    WHERE sw.social_strain IS NOT NULL                      -- a missing strain cannot be ranked
)
-- Replaces the quartiled CTE and the final SELECT: delay and strain by calendar year
SELECT YEAR(j.week_start_date) AS calendar_year,          -- the year the week's Monday falls in
       COUNT(*) AS region_weeks,                          -- region-weeks in this year
       SUM(j.admissions) AS admissions,                   -- admissions in this year
       SUM(j.delayed_days_total) AS delayed_days_total,   -- delay days in this year
       CAST(SUM(j.delayed_days_total) * 1.0               -- delay days as a decimal ...
            / SUM(j.admissions) AS DECIMAL(5,2)) AS delay_days_per_admission,  -- ... divided by admissions
       CAST(AVG(j.social_strain) AS DECIMAL(5,2)) AS average_strain           -- typical strain across the year's region-weeks
FROM joined j                                             -- read the joined CTE like a table
GROUP BY YEAR(j.week_start_date)                          -- T-SQL cannot group by the alias, so the expression is repeated
ORDER BY calendar_year;                                   -- earliest year first

/* Observation: 
   Dropped week confirmed: 1 admission (4 delay days) became ready before the first capacity week
   (3 Jan 2022), so the quartile query covered 19,999 admissions and 157,212 delay days. Spread of delay days
   across admissions: mean 7.86, sd 8.44. A quartile average has a standard error of about 0.12 (95% margin about
   0.23); the gap between two quartiles about 0.33.
   By year: delay days per admission 7.83 (2022), 7.78 (2023), 7.99 (2024) while average social care strain rose
   1.06, 1.21, 1.36. The largest year-to-year gap (0.21) is about 1.4 standard errors, within chance. The quartile
   result is therefore not hiding a time effect: no link between strain and delay in this dataset.
   2024 has 295 region-weeks (312 in other years) because admissions stop earlier (to be confirmed with the dates query). */



-- 7. Are the weeks when community services were most stretched also the weeks with more delay per admission?
--    It’s the social care query with the strain swapped. Strain is current caseload ÷ caseload capacity.
/* Two design points:
Eight services per region-week (one row per service type). Add up the caseloads across the services, then divide. 
Averaging eight separate ratios would give a small service the same weight as a large one.
Missing caseload. About 325 rows have no caseload_current. Dropping those rows removes their capacity from the 
bottom too, so the ratio still compares like with like (caseload_capacity is NOT NULL, so it needs no filter). */

-- Check the community capacity table before building strain on it. 
-- Purpose: strain needs exactly one row per service per region-week, and a count of rows with no current caseload.
SELECT COUNT(*) AS region_weeks,                        -- region-week groups
       MIN(n) AS fewest_rows,                           -- fewest services in any region-week
       MAX(n) AS most_rows                              -- most services in any region-week
FROM (
    SELECT region_id, week_start_date,                  -- the pair
           COUNT(*) AS n                                -- rows (services) for that pair
    FROM fact_community_capacity                        -- one row per service per region per week
    GROUP BY region_id, week_start_date                 -- one row per region-week
) AS per_region_week;                                   -- the inner query behaves like a small table

SELECT COUNT(*) AS rows_with_no_current_caseload        
FROM fact_community_capacity                            -- one row per service per region per week
WHERE caseload_current IS NULL;                         -- missing current caseload


--Delay per admission by quartile of community health strain.
-- Question: are the weeks when community services were most stretched also the weeks with more delay per admission?
-- Method: strain = summed current caseload / summed caseload capacity across a region's services per week; delay
-- by hospital region and week; the two joined on region and week; NTILE(4) strain quartiles (1 = least strained).
-- Controls: the same 919 region-weeks, 19,999 admissions and 157,212 delay days as the social care version.
WITH delay_week AS (                                        -- CTE 1: delay by hospital region and week (unchanged)
    SELECT h.region_id,                                     -- region of the hospital the patient was in
           d.week_start_date,                               -- Monday of the week the patient became fit to leave
           COUNT(*) AS admissions,                          -- admissions that became ready that week
           SUM(a.delayed_days) AS delayed_days_total        -- delay days lost by those admissions
    FROM fact_admission_episode a                           -- one row per admission
    JOIN dim_hospital h                                     -- attach the hospital's region
      ON h.hospital_id = a.hospital_id                      -- match on the hospital id
    JOIN dim_date d                                         -- attach the calendar week
      ON d.full_date = a.discharge_ready_date               -- match on the day the patient became fit to leave
    GROUP BY h.region_id, d.week_start_date                 -- one row per region and week
),
community_week AS (                                         -- CTE 2: community strain by region and week
    SELECT c.region_id,                                     -- the region
           c.week_start_date,                               -- the Monday of the week
           SUM(c.caseload_current * 1.0)                    -- current caseload across the region's services; * 1.0 makes the division decimal
               / NULLIF(SUM(c.caseload_capacity), 0)        -- divided by capacity across the same services; NULLIF turns a zero divisor into NULL
               AS community_strain                          -- strain above 1 means more cases than capacity
    FROM fact_community_capacity c                          -- one row per service per region per week
    WHERE c.caseload_current IS NOT NULL                    -- drop rows with no current caseload, which also removes their capacity from the bottom
    GROUP BY c.region_id, c.week_start_date                 -- one row per region and week
),
joined AS (                                                 -- CTE 3: delay and strain side by side
    SELECT dw.region_id,                                    -- the region
           dw.week_start_date,                              -- the week
           dw.admissions,                                   -- admissions that became ready that week
           dw.delayed_days_total,                           -- delay days they lost
           cw.community_strain                              -- community strain in that region and week
    FROM delay_week dw                                      -- delay side
    JOIN community_week cw                                  -- strain side; the inner join keeps only region-weeks on BOTH sides
      ON cw.region_id = dw.region_id                        -- match on region
     AND cw.week_start_date = dw.week_start_date            -- and on week
    WHERE cw.community_strain IS NOT NULL                   -- a missing strain cannot be ranked
),
quartiled AS (                                              -- CTE 4: add the strain quartile
    SELECT j.region_id,                                     -- the region
           j.week_start_date,                               -- the week
           j.admissions,                                    -- admissions that week
           j.delayed_days_total,                            -- delay days that week
           j.community_strain,                              -- the strain
           NTILE(4) OVER (ORDER BY j.community_strain) AS strain_quartile  -- rank by strain, cut into 4 equal groups
    FROM joined j                                           -- read CTE 3 like a table
)
SELECT q.strain_quartile,                                   -- 1 = least strained quarter of region-weeks, 4 = most strained
       COUNT(*) AS region_weeks,                            -- region-weeks in this quartile
       CAST(MIN(q.community_strain) AS DECIMAL(5,2)) AS lowest_strain,   -- calmest week in the quartile
       CAST(MAX(q.community_strain) AS DECIMAL(5,2)) AS highest_strain,  -- most strained week in the quartile
       SUM(q.admissions) AS admissions,                     -- admissions in this quartile
       SUM(q.delayed_days_total) AS delayed_days_total,     -- delay days in this quartile
       CAST(SUM(q.delayed_days_total) * 1.0                 -- delay days as a decimal ...
            / SUM(q.admissions) AS DECIMAL(5,2)) AS delay_days_per_admission  -- ... divided by admissions: the delay measure
FROM quartiled q                                            -- read CTE 4 like a table
GROUP BY q.strain_quartile                                  -- one row per quartile
ORDER BY q.strain_quartile;                                 -- least strained first

/* Observation: 
   Question: are the weeks when community services were most stretched also the weeks with more delay per
   admission?
   Method: community strain (summed current caseload / summed caseload capacity across a region's 8 services, rows
   with no current caseload dropped) by region and week, joined to delay by hospital region and week; region-weeks
   ranked into strain quartiles with NTILE(4).
   Result: delay days per admission 7.90, 7.83, 7.84, 7.88 across quartiles 1-4 (overall 7.86): no trend. The most
   strained quartile is 0.02 below the least strained; the spread across all four is 0.07, within chance (a gap of
   about 0.33 would be needed).
   Controls: 919 region-weeks, 19,999 admissions and 157,212 delay days, the same as the social care version; every
   region-week has 8 service rows; 325 rows had no current caseload.
   Caveat: synthetic data in which, by my reading of the generator, delay events never read the capacity tables; a
   recovered null, not a finding about the real NHS. Same-week comparison only; no lag tested. */


-- Delay per admission and community strain by calendar year.
-- Question: is calendar time hiding a link between community strain and delay?
-- Method: the same delay_week, community_week and joined CTEs as the quartile query; the final SELECT groups
-- by year instead of by strain quartile. Delay per admission comes from summed totals, never an average of weekly averages.
-- Controls: region-weeks add up to 919, admissions to 19,999 and delay days to 157,212.

WITH delay_week AS (                                        -- CTE 1: delay by hospital region and week
    SELECT h.region_id,                                     -- region of the hospital the patient was in
           d.week_start_date,                               -- Monday of the week the patient became fit to leave
           COUNT(*) AS admissions,                          -- admissions that became ready that week
           SUM(a.delayed_days) AS delayed_days_total        -- delay days lost by those admissions
    FROM fact_admission_episode a                           -- one row per admission
    JOIN dim_hospital h                                     -- attach the hospital's region
      ON h.hospital_id = a.hospital_id                      -- match on the hospital id
    JOIN dim_date d                                         -- attach the calendar week
      ON d.full_date = a.discharge_ready_date               -- match on the day the patient became fit to leave
    GROUP BY h.region_id, d.week_start_date                 -- one row per region and week
),
community_week AS (                                         -- CTE 2: community strain by region and week
    SELECT c.region_id,                                     -- the region
           c.week_start_date,                               -- the Monday of the week
           SUM(c.caseload_current * 1.0)                    -- current caseload across the region's services; * 1.0 makes the division decimal
               / NULLIF(SUM(c.caseload_capacity), 0)        -- divided by capacity across the same services; NULLIF turns a zero divisor into NULL
               AS community_strain                          -- strain above 1 means more cases than capacity
    FROM fact_community_capacity c                          -- one row per service per region per week
    WHERE c.caseload_current IS NOT NULL                    -- drop rows with no current caseload, which also removes their capacity from the bottom
    GROUP BY c.region_id, c.week_start_date                 -- one row per region and week
),
joined AS (                                                 -- CTE 3: delay and strain side by side
    SELECT dw.region_id,                                    -- the region
           dw.week_start_date,                              -- the week
           dw.admissions,                                   -- admissions that became ready that week
           dw.delayed_days_total,                           -- delay days they lost
           cw.community_strain                              -- community strain in that region and week
    FROM delay_week dw                                      -- delay side
    JOIN community_week cw                                  -- strain side; the inner join keeps only region-weeks on BOTH sides
      ON cw.region_id = dw.region_id                        -- match on region
     AND cw.week_start_date = dw.week_start_date            -- and on week
    WHERE cw.community_strain IS NOT NULL                   -- a missing strain cannot be ranked
)
SELECT YEAR(j.week_start_date) AS calendar_year,            -- the year the week's Monday falls in
       COUNT(*) AS region_weeks,                            -- region-weeks in this year
       SUM(j.admissions) AS admissions,                     -- admissions in this year
       SUM(j.delayed_days_total) AS delayed_days_total,     -- delay days in this year
       CAST(SUM(j.delayed_days_total) * 1.0                 -- delay days as a decimal ...
            / SUM(j.admissions) AS DECIMAL(5,2)) AS delay_days_per_admission,  -- ... divided by admissions: the delay measure
       CAST(AVG(j.community_strain) AS DECIMAL(5,2)) AS average_strain        -- typical strain across the year's region-weeks
FROM joined j                                               -- read the joined CTE like a table
GROUP BY YEAR(j.week_start_date)                            -- T-SQL cannot group by the alias, so the expression is repeated
ORDER BY calendar_year;                                     -- earliest year first

/* Observation: 
   Question: is calendar time hiding a link between community strain and delay?
   Result: average community strain rose 1.07 (2022), 1.12 (2023), 1.18 (2024) while delay days per admission stayed
   flat at 7.83, 7.78, 7.99. The largest year-to-year gap (0.21) is about 1.4 standard errors of the gap, within chance.
   The delay column matches the social care by-year result exactly because both use the same delay_week and the same 919
   region-weeks; only the strain measure differs. Controls: 919 region-weeks, 19,999 admissions, 157,212 delay days.
   Conclusion for question 2: neither social care strain nor community strain goes with delay in this dataset, by quartile
   or by year. Limits: same-week comparison only, region level, South West excluded (no hospital), and an effect under
   about 0.3 delay days per admission would be hidden in the noise.
   Caveat: synthetic data in which the delay script never reads the capacity tables; a recovered null, not a finding
   about the real NHS. */



-- Delay category mix by patient profile (gender, deprivation decile, lives alone, has a carer).
-- Question: are patients with different profiles held up for different reasons?
-- Method: join events -> admissions -> patients -> reasons once; CROSS APPLY (VALUES ...) then turns each event into four
-- rows, one per profile column (an "unpivot"), so one GROUP BY covers all four columns.
-- Controls: 16 rows; within each profile column the delay_events add up to 29,896; column_total shows 157,454 on every row.

WITH events AS (                                              -- CTE 1: one row per delay event with its patient and category
    SELECT p.gender,                                          -- the patient's gender
           p.deprivation_decile,                              -- the patient's deprivation decile (1 = most deprived)
           p.lives_alone_flag,                                -- 1 if the patient lives alone
           p.has_informal_carer_flag,                         -- 1 if the patient has an informal carer
           dr.responsible_system_category,                    -- the system responsible for the delay
           de.delay_days                                      -- bed-days lost to this event
    FROM fact_discharge_delay_event de                        -- one row per delay event
    JOIN fact_admission_episode a                             -- attach each event's admission
      ON a.admission_id = de.admission_id                     -- match on the admission id
    JOIN dim_patient p                                        -- attach each admission's patient
      ON p.patient_id = a.patient_id                          -- match on the patient id
    JOIN dim_delay_reason dr                                  -- attach each event's reason and category
      ON dr.delay_reason_id = de.delay_reason_id              -- match on the delay reason id
),
long_form AS (                                                -- CTE 2: each event repeated once per profile column
    SELECT v.profile_column,                                  -- which profile column this row describes
           v.profile_value,                                   -- the patient's value in that column, as text
           e.responsible_system_category,                     -- the delay category
           e.delay_days                                       -- bed-days lost to the event
    FROM events e                                             -- read CTE 1 like a table
    CROSS APPLY (VALUES                                       -- build four small rows for every event
        ('gender', ISNULL(CAST(e.gender AS VARCHAR(20)), 'Not recorded')),  -- row 1: gender
        ('deprivation_decile',                                -- row 2: decile, zero-padded so '02' sorts before '10'
            ISNULL(RIGHT('0' + CAST(e.deprivation_decile AS VARCHAR(2)), 2), 'Not recorded')),
        ('lives_alone',                                       -- row 3: lives alone, turned from 1/0 into words
            CASE WHEN e.lives_alone_flag = 1 THEN 'Yes' WHEN e.lives_alone_flag = 0 THEN 'No' ELSE 'Not recorded' END),
        ('has_informal_carer',                                -- row 4: has a carer, turned from 1/0 into words
            CASE WHEN e.has_informal_carer_flag = 1 THEN 'Yes' WHEN e.has_informal_carer_flag = 0 THEN 'No' ELSE 'Not recorded' END)
    ) AS v(profile_column, profile_value)                     -- name the two columns of the four small rows
)
SELECT l.profile_column,                                      -- which profile column
       l.profile_value,                                       -- which value within it
       COUNT(*) AS delay_events,                              -- delay events for patients with this value
       SUM(l.delay_days) AS total_bed_days,                   -- bed-days lost for patients with this value
       CAST(SUM(CASE WHEN l.responsible_system_category = 'Social Care' THEN l.delay_days ELSE 0 END)  -- Social Care bed-days ...
            * 100.0 / SUM(l.delay_days) AS DECIMAL(5,1)) AS social_care_pct,              -- ... as a percentage of this value's bed-days
       CAST(SUM(CASE WHEN l.responsible_system_category = 'Community Health' THEN l.delay_days ELSE 0 END)  -- Community Health bed-days ...
            * 100.0 / SUM(l.delay_days) AS DECIMAL(5,1)) AS community_health_pct,         -- ... as a percentage of the same total
       SUM(SUM(l.delay_days)) OVER (PARTITION BY l.profile_column) AS column_total        -- control: the profile column's grand total
FROM long_form l                                              -- read CTE 2 like a table
GROUP BY l.profile_column, l.profile_value                    -- one row per profile column and value
ORDER BY l.profile_column, l.profile_value;                   -- columns in order, values in order within each

/* Observation: 
   Question: are patients with different profiles held up for different reasons?
   Method: delay-event bed-days by patient profile (gender, deprivation decile, lives alone, has an informal carer),
   each as a share of that group's bed-days, using CROSS APPLY (VALUES ...) to unpivot four profile columns into one query.
   Result: the mix is the same across profiles. Social Care 37.4-41.2% (overall 40.0%) and Community Health 25.3-29.4%
   (overall 27.3%) across deprivation deciles, with no trend from decile 1 to 10; gender within 0.4 points, lives alone
   within 0.7. Two cells sit about 2.5-3 standard errors from the overall figure (decile 3 Social Care 37.4%; has a carer
   Community Health 28.2% vs 26.6%); with 32 comparisons that is expected by chance, so neither is a finding.
   Checks: 16 rows; events add up to 29,896 within each profile column; bed-days add up to 157,454.
   Caveat: synthetic data in which, by my reading of the generator, the delay category does not depend on the patient;
   a recovered null, not a finding about the real NHS. */


-- Is the carer / no-carer gap in Community Health's share steady across years?
-- Question: if patients with an informal carer really have a higher Community Health share of delay bed-days,
-- does the gap show up in each calendar year, or only in some?
-- Method: group delay-event bed-days by the year the delay started and by carer status, work out Community
-- Health's share within each group, then put the two carer groups side by side and subtract.
-- Controls: bed_days_total adds up to 157,454 across all years; the overall gap is 1.6 points (28.2 vs 26.6).

WITH by_group AS (                                            -- CTE 1: one row per year and carer status
    SELECT YEAR(de.delay_start_date) AS delay_year,           -- the year this delay event started
           p.has_informal_carer_flag AS has_carer,            -- 1 if the patient has an informal carer, 0 if not
           SUM(de.delay_days) AS bed_days,                    -- bed-days lost by this group
           SUM(CASE WHEN dr.responsible_system_category = 'Community Health'   -- bed-days whose delay belonged to Community Health
                    THEN de.delay_days ELSE 0 END) AS community_bed_days        -- zero for every other category
    FROM fact_discharge_delay_event de                        -- one row per delay event
    JOIN fact_admission_episode a                             -- attach each event's admission
      ON a.admission_id = de.admission_id                     -- match on the admission id
    JOIN dim_patient p                                        -- attach each admission's patient
      ON p.patient_id = a.patient_id                          -- match on the patient id
    JOIN dim_delay_reason dr                                  -- attach each event's reason and category
      ON dr.delay_reason_id = de.delay_reason_id              -- match on the delay reason id
    GROUP BY YEAR(de.delay_start_date), p.has_informal_carer_flag  -- one row per year and carer status
),
side_by_side AS (                                             -- CTE 2: one row per year, with both carer groups' shares
    SELECT g.delay_year,                                      -- the year
           SUM(g.bed_days) AS bed_days_total,                 -- all bed-days that year (both carer groups)
           SUM(CASE WHEN g.has_carer = 1 THEN g.community_bed_days END) * 100.0         -- carer group's Community Health bed-days, as a percentage ...
               / NULLIF(SUM(CASE WHEN g.has_carer = 1 THEN g.bed_days END), 0) AS carer_pct,     -- ... of that group's bed-days; NULLIF guards a zero divisor
           SUM(CASE WHEN g.has_carer = 0 THEN g.community_bed_days END) * 100.0         -- no-carer group's Community Health bed-days, as a percentage ...
               / NULLIF(SUM(CASE WHEN g.has_carer = 0 THEN g.bed_days END), 0) AS no_carer_pct   -- ... of that group's bed-days
    FROM by_group g                                           -- read CTE 1 like a table
    GROUP BY g.delay_year                                     -- one row per year
)
SELECT s.delay_year,                                          -- the year
       s.bed_days_total,                                      -- bed-days that year
       CAST(s.carer_pct AS DECIMAL(5,1)) AS carer_community_pct,           -- Community Health share for patients with a carer
       CAST(s.no_carer_pct AS DECIMAL(5,1)) AS no_carer_community_pct,     -- Community Health share for patients without
       CAST(s.carer_pct - s.no_carer_pct AS DECIMAL(5,1)) AS gap_points    -- the gap in percentage points (positive = carer group higher)
FROM side_by_side s                                           -- read CTE 2 like a table
ORDER BY s.delay_year;                                        -- earliest year first

/* Observation: question: does the carer / no-carer gap in Community Health's share of delay bed-days appear in every year?
   Result: gap +1.9 points (2022: 28.6% vs 26.7%), +1.4 (2023: 27.6% vs 26.2%), +1.6 (2024: 28.5% vs 26.9%); overall +1.6.
   Controls: bed-days add up to 157,454 (52,849 + 53,590 + 51,015); no row outside 2022-2024.
   Interpretation: all three years positive and similar in size, but this is weak evidence. The cell was picked after
   scanning about 30 comparisons, and the overall gap is the average of the yearly gaps, so the years are slices of the
   same data and would mostly agree anyway. A fresh dataset, or a hypothesis fixed before looking, would be a real test.
   The delay-event script draws categories with the same fixed weights for every patient and never reads the carer
   flag, so the gap is treated as chance.
   In conclusion, no patient-profile effect on delay type in this dataset. */


-- 8. Which region loses the most delay, and does the mix of delay reasons differ by region?

-- Delay by hospital region, from the admissions table alone.
-- Question: which region loses the most delay bed-days, and how much delay does each region lose per admission?
-- Method: group admissions by the region of the hospital where the patient stayed; delay rate = delayed
-- admissions / that region's own admissions; cost = delayed bed-days x the unit cost read from assumption_log.
-- Controls: admissions add up to 20,000; delayed admissions to 13,998; delayed bed-days to 157,216.

SELECT r.region_name,                                          -- the region of the hospital
       COUNT(*) AS admissions,                                 -- admissions in this region's hospitals
       SUM(CASE WHEN a.delayed_days > 0 THEN 1 ELSE 0 END)     -- count 1 for each admission that was delayed at all
           AS delayed_admissions,                              -- delayed admissions in this region
       CAST(SUM(CASE WHEN a.delayed_days > 0 THEN 1 ELSE 0 END) * 100.0  -- delayed count as a percentage; 100.0 forces decimal division
            / COUNT(*) AS DECIMAL(5,1)) AS pct_delayed,        -- divided by ALL admissions in the same region
       SUM(a.delayed_days) AS delayed_bed_days,                -- bed-days lost in this region
       CAST(SUM(a.delayed_days) * 1.0 / COUNT(*)               -- bed-days lost, times 1.0 so the division is decimal, over admissions
            AS DECIMAL(5,2)) AS bed_days_per_admission,        -- average bed-days lost per admission
       SUM(a.delayed_days) *                                   -- bed-days multiplied by the central unit cost
           (SELECT assumption_value FROM assumption_log        -- look up a value in the assumptions table
            WHERE assumption_name = 'cost_per_bed_day_central') -- the row holding the central cost
           AS est_cost_central_gbp,                            -- indicative central cost in pounds
       SUM(a.delayed_days) *                                   -- bed-days multiplied by the low unit cost
           (SELECT assumption_value FROM assumption_log        -- look up a value in the assumptions table
            WHERE assumption_name = 'cost_per_bed_day_low')    -- the row holding the low cost
           AS est_cost_low_gbp                                 -- indicative low cost in pounds
FROM fact_admission_episode a                                  -- one row per admission
JOIN dim_hospital h                                            -- attach the hospital the patient stayed in
  ON h.hospital_id = a.hospital_id                             -- match on the hospital id
JOIN dim_region r                                              -- attach that hospital's region
  ON r.region_id = h.region_id                                 -- match on the region id
GROUP BY r.region_id, r.region_name                            -- one row per region
ORDER BY delayed_bed_days DESC;                                -- biggest loss first

/* Observation: 
   Which region loses the most delay, and how much per admission?
   Method: admissions grouped by the region of the hospital where the patient stayed (admissions table only, so each
   admission counts once); cost = delayed bed-days x the unit costs in assumption_log.
   Result: delay days per admission 8.17 (North West), 7.89, 7.84, 7.82, 7.67, 7.76 (Midlands); % delayed 69.1-71.3
   (overall 70.0); central cost GBP 14.21m to 15.74m. North West is highest in every column, about 2.1x the rough chance
   wobble for delay per admission; across six regions a spread this wide is expected roughly one time in seven. About 40%
   of North West's extra bed-days come from more admissions (3,429 vs an even 3,333) and 60% from longer delays.
   Checks: admissions 20,000; delayed admissions 13,998; delayed bed-days 157,216; central cost GBP 88,355,392 (the
   category roll-up of 88,489,148 less 238 bed-days x 562). Region by region, event totals exceed admission totals by
   36/43/55/32/37/35 = 238, the issue 1 gap.
   Caveat: synthetic data in which, by my reading of the generator, hospitals were assigned at random; a regional ranking
   here is noise, not a finding, and should be labelled as such if shown. */


-- does the delay-reason mix differ by region?
-- Share of each delay category's bed-days within each hospital region.
-- Question: does the mix of delay reasons differ by region?
-- Method: join events -> admissions -> hospitals -> regions -> reasons, group by region and category, and divide
-- each group's bed-days by its own region's total (PARTITION BY restarts the total for each region).
-- Controls: 30 rows (6 regions x 5 categories); bed-days add up to 157,454; each region's shares add up to about 100.

SELECT r.region_name,                                          -- the hospital's region
       dr.responsible_system_category,                         -- the system responsible for the delay
       SUM(de.delay_days) AS total_bed_days,                   -- bed-days lost for this region and category
       CAST(SUM(de.delay_days) * 100.0                         -- this group's bed-days as a percentage; 100.0 forces decimal division
            / SUM(SUM(de.delay_days)) OVER (PARTITION BY r.region_id)  -- divided by the total of the SAME region
            AS DECIMAL(5,1)) AS share_within_region_pct        -- share within the region, one decimal place
FROM fact_discharge_delay_event de                             -- one row per delay event
JOIN fact_admission_episode a                                  -- attach each event's admission
  ON a.admission_id = de.admission_id                          -- match on the admission id
JOIN dim_hospital h                                            -- attach the hospital the patient stayed in
  ON h.hospital_id = a.hospital_id                             -- match on the hospital id
JOIN dim_region r                                              -- attach that hospital's region
  ON r.region_id = h.region_id                                 -- match on the region id
JOIN dim_delay_reason dr                                       -- attach each event's reason and category
  ON dr.delay_reason_id = de.delay_reason_id                   -- match on the delay reason id
GROUP BY r.region_id, r.region_name, dr.responsible_system_category  -- one row per region and category
ORDER BY r.region_id, total_bed_days DESC;                     -- regions in order, biggest category first within each

/* Observation: 
   Does the mix of delay reasons differ by region?
   Method: delay-event bed-days by hospital region and responsible-system category, each as a share of its own region
   (PARTITION BY); regions are those of the hospital where the patient stayed (South West has no hospital).
   Result: the mix is nearly identical in all six regions. Social Care 39.2-41.3% (overall 40.0%), Community Health
   26.2-27.8% (27.3%), Hospital Internal 15.3-18.0% (16.4%), Patient-Family 11.9-12.6% (12.3%), Primary Care 3.5-4.1%
   (3.9%). Largest departure: South East Hospital Internal 18.0% vs 16.4%, about 2-3x the rough chance wobble; with 30
   cells that is expected, and the other shares in the region move opposite to it because they sum to 100.
   Checks: 30 rows; bed-days add up to 157,454; category totals match the roll-up (63,030 / 42,954 / 25,894 / 19,409 /
   6,167). Region totals: North West 28,048, North East and Yorkshire 26,691, South East 26,112, East of England
   25,723, London 25,568, Midlands 25,312.
   Caveat: synthetic data in which, by my reading of the generator, hospitals were assigned at random and the delay
   category does not depend on the region; a recovered null, not a finding about the real NHS. */


-- Delay and length of stay by diagnosis group (condition cluster), from the admissions table alone.
-- Question: do patients with different diagnoses lose different amounts of delay, and do they stay different lengths of time?
-- Method: group admissions by condition cluster; delay rate = delayed admissions / that group's own admissions;
-- length of stay uses los_days, which was repaired earlier (issue 2).
-- Controls: 12 rows; admissions add up to 20,000; delayed admissions to 13,998; delayed bed-days to 157,216;
-- los_days to 311,686.

SELECT cc.cluster_name,                                        -- the diagnosis group
       COUNT(*) AS admissions,                                 -- admissions in this group
       SUM(CASE WHEN a.delayed_days > 0 THEN 1 ELSE 0 END)     -- count 1 for each admission that was delayed at all
           AS delayed_admissions,                              -- delayed admissions in this group
       CAST(SUM(CASE WHEN a.delayed_days > 0 THEN 1 ELSE 0 END) * 100.0  -- delayed count as a percentage; 100.0 forces decimal division
            / COUNT(*) AS DECIMAL(5,1)) AS pct_delayed,        -- divided by ALL admissions in the same group
       SUM(a.delayed_days) AS delayed_bed_days,                -- bed-days lost to delay in this group
       CAST(SUM(a.delayed_days) * 1.0 / COUNT(*)               -- delay days as a decimal, divided by admissions
            AS DECIMAL(5,2)) AS delay_days_per_admission,      -- average delay days per admission
       SUM(a.los_days) AS los_days_total,                      -- total length of stay in this group (control: 311,686 across all groups)
       CAST(SUM(a.los_days) * 1.0 / COUNT(*)                   -- length of stay as a decimal, divided by admissions
            AS DECIMAL(5,1)) AS avg_length_of_stay             -- average length of stay in days
FROM fact_admission_episode a                                  -- one row per admission
JOIN dim_condition_cluster cc                                  -- attach the diagnosis group's name
  ON cc.condition_cluster_id = a.condition_cluster_id          -- match on the condition cluster id
GROUP BY cc.condition_cluster_id, cc.cluster_name              -- one row per diagnosis group
ORDER BY avg_length_of_stay DESC;                              -- longest stays first

/* Observation: 
   Do patients with different diagnoses lose different amounts of delay, and do they stay
   different lengths of time?
   Method: admissions grouped by condition cluster (admissions table only); delay rate = delayed admissions / the group's own
   admissions; length of stay from los_days, repaired earlier (issue 2).
   Result: delay is flat across the 12 diagnoses: 69.3-72.5% delayed (overall 70.0%) and 7.48-8.25 delay days per admission
   (overall 7.86), a spread of 0.77 that is about what chance gives for 12 groups of about 1,670 admissions. Stay length
   differs strongly: 12.0 days (UTI) to 20.2 (Dementia), a gap of 8.2 days, far beyond chance.
   Days until fit to leave (stay minus delay) fall from 12.7 (Dementia) to 4.1 (UTI) while days waiting stay at 7.5-8.3, so the
   diagnosis sets treatment time and the wait is added on top. Waiting as a share of the stay therefore runs from 37.1%
   (Dementia) to 65.4% (UTI) without any difference in delay; it should be shown beside delay per admission, not instead of it.
   Overall 50.4% of bed-days were spent waiting (157,216 / 311,686), against about 1 in 10 beds in the King's Fund article.
   Checks: 12 rows; admissions 20,000; delayed admissions 13,998; delayed bed-days 157,216; los_days total 311,686.
   Caveat: synthetic data in which, by my reading of the generator, delay depends on the discharge pathway and not the
   diagnosis, while treatment time depends on the diagnosis; the stay effect is recovered, not discovered. */


-- Why does 2024 have fewer region-weeks than the other years? and 2. Which capacity columns contain multiplied outliers?
-- Contrast the largest with the typical value in the four capacity columns suspected of multiplied outliers.

SELECT 'care_home_beds_available' AS column_name,                  -- label for the column being tested
       CAST(AVG(care_home_beds_available * 1.0) AS DECIMAL(10,1)) AS avg_value,   -- typical value; * 1.0 stops whole-number averaging
       MAX(care_home_beds_available) AS max_value,                 -- largest value
       CAST(MAX(care_home_beds_available) * 1.0 / AVG(care_home_beds_available * 1.0) AS DECIMAL(6,1)) AS max_over_avg  -- largest as a multiple of typical
FROM fact_social_care_capacity                                     -- social care weekly returns
UNION ALL                                                          -- stack the next column's row underneath
SELECT 'care_assessment_backlog_count',                            -- label
       CAST(AVG(care_assessment_backlog_count * 1.0) AS DECIMAL(10,1)),  -- typical value
       MAX(care_assessment_backlog_count),                         -- largest value
       CAST(MAX(care_assessment_backlog_count) * 1.0 / AVG(care_assessment_backlog_count * 1.0) AS DECIMAL(6,1))  -- largest as a multiple of typical
FROM fact_social_care_capacity                                     -- same table
UNION ALL                                                          -- stack
SELECT 'equipment_waitlist_count',                                 -- label
       CAST(AVG(equipment_waitlist_count * 1.0) AS DECIMAL(10,1)), -- typical value
       MAX(equipment_waitlist_count),                              -- largest value
       CAST(MAX(equipment_waitlist_count) * 1.0 / AVG(equipment_waitlist_count * 1.0) AS DECIMAL(6,1))  -- largest as a multiple of typical
FROM fact_community_capacity                                       -- community weekly capacity
UNION ALL                                                          -- stack
SELECT 'avg_wait_days',                                            -- label
       CAST(AVG(avg_wait_days * 1.0) AS DECIMAL(10,1)),            -- typical value
       MAX(avg_wait_days),                                         -- largest value
       CAST(MAX(avg_wait_days) * 1.0 / AVG(avg_wait_days * 1.0) AS DECIMAL(6,1))  -- largest as a multiple of typical
FROM fact_community_capacity;                                      -- same table

-- When do admissions and ready dates stop?
SELECT MAX(admission_date) AS last_admission,          -- last day any patient was admitted
       MAX(discharge_ready_date) AS last_ready_date    -- last day any patient became fit to leave
FROM fact_admission_episode;                           -- one row per admission

/* Observation: 
   two checks. (1) Last admission 2024-11-15, last ready date 2024-12-14 (the week starting 9 Dec). 2022 and
   2023 each have 52 Mondays x 6 regions = 312 region-weeks; 2024 has 53 Mondays but delay data ends on 9 Dec, so 50 x 6 =
   300, less 5 empty region-weeks = 295. The 155 weeks in delay_week run 27 Dec 2021 to 9 Dec 2024.
   (2) Largest value over average in the four capacity columns suspected of multiplied outliers: care_home_beds_available
   15.2x, care_assessment_backlog_count 22.1x, equipment_waitlist_count 35.5x, avg_wait_days 15.3x. All four are damaged;
   the strain measures used none of them (hours requested/available and caseload/capacity are 2.1-2.5x). The values are
   already loaded and no second column exists to recompute them from, so they will be logged, not repaired. */


-- Ccount the rows far above normal in each damaged capacity column. Read-only.
-- Question: how many rows in each damaged column exceed 10 times the column's median?
-- Method: for each column, compute the median (PERCENTILE_CONT) and count the values above 10 times it.
-- Limit: a strict cutoff, so multiplied values that stay below it cannot be told apart from normal ones; the counts are lower bounds.

SELECT 'care_home_beds_available' AS column_name,            -- label for the column being tested
       MAX(x.med) AS median_value,                           -- the median (the same on every row, so MAX returns it)
       MAX(x.med) * 10 AS cutoff,                            -- 10 times the median
       SUM(CASE WHEN x.v > x.med * 10 THEN 1 ELSE 0 END) AS rows_above_cutoff,  -- count 1 for each value above the cutoff
       COUNT(*) AS rows_checked                              -- rows with a value in this column
FROM (SELECT care_home_beds_available * 1.0 AS v,            -- the value as a decimal
             PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY care_home_beds_available) OVER () AS med  -- median across all rows
      FROM fact_social_care_capacity                         -- social care weekly returns
      WHERE care_home_beds_available IS NOT NULL) AS x       -- ignore missing values
UNION ALL                                                    -- stack the next column's row underneath
SELECT 'care_assessment_backlog_count',                      -- label
       MAX(x.med), MAX(x.med) * 10,                          -- median and cutoff
       SUM(CASE WHEN x.v > x.med * 10 THEN 1 ELSE 0 END),    -- count 1 for each value above the cutoff
       COUNT(*)                                              -- rows checked
FROM (SELECT care_assessment_backlog_count * 1.0 AS v,       -- the value as a decimal
             PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY care_assessment_backlog_count) OVER () AS med  -- median across all rows
      FROM fact_social_care_capacity                         -- same table
      WHERE care_assessment_backlog_count IS NOT NULL) AS x  -- ignore missing values
UNION ALL                                                    -- stack
SELECT 'equipment_waitlist_count',                           -- label
       MAX(x.med), MAX(x.med) * 10,                          -- median and cutoff
       SUM(CASE WHEN x.v > x.med * 10 THEN 1 ELSE 0 END),    -- count 1 for each value above the cutoff
       COUNT(*)                                              -- rows checked
FROM (SELECT equipment_waitlist_count * 1.0 AS v,            -- the value as a decimal
             PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY equipment_waitlist_count) OVER () AS med  -- median across all rows
      FROM fact_community_capacity                           -- community weekly capacity
      WHERE equipment_waitlist_count IS NOT NULL) AS x       -- ignore missing values
UNION ALL                                                    -- stack
SELECT 'avg_wait_days',                                      -- label
       MAX(x.med), MAX(x.med) * 10,                          -- median and cutoff
       SUM(CASE WHEN x.v > x.med * 10 THEN 1 ELSE 0 END),    -- count 1 for each value above the cutoff
       COUNT(*)                                              -- rows checked
FROM (SELECT avg_wait_days * 1.0 AS v,                       -- the value as a decimal
             PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY avg_wait_days) OVER () AS med  -- median across all rows
      FROM fact_community_capacity                           -- same table
      WHERE avg_wait_days IS NOT NULL) AS x;                 -- ignore missing values

-- Check the current state of dq_issue_log before adding the capacity issues
USE NHS_DTOC;  

SELECT issue_id, table_affected, column_affected, rows_affected, status  -- the columns worth checking
FROM dq_issue_log                                                         -- the issue log table
ORDER BY issue_id;                                                        -- show issues in order

-- Record the four damaged capacity columns in dq_issue_log, one row per column.
-- Purpose: tell anyone or my future self querying the capacity tables which columns hold implausibly large values and how to use them safely.
-- Run once only. Issue ids continue from the highest id already in the log. rows_affected holds the counted lower bound.
USE NHS_DTOC;  -- point this tab at the project database

INSERT INTO dq_issue_log                                         -- add rows to the log table
    (issue_id, table_affected, column_affected, issue_description, rows_affected,
     bed_days_affected, action_taken, usage_rule, status)        -- 9 columns; logged_at fills itself in
SELECT (SELECT ISNULL(MAX(issue_id), 0) FROM dq_issue_log) + v.n,  -- next free id: the current highest id plus 1, 2, 3 or 4
       v.table_affected,                                         -- table where the problem sits
       v.column_affected,                                        -- column where the problem sits
       v.issue_description,                                      -- what is wrong, in plain words
       v.rows_affected,                                          -- counted rows above the cutoff (a lower bound)
       v.bed_days_affected,                                      -- not measured for capacity columns
       v.action_taken,                                           -- what we did about it
       v.usage_rule,                                             -- advice for anyone querying the data
       v.status                                                  -- where the issue stands
FROM (VALUES                                                     -- four rows typed in by hand, numbered 1 to 4
    (1,                                                          -- first new issue
     'fact_social_care_capacity',                                -- table
     'care_home_beds_available',                                 -- column
     'Implausibly large values: the maximum is 2,180 against a median of 121 (15.2 times the average of 143.1). 61 of 7,249 values exceed 10 times the median (1,210). This is a lower bound: large values below the cutoff cannot be told apart from normal ones.',
     61,                                                         -- rows above the cutoff
     NULL,                                                       -- bed-days not measured
     'Left as loaded. No second column exists to recompute the value from, so no repair was possible. Not used in the strain measures.',
     'Do not use AVG, SUM or MAX of this column. Use the median, or exclude values above 10 times the median (1,210).',
     'Documented'),                                              -- known and recorded; nothing repaired
    (2,                                                          -- second new issue
     'fact_social_care_capacity',                                -- table
     'care_assessment_backlog_count',                            -- column
     'Implausibly large values: the maximum is 550 against a median of 21 (22.1 times the average of 24.9). 63 of 7,270 values exceed 10 times the median (210). This is a lower bound: large values below the cutoff cannot be told apart from normal ones.',
     63,                                                         -- rows above the cutoff
     NULL,                                                       -- bed-days not measured
     'Left as loaded. No second column exists to recompute the value from, so no repair was possible. Not used in the strain measures.',
     'Do not use AVG, SUM or MAX of this column. Use the median, or exclude values above 10 times the median (210).',
     'Documented'),                                              -- known and recorded; nothing repaired
    (3,                                                          -- third new issue
     'fact_community_capacity',                                  -- table
     'equipment_waitlist_count',                                 -- column
     'Implausibly large values: the maximum is 552 against a median of 12 (35.5 times the average of 15.6). 41 of 8,442 values exceed 10 times the median (120). This is a lower bound: large values below the cutoff cannot be told apart from normal ones.',
     41,                                                         -- rows above the cutoff
     NULL,                                                       -- bed-days not measured
     'Left as loaded. No second column exists to recompute the value from, so no repair was possible. Not used in the strain measures.',
     'Do not use AVG, SUM or MAX of this column. Use the median, or exclude values above 10 times the median (120).',
     'Documented'),                                              -- known and recorded; nothing repaired
    (4,                                                          -- fourth new issue
     'fact_community_capacity',                                  -- table
     'avg_wait_days',                                            -- column
     'Implausibly large values: the maximum is 203.64 against a median of 11.8 (15.3 times the average of 13.3). 19 of 8,434 values exceed 10 times the median (118). This is a lower bound: large values below the cutoff cannot be told apart from normal ones.',
     19,                                                         -- rows above the cutoff
     NULL,                                                       -- bed-days not measured
     'Left as loaded. No second column exists to recompute the value from, so no repair was possible. Not used in the strain measures.',
     'Do not use AVG, SUM or MAX of this column. Use the median, or exclude values above 10 times the median (118).',
     'Documented')                                               -- known and recorded; nothing repaired
) AS v(n, table_affected, column_affected, issue_description, rows_affected,
       bed_days_affected, action_taken, usage_rule, status);     -- name the columns of the typed-in rows

-- Show the log: expect four new rows after the existing issues, all Documented
SELECT issue_id, table_affected, column_affected, rows_affected, status
FROM dq_issue_log                                                -- the issue log table
ORDER BY issue_id;                                               -- show issues in order

/* Observation: dq_issue_log now holds 7 issues (ids 1-7, no duplicates).
   1 fact_discharge_delay_event.delay_days: 208 admissions, Documented (event totals are 238 bed-days above the admission totals).
   2 fact_admission_episode.los_days: 366 rows, Repaired (originals kept in dq_flagged_admissions).
   3 fact_readmission.days_since_discharge: 61 rows on the day-29 pile-up, Documented (generator capped return times at 29 days).
   4 fact_social_care_capacity.care_home_beds_available: 61 rows above 10x the median, Documented.
   5 fact_social_care_capacity.care_assessment_backlog_count: 63 rows above 10x the median, Documented.
   6 fact_community_capacity.equipment_waitlist_count: 41 rows above 10x the median, Documented.
   7 fact_community_capacity.avg_wait_days: 19 rows above 10x the median, Documented.
   Issues 4-7 are counted lower bounds. No second column exists to recompute the values, so they are documented and
   not repaired, and none was used in the strain analysis. Only issue 2 was repaired. Row-level evidence exists in
   dq_flagged_admissions for issues 1 and 2 only. */





--SAVED VIEWS FOR POWER BI

-- View 1
-- View at delay-event grain for Power BI.
-- Purpose: one row per delay event with its reason, category, hospital, region, pathway, diagnosis group, patient age band
-- and gender, plus an indicative cost in pounds read from assumption_log.
-- Control totals: 29,896 events; 157,454 bed-days; central cost 88,489,148; low cost 80,616,448.
-- Use this view for reason-level questions. For admission-level delay questions use vw_admissions (issue 1: 238 bed-days apart).
GO
CREATE OR ALTER VIEW dbo.vw_delay_events AS                   -- create the view, or replace it if it already exists
SELECT de.delay_event_id,                                     -- unique id of the delay event
       de.admission_id,                                       -- the admission the event belongs to
       de.delay_start_date,                                   -- the day the delay started
       de.delay_days,                                         -- bed-days lost to this event
       dr.reason_name,                                        -- the delay reason, in words
       dr.responsible_system_category,                        -- the system responsible for the delay
       h.hospital_name,                                       -- the hospital the patient stayed in
       r.region_name,                                         -- that hospital's region
       p.pathway_name,                                        -- the discharge pathway
       cc.cluster_name AS condition_cluster,                  -- the diagnosis group
       pt.age_band,                                           -- the patient's age band
       pt.gender,                                             -- the patient's gender
       CAST(de.delay_days *                                   -- bed-days multiplied by the central unit cost ...
            (SELECT assumption_value FROM dbo.assumption_log  -- ... looked up in the assumptions table
             WHERE assumption_name = 'cost_per_bed_day_central')  -- the row holding the central cost
            AS DECIMAL(12,2)) AS est_cost_central_gbp,        -- indicative central cost in pounds
       CAST(de.delay_days *                                   -- bed-days multiplied by the low unit cost ...
            (SELECT assumption_value FROM dbo.assumption_log  -- ... looked up in the assumptions table
             WHERE assumption_name = 'cost_per_bed_day_low')  -- the row holding the low cost
            AS DECIMAL(12,2)) AS est_cost_low_gbp             -- indicative low cost in pounds
FROM dbo.fact_discharge_delay_event de                        -- one row per delay event
JOIN dbo.fact_admission_episode a                             -- every event has an admission (a foreign key enforces it)
  ON a.admission_id = de.admission_id                         -- match on the admission id
LEFT JOIN dbo.dim_delay_reason dr                             -- LEFT JOIN: an event is never dropped for a missing attribute
  ON dr.delay_reason_id = de.delay_reason_id                  -- match on the delay reason id
LEFT JOIN dbo.dim_hospital h                                  -- attach the hospital
  ON h.hospital_id = a.hospital_id                            -- match on the hospital id
LEFT JOIN dbo.dim_region r                                    -- attach the hospital's region
  ON r.region_id = h.region_id                                -- match on the region id
LEFT JOIN dbo.dim_discharge_pathway p                         -- attach the pathway
  ON p.discharge_pathway_id = a.discharge_pathway_id          -- match on the pathway id
LEFT JOIN dbo.dim_condition_cluster cc                        -- attach the diagnosis group
  ON cc.condition_cluster_id = a.condition_cluster_id         -- match on the condition cluster id
LEFT JOIN dbo.dim_patient pt                                  -- attach the patient
  ON pt.patient_id = a.patient_id;                            -- match on the patient id
GO

-- Verify vw_delay_events against the known control totals
-- Check 1: totals
SELECT COUNT(*) AS events,                                    -- rows in the view
       SUM(delay_days) AS bed_days,                           -- bed-days across all events
       SUM(est_cost_central_gbp) AS cost_central,             -- central cost across all events
       SUM(est_cost_low_gbp) AS cost_low                      -- low cost across all events
FROM dbo.vw_delay_events;                                     -- read the view like a table

-- Check 2: no event lost its descriptive attributes
SELECT SUM(CASE WHEN reason_name IS NULL OR region_name IS NULL OR pathway_name IS NULL  -- count 1 for each row missing an attribute
                  OR condition_cluster IS NULL OR age_band IS NULL THEN 1 ELSE 0 END) AS rows_missing_attribute
FROM dbo.vw_delay_events;                                     -- read the view like a table

-- Check 3: category totals
SELECT responsible_system_category,                           -- the category
       SUM(delay_days) AS bed_days                            -- bed-days in the category
FROM dbo.vw_delay_events                                      -- read the view like a table
GROUP BY responsible_system_category                          -- one row per category
ORDER BY bed_days DESC;                                       -- biggest first


-- View 2
-- View at admission grain for Power BI.
-- Purpose: one row per admission with its hospital, region, pathway, diagnosis group and patient profile, plus delay, length
-- of stay, a GP-wait bucket, readmission flags and an indicative cost. The 30-day window is read from assumption_log.
-- Control totals: 20,000 admissions; 13,998 delayed; 157,216 delayed bed-days; 311,686 stay days; 2,728 readmitted;
-- 1,865 readmitted in the window; central cost 88,355,392; low cost 80,494,592.
-- Use this view for admission-level questions. For reason-level questions use vw_delay_events (issue 1: 238 bed-days apart).
-- days_since_discharge is deliberately left out, so nobody builds a day-level chart on the day-29 artefact (issue 3).
GO

CREATE OR ALTER VIEW dbo.vw_admissions AS                     -- create the view, or replace it if it already exists
SELECT a.admission_id,                                        -- unique id of the admission
       a.patient_id,                                          -- the patient
       a.admission_date,                                      -- the day the patient was admitted
       a.discharge_ready_date,                                -- the day the patient became fit to leave
       a.actual_discharge_date,                               -- the day the patient actually left
       a.admission_source,                                    -- how the patient arrived ('Not Recorded' where it was missing)
       h.hospital_name,                                       -- the hospital the patient stayed in
       r.region_name,                                         -- that hospital's region
       p.pathway_name,                                        -- the discharge pathway
       cc.cluster_name AS condition_cluster,                  -- the diagnosis group
       pt.age_band,                                           -- the patient's age band
       pt.gender,                                             -- the patient's gender
       pt.deprivation_decile,                                 -- deprivation decile (1 = most deprived)
       CASE WHEN pt.lives_alone_flag = 1 THEN 'Yes'           -- turn the 1/0 flag into words ...
            WHEN pt.lives_alone_flag = 0 THEN 'No'            -- ... for filters and labels in Power BI
            ELSE 'Not recorded' END AS lives_alone,           -- a missing flag gets its own label
       CASE WHEN pt.has_informal_carer_flag = 1 THEN 'Yes'    -- turn the 1/0 flag into words ...
            WHEN pt.has_informal_carer_flag = 0 THEN 'No'     -- ... for filters and labels in Power BI
            ELSE 'Not recorded' END AS has_informal_carer,    -- a missing flag gets its own label
       pt.days_to_first_gp_contact_post_discharge AS gp_wait_days,  -- days from discharge to first GP contact
       CASE WHEN pt.days_to_first_gp_contact_post_discharge <= 2 THEN 1    -- sort number: waited 0-2 days
            WHEN pt.days_to_first_gp_contact_post_discharge <= 7 THEN 2    -- waited 3-7 days
            WHEN pt.days_to_first_gp_contact_post_discharge <= 14 THEN 3   -- waited 8-14 days
            WHEN pt.days_to_first_gp_contact_post_discharge >= 15 THEN 4   -- waited 15 or more days
            ELSE 5 END AS gp_wait_bucket_no,                  -- 5 catches a missing wait, so it cannot fall into the 15+ group
       CASE WHEN pt.days_to_first_gp_contact_post_discharge <= 2 THEN '0-2 days'    -- label for the same group
            WHEN pt.days_to_first_gp_contact_post_discharge <= 7 THEN '3-7 days'    -- label
            WHEN pt.days_to_first_gp_contact_post_discharge <= 14 THEN '8-14 days'  -- label
            WHEN pt.days_to_first_gp_contact_post_discharge >= 15 THEN '15+ days'   -- label
            ELSE 'Not recorded' END AS gp_wait_bucket,        -- label for a missing wait
       a.los_days,                                            -- length of stay in days (repaired earlier, issue 2)
       a.delayed_days,                                        -- bed-days lost to delay: the admission-level figure
       CASE WHEN a.delayed_days > 0 THEN 1 ELSE 0 END AS is_delayed,  -- 1 if the admission was delayed at all
       CASE WHEN rd.original_admission_id IS NOT NULL THEN 1 ELSE 0 END AS readmitted_any,  -- 1 if a readmission row exists, at any day
       CASE WHEN rd.days_since_discharge <=                   -- 1 if the patient came back within the window ...
                 (SELECT assumption_value FROM dbo.assumption_log          -- ... read from the assumptions table
                  WHERE assumption_name = 'readmission_window_days')       -- the row holding the 30-day window
            THEN 1 ELSE 0 END AS readmitted_in_window,        -- a missing readmission compares as NULL, which gives 0
       CAST(a.delayed_days *                                  -- bed-days multiplied by the central unit cost ...
            (SELECT assumption_value FROM dbo.assumption_log  -- ... looked up in the assumptions table
             WHERE assumption_name = 'cost_per_bed_day_central')  -- the row holding the central cost
            AS DECIMAL(12,2)) AS est_cost_central_gbp,        -- indicative central cost in pounds
       CAST(a.delayed_days *                                  -- bed-days multiplied by the low unit cost ...
            (SELECT assumption_value FROM dbo.assumption_log  -- ... looked up in the assumptions table
             WHERE assumption_name = 'cost_per_bed_day_low')  -- the row holding the low cost
            AS DECIMAL(12,2)) AS est_cost_low_gbp             -- indicative low cost in pounds
FROM dbo.fact_admission_episode a                             -- one row per admission
LEFT JOIN dbo.dim_hospital h                                  -- LEFT JOIN: an admission is never dropped for a missing attribute
  ON h.hospital_id = a.hospital_id                            -- match on the hospital id
LEFT JOIN dbo.dim_region r                                    -- attach the hospital's region
  ON r.region_id = h.region_id                                -- match on the region id
LEFT JOIN dbo.dim_discharge_pathway p                         -- attach the pathway
  ON p.discharge_pathway_id = a.discharge_pathway_id          -- match on the pathway id
LEFT JOIN dbo.dim_condition_cluster cc                        -- attach the diagnosis group
  ON cc.condition_cluster_id = a.condition_cluster_id         -- match on the condition cluster id
LEFT JOIN dbo.dim_patient pt                                  -- attach the patient
  ON pt.patient_id = a.patient_id                             -- match on the patient id
LEFT JOIN dbo.fact_readmission rd                             -- keep admissions that never came back
  ON rd.original_admission_id = a.admission_id;               -- one readmission row at most per admission (checked earlier)
GO


-- Verify vw_admissions against the known control totals
-- Check 1: totals
SELECT COUNT(*) AS admissions,                                
       SUM(is_delayed) AS delayed_admissions,                 
       SUM(delayed_days) AS delayed_bed_days,                
       SUM(los_days) AS los_days_total,                      
       SUM(readmitted_any) AS readmitted_any_day,             
       SUM(readmitted_in_window) AS readmitted_in_window,     
       SUM(est_cost_central_gbp) AS cost_central,             
       SUM(est_cost_low_gbp) AS cost_low                     
FROM dbo.vw_admissions;                                       -- read the view like a table

-- Check 2: no admission lost a descriptive attribute
SELECT SUM(CASE WHEN hospital_name IS NULL OR region_name IS NULL OR pathway_name IS NULL  -- count 1 for each row missing an attribute
                  OR condition_cluster IS NULL OR age_band IS NULL OR gender IS NULL THEN 1 ELSE 0 END) AS rows_missing_attribute
FROM dbo.vw_admissions;                                       -- read the view like a table

-- Check 3: the GP-wait result must reproduce the earlier query
SELECT gp_wait_bucket,                                        -- the wait group
       COUNT(*) AS admissions,                                
       SUM(readmitted_in_window) AS readmitted,               
       CAST(SUM(readmitted_in_window) * 100.0 / COUNT(*)      -- readmitted as a percentage; 100.0 forces decimal division
            AS DECIMAL(5,1)) AS rate_pct                      
FROM dbo.vw_admissions                                        -- read the view like a table
GROUP BY gp_wait_bucket_no, gp_wait_bucket                    -- one row per wait group
ORDER BY gp_wait_bucket_no;                                   -- shortest wait first


-- View 3
-- View at region-week grain for Power BI: delay beside care-capacity strain.
-- Purpose: one row per hospital region and week with admissions and delay days (by the week the patient became fit to leave),
-- home-care hours requested and available, community caseload and capacity, and the two strain ratios.
-- Strain = demand / capacity: social = hours requested / available; community = current caseload / caseload capacity.
-- Control totals: 1,100 rows; admissions 20,000; delayed bed-days 157,216; comparable rows 919.
-- Use the part columns with DIVIDE(SUM, SUM) when combining several weeks or regions; never average the strain columns.
-- Damaged capacity columns (issues 4-7) are deliberately not exposed.
GO

CREATE OR ALTER VIEW dbo.vw_region_week_strain AS            -- create the view, or replace it if it already exists
WITH delay_week AS (                                         -- CTE 1: delay by hospital region and week
    SELECT h.region_id,                                      -- region of the hospital the patient was in
           d.week_start_date,                                -- Monday of the week the patient became fit to leave
           COUNT(*) AS admissions,                           -- admissions that became ready that week
           SUM(a.delayed_days) AS delayed_days_total         -- delay days lost by those admissions
    FROM dbo.fact_admission_episode a                        -- one row per admission
    JOIN dbo.dim_hospital h                                  -- attach the hospital's region
      ON h.hospital_id = a.hospital_id                       -- match on the hospital id
    JOIN dbo.dim_date d                                      -- attach the calendar week
      ON d.full_date = a.discharge_ready_date                -- match on the day the patient became fit to leave
    GROUP BY h.region_id, d.week_start_date                  -- one row per region and week
),
la_week AS (                                                 -- CTE 2: one row per local authority per week
    SELECT s.local_authority_id,                             -- the local authority
           s.week_start_date,                                -- the Monday of the week
           AVG(s.home_care_hours_requested * 1.0) AS avg_requested,  -- average hours requested across the resubmitted returns
           AVG(s.home_care_hours_available * 1.0) AS avg_available   -- average hours available across the same returns
    FROM dbo.fact_social_care_capacity s                     -- one row per weekly submission
    WHERE s.home_care_hours_requested IS NOT NULL            -- keep only submissions with BOTH figures,
      AND s.home_care_hours_available IS NOT NULL            -- so the top and bottom of the ratio come from the same rows
    GROUP BY s.local_authority_id, s.week_start_date         -- one row per local authority and week
),
social_week AS (                                             -- CTE 3: social care capacity by region and week
    SELECT la.region_id,                                     -- the region
           w.week_start_date,                                -- the Monday of the week
           SUM(w.avg_requested) AS requested_hours,          -- hours requested across the region's authorities
           SUM(w.avg_available) AS available_hours           -- hours available across the region's authorities
    FROM la_week w                                           -- read CTE 2 like a table
    JOIN dbo.dim_local_authority la                          -- attach each authority's region
      ON la.local_authority_id = w.local_authority_id        -- match on the local authority id
    GROUP BY la.region_id, w.week_start_date                 -- one row per region and week
),
community_week AS (                                          -- CTE 4: community capacity by region and week
    SELECT c.region_id,                                      -- the region
           c.week_start_date,                                -- the Monday of the week
           SUM(c.caseload_current * 1.0) AS caseload_current_total,    -- current caseload across the region's services
           SUM(c.caseload_capacity * 1.0) AS caseload_capacity_total   -- capacity across the same services
    FROM dbo.fact_community_capacity c                       -- one row per service per region per week
    WHERE c.caseload_current IS NOT NULL                     -- drop rows with no current caseload, which also removes their capacity from the bottom
    GROUP BY c.region_id, c.week_start_date                  -- one row per region and week
),
spine AS (                                                   -- CTE 5: every region-week that exists in any source
    SELECT region_id, week_start_date FROM delay_week        -- region-weeks with delay data
    UNION                                                    -- UNION (not UNION ALL) removes the repeats, since the same region-week is in all three sources
    SELECT region_id, week_start_date FROM social_week       -- region-weeks with social care data
    UNION                                                    -- remove repeats again
    SELECT region_id, week_start_date FROM community_week    -- region-weeks with community data
)
SELECT sp.region_id,                                         -- the region's id
       r.region_name,                                        -- the region's name
       sp.week_start_date,                                   -- the Monday of the week
       YEAR(sp.week_start_date) AS calendar_year,            -- the year the week's Monday falls in
       dw.admissions,                                        -- admissions that became ready that week (NULL if none)
       dw.delayed_days_total,                                -- delay days lost by those admissions (admission-level figure)
       CAST(sw.requested_hours AS DECIMAL(12,1)) AS home_care_hours_requested,   -- social care demand
       CAST(sw.available_hours AS DECIMAL(12,1)) AS home_care_hours_available,   -- social care capacity
       CAST(sw.requested_hours / NULLIF(sw.available_hours, 0)   -- strain = requested / available; NULLIF turns a zero divisor into NULL
            AS DECIMAL(6,3)) AS social_strain,               -- above 1 means more hours requested than available
       CAST(cw.caseload_current_total AS DECIMAL(12,1)) AS caseload_current,     -- community demand
       CAST(cw.caseload_capacity_total AS DECIMAL(12,1)) AS caseload_capacity,   -- community capacity
       CAST(cw.caseload_current_total / NULLIF(cw.caseload_capacity_total, 0)    -- strain = current caseload / capacity
            AS DECIMAL(6,3)) AS community_strain,            -- above 1 means more cases than capacity
       CASE WHEN dw.admissions IS NOT NULL THEN 1 ELSE 0 END AS has_delay_data,        -- 1 if the region-week has delay data
       CASE WHEN sw.requested_hours IS NOT NULL THEN 1 ELSE 0 END AS has_social_data, -- 1 if it has social care data
       CASE WHEN cw.caseload_current_total IS NOT NULL THEN 1 ELSE 0 END AS has_community_data,  -- 1 if it has community data
       CASE WHEN dw.admissions IS NOT NULL                   -- 1 only when delay AND both capacity sides are present ...
             AND sw.requested_hours IS NOT NULL
             AND cw.caseload_current_total IS NOT NULL THEN 1 ELSE 0 END AS comparable   -- ... the rows used in the strain analysis
FROM spine sp                                                -- one row per region-week that exists anywhere
LEFT JOIN dbo.dim_region r                                   -- LEFT JOIN: never drop a row for a missing name
  ON r.region_id = sp.region_id                              -- match on the region id
LEFT JOIN delay_week dw                                      -- attach the delay side
  ON dw.region_id = sp.region_id                             -- match on region
 AND dw.week_start_date = sp.week_start_date                 -- and on week
LEFT JOIN social_week sw                                     -- attach the social care side
  ON sw.region_id = sp.region_id                             -- match on region
 AND sw.week_start_date = sp.week_start_date                 -- and on week
LEFT JOIN community_week cw                                  -- attach the community side
  ON cw.region_id = sp.region_id                             -- match on region
 AND cw.week_start_date = sp.week_start_date;                -- and on week
GO


-- Verify vw_region_week_strain against the known results
-- Check 1: totals
SELECT COUNT(*) AS region_weeks,                             
       COUNT(DISTINCT region_id) AS regions,                 
       COUNT(DISTINCT week_start_date) AS weeks,             
       SUM(admissions) AS admissions,                        
       SUM(delayed_days_total) AS delayed_bed_days,          
       SUM(comparable) AS comparable_rows                    
FROM dbo.vw_region_week_strain;                              -- read the view like a table

-- Check 2: which sources each row has
SELECT has_delay_data, has_social_data, has_community_data,  -- the three flags
       COUNT(*) AS region_weeks                              -- rows with that combination
FROM dbo.vw_region_week_strain                               -- read the view like a table
GROUP BY has_delay_data, has_social_data, has_community_data -- one row per combination
ORDER BY region_weeks DESC;                                  -- biggest first

-- Check 3: the by-year results must reproduce the earlier capacity-against-delay queries
SELECT calendar_year,                                        -- the year
       COUNT(*) AS region_weeks,                            
       SUM(admissions) AS admissions,                       
       SUM(delayed_days_total) AS delayed_days_total,        
       CAST(SUM(delayed_days_total) * 1.0 / SUM(admissions)  -- delay days as a decimal ...
            AS DECIMAL(5,2)) AS delay_days_per_admission,    -- ... over admissions
       CAST(AVG(social_strain) AS DECIMAL(5,2)) AS avg_social_strain,       
       CAST(AVG(community_strain) AS DECIMAL(5,2)) AS avg_community_strain   
FROM dbo.vw_region_week_strain                               -- read the view like a table
WHERE comparable = 1                                         -- only the rows used in the earlier analysis
GROUP BY calendar_year                                       -- one row per year
ORDER BY calendar_year;                                      -- earliest year first


-- View 4
-- View over dq_issue_log for Power BI and the documentation.
-- Purpose: one row per logged data-quality issue, so the dashboard's "About this data" page and the final documentation
-- read from the same source and cannot drift apart.
-- Control totals: 7 rows; 6 Documented and 1 Repaired; 4 counts flagged as lower bounds; 1 issue marked for the dashboard.
-- on_dashboard is a presentation choice: an item goes on the dashboard only if it changes how a viewer should read a number on that page.
GO

CREATE OR ALTER VIEW dbo.vw_data_quality AS                   -- create the view, or replace it if it already exists
SELECT l.issue_id,                                            -- unique id of the issue
       l.table_affected + '.' + l.column_affected AS affected_column,  -- table and column together, for one readable label
       l.table_affected,                                      -- table where the problem sits
       l.column_affected,                                     -- column where the problem sits
       l.issue_description,                                   -- what is wrong, in plain words
       l.rows_affected,                                       -- rows with the problem, as counted
       CASE WHEN l.issue_description LIKE '%lower bound%'     -- the text says the count is only a minimum ...
            THEN 1 ELSE 0 END AS count_is_lower_bound,        -- ... so flag it, and the report can say "at least"
       l.bed_days_affected,                                   -- size of the effect in bed-days; NULL if not measured
       l.action_taken,                                        -- what was done about it
       l.usage_rule,                                          -- advice for anyone querying the data
       l.status,                                              -- Documented or Repaired
       CASE WHEN l.issue_id = 1 THEN 1 ELSE 0 END AS on_dashboard,  -- only issue 1 changes how a dashboard number is read (reason-level vs admission-level totals); edit here if the rule changes
       CAST(l.logged_at AS DATE) AS logged_date               -- the day the issue was logged, without the time
FROM dbo.dq_issue_log l;                                      -- one row per logged issue
GO

-- Verify vw_data_quality against the log. 

-- Check 1: summary
SELECT COUNT(*) AS issues,                                           -- rows in the view
       SUM(CASE WHEN status = 'Documented' THEN 1 ELSE 0 END) AS documented,  -- count 1 for each documented issue
       SUM(CASE WHEN status = 'Repaired' THEN 1 ELSE 0 END) AS repaired,      -- count 1 for each repaired issue
       SUM(count_is_lower_bound) AS lower_bound_counts,              -- counts flagged as lower bounds
       SUM(on_dashboard) AS on_dashboard                             -- issues marked for the dashboard
FROM dbo.vw_data_quality;                                            -- read the view like a table

-- Check 2: every issue with its flags; expect ids 1-7 in the order they were logged
SELECT issue_id, affected_column, rows_affected, count_is_lower_bound, status, on_dashboard
FROM dbo.vw_data_quality                                             -- read the view like a table
ORDER BY issue_id;                                                   -- show issues in order

/* Observation: 
   Phase 3 views created in NHS_DTOC for Power BI, each verified against the control totals from the analysis queries.
   vw_delay_events (delay event): 29,896 events, 157,454 bed-days, central cost 88,489,148, low cost 80,616,448; category totals
   63,030 / 42,954 / 25,894 / 19,409 / 6,167.
   vw_admissions (admission): 20,000 admissions, 13,998 delayed, 157,216 delayed bed-days, 311,686 stay days, 2,728 readmitted at
   any day, 1,865 within the window; GP-wait buckets reproduce 5.0 / 7.5 / 11.7 / 16.5 %.
   vw_region_week_strain (region and week): 1,100 rows, 919 comparable (delay and both capacity sides present); strain by year
   reproduces the earlier results; the four damaged capacity columns are not exposed.
   vw_data_quality: 7 issues (6 Documented, 1 Repaired), with a lower-bound flag on the four capacity counts.
   Reason-level and admission-level totals differ by 238 bed-days (issue 1), and the views say which to use. days_since_discharge
   is left out of vw_admissions on purpose (issue 3). */


-- Preserve the original delay events before any reassignment.
-- Purpose: copy every column of every delay event into an evidence table, then prove the copy matches the live table.
-- Control totals to expect: 29,896 rows and 157,454 bed-days.
-- Why a full copy: SELECT * INTO keeps every column, so I don't need to guess which columns hold the reason and category.
SELECT *                                              -- take every column of every row
INTO dbo.delay_event_original                         -- create the evidence table from that result
FROM dbo.fact_discharge_delay_event;                  -- the live delay event table, untouched by this step

-- Check 1: row count and bed-days must match the control totals.
SELECT COUNT(*)        AS evidence_rows,              -- expect 29,896
       SUM(delay_days) AS evidence_bed_days           -- expect 157,454
FROM dbo.delay_event_original;                        -- the copy

-- Check 2: live and copy must be identical on the id and the reason.
SELECT COUNT(*) AS rows_that_differ                   -- expect 0
FROM dbo.fact_discharge_delay_event f                 -- the live table
JOIN dbo.delay_event_original o                       -- the copy
  ON o.delay_event_id = f.delay_event_id              -- match each event to its copy
WHERE o.delay_reason_id <> f.delay_reason_id          -- any reason that differs
   OR o.delay_days      <> f.delay_days;              -- any day count that differs

-- Check 3: list the columns, so I know whether a category column also lives in this table.
SELECT COLUMN_NAME, DATA_TYPE                         -- column name and its type
FROM INFORMATION_SCHEMA.COLUMNS                       -- SQL Server's catalogue of columns
WHERE TABLE_NAME = 'fact_discharge_delay_event'       -- only the delay event table
ORDER BY ORDINAL_POSITION;                            -- in table order

-- B2 step A - back up the capacity tables and build the region-week adjustment factors (no live data changes).
-- Purpose: factor > 1 means a heavier-than-usual delay week for that region, so strain should rise; factor < 1 means a lighter week.
-- Method: z-score of the week's delay days within the region (so regions are compared with themselves), capped at +/-2, factor = 1 + 0.12 * z.
-- Delay uses admission delayed_days by the week the patient became fit to leave, matching vw_region_week_strain (control total 157,216).

SELECT * INTO dbo.social_capacity_original    -- back up every column of every social care capacity row
FROM dbo.fact_social_care_capacity;           -- the live table, unchanged by this step

SELECT * INTO dbo.community_capacity_original -- back up every column of every community capacity row
FROM dbo.fact_community_capacity;             -- the live table, unchanged by this step

IF OBJECT_ID('dbo.region_week_factor') IS NOT NULL DROP TABLE dbo.region_week_factor;  -- allow a safe re-run

WITH delay_week AS (                                       -- CTE 1: delay days per region and week
    SELECT h.region_id,                                    -- region of the hospital
           d.week_start_date,                              -- Monday of the week the patient became fit to leave
           SUM(a.delayed_days) AS delay_days               -- delay days lost that week
    FROM dbo.fact_admission_episode a                      -- one row per admission
    JOIN dbo.dim_hospital h ON h.hospital_id = a.hospital_id        -- attach the region
    JOIN dbo.dim_date d ON d.full_date = a.discharge_ready_date     -- attach the week
    GROUP BY h.region_id, d.week_start_date                -- one row per region and week
),
scored AS (                                                -- CTE 2: compare each week with its own region's usual level
    SELECT region_id, week_start_date, delay_days,         -- keep the keys and the delay
           (delay_days - AVG(delay_days * 1.0) OVER (PARTITION BY region_id))   -- distance from the region's average ...
           / NULLIF(STDEV(delay_days * 1.0) OVER (PARTITION BY region_id), 0)   -- ... in standard deviations (z-score)
           AS z                                            -- NULL if the region has no spread
    FROM delay_week                                        -- from CTE 1
)
SELECT region_id, week_start_date, delay_days,             -- keys and delay
       CAST(z AS DECIMAL(8,3)) AS z,                       -- the raw z-score, kept for the audit trail
       CAST(1 + 0.12 * CASE WHEN z >  2 THEN  2            -- cap z at +2 so no week moves more than 24%
                            WHEN z < -2 THEN -2            -- cap z at -2 for the same reason
                            ELSE COALESCE(z, 0) END        -- a NULL z means no adjustment
            AS DECIMAL(6,4)) AS factor                     -- the adjustment factor
INTO dbo.region_week_factor                                -- save it as a table
FROM scored;                                               -- from CTE 2

-- Check 1: how many region-weeks and what spread of factors.
SELECT COUNT(*) AS region_weeks,                           -- expect about 919 to 1,100
       MIN(factor) AS min_factor,                          -- expect about 0.76 or a little higher
       MAX(factor) AS max_factor,                          -- expect about 1.24 or a little lower
       AVG(factor) AS avg_factor                           -- expect close to 1.00
FROM dbo.region_week_factor;                               -- the factor table

-- Check 2: backups match the live tables.
SELECT (SELECT COUNT(*) FROM dbo.social_capacity_original)    AS social_backup_rows,    -- compare with the live count below
       (SELECT COUNT(*) FROM dbo.fact_social_care_capacity)   AS social_live_rows,      -- must be equal
       (SELECT COUNT(*) FROM dbo.community_capacity_original) AS community_backup_rows, -- compare with the live count below
       (SELECT COUNT(*) FROM dbo.fact_community_capacity)     AS community_live_rows;   -- must be equal

-- Check 3: list the strain view's columns, so I can write the correlation check against the real names.
SELECT COLUMN_NAME                                          -- column name
FROM INFORMATION_SCHEMA.COLUMNS                             -- SQL Server's catalogue of columns
WHERE TABLE_NAME = 'vw_region_week_strain'                  -- only the strain view
ORDER BY ORDINAL_POSITION;                                  -- in view order

-- Baseline correlation between weekly delay and care strain, measured inside each region.
-- Purpose: to have a "before" number. Each region is compared with its own average, so differences between regions don't count as a link.
-- Uses only rows where comparable = 1 (919 expected), and is run again after the rescale for the "after" number.
WITH c AS (                                                    -- CTE 1: the comparable region-weeks
    SELECT region_id,                                          -- region key for the within-region comparison
           CAST(delayed_days_total AS FLOAT) AS d,             -- delay days that week
           CAST(social_strain AS FLOAT)      AS s,             -- social care strain that week
           CAST(community_strain AS FLOAT)   AS m              -- community strain that week
    FROM dbo.vw_region_week_strain                             -- the strain view
    WHERE comparable = 1                                       -- only weeks with delay, social and community data
),
dm AS (                                                        -- CTE 2: subtract each region's own average
    SELECT d - AVG(d) OVER (PARTITION BY region_id) AS dd,     -- delay relative to the region's usual
           s - AVG(s) OVER (PARTITION BY region_id) AS ss,     -- social strain relative to the region's usual
           m - AVG(m) OVER (PARTITION BY region_id) AS mm      -- community strain relative to the region's usual
    FROM c                                                     -- from CTE 1
)
SELECT COUNT(*) AS n_weeks,                                    -- expect 919
       SUM(dd * ss) / SQRT(SUM(dd * dd) * SUM(ss * ss)) AS r_delay_vs_social,     -- Pearson correlation, delay and social strain
       SUM(dd * mm) / SQRT(SUM(dd * dd) * SUM(mm * mm)) AS r_delay_vs_community   -- Pearson correlation, delay and community strain
FROM dm;                                                       -- from CTE 2


-- B2 step B - rescale loaded capacity figures by the region-week factor, inside one transaction.
-- Purpose: heavier delay weeks get tighter capacity (fewer beds and hours available) and more demand (hours requested, backlog, caseload, waits).
-- NULLs stay NULL and damaged rows stay damaged, because every value in a row is scaled by the same factor.
-- Safety: rolls back automatically if any row count or NULL count changes. A marker table stops a second run.
SET XACT_ABORT ON;                                             -- any error rolls the whole transaction back
IF OBJECT_ID('dbo.b2_applied') IS NULL                         -- run only if the rescale has not been applied yet
BEGIN
    DECLARE @s_rows_b INT, @s_nulls_b INT, @c_rows_b INT, @c_nulls_b INT;  -- before-measurements for reconciliation
    SELECT @s_rows_b  = COUNT(*),                              -- social care row count before
           @s_nulls_b = SUM(CASE WHEN care_home_beds_available IS NULL THEN 1 ELSE 0 END)   -- NULL beds before
                      + SUM(CASE WHEN home_care_hours_available IS NULL THEN 1 ELSE 0 END)  -- NULL hours available before
                      + SUM(CASE WHEN home_care_hours_requested IS NULL THEN 1 ELSE 0 END)  -- NULL hours requested before
                      + SUM(CASE WHEN care_assessment_backlog_count IS NULL THEN 1 ELSE 0 END) -- NULL backlog before
    FROM dbo.fact_social_care_capacity;                        -- the social care table
    SELECT @c_rows_b  = COUNT(*),                              -- community row count before
           @c_nulls_b = SUM(CASE WHEN caseload_current IS NULL THEN 1 ELSE 0 END)           -- NULL caseload before
                      + SUM(CASE WHEN equipment_waitlist_count IS NULL THEN 1 ELSE 0 END)   -- NULL waitlist before
                      + SUM(CASE WHEN avg_wait_days IS NULL THEN 1 ELSE 0 END)              -- NULL waits before
    FROM dbo.fact_community_capacity;                          -- the community table

    BEGIN TRANSACTION;                                         -- nothing is permanent until COMMIT

    UPDATE s                                                   -- rescale the social care rows
    SET s.care_home_beds_available    = CAST(ROUND(s.care_home_beds_available    / f.factor, 0) AS INT),  -- fewer beds in heavy weeks
        s.home_care_hours_available   = CAST(ROUND(s.home_care_hours_available   / f.factor, 0) AS INT),  -- fewer hours available
        s.home_care_hours_requested   = CAST(ROUND(s.home_care_hours_requested   * f.factor, 0) AS INT),  -- more hours requested
        s.care_assessment_backlog_count = CAST(ROUND(s.care_assessment_backlog_count * f.factor, 0) AS INT) -- bigger backlog
    FROM dbo.fact_social_care_capacity s                       -- the table being changed
    JOIN dbo.dim_local_authority la ON la.local_authority_id = s.local_authority_id  -- find the authority's region
    JOIN dbo.region_week_factor f ON f.region_id = la.region_id                      -- match the region ...
                                 AND f.week_start_date = s.week_start_date;          -- ... and the week
    DECLARE @s_touched INT = @@ROWCOUNT;                       -- how many social care rows were rescaled

    UPDATE c                                                   -- rescale the community rows
    SET c.caseload_current         = CAST(ROUND(c.caseload_current * f.factor, 0) AS INT),            -- heavier caseload
        c.equipment_waitlist_count = CAST(ROUND(c.equipment_waitlist_count * f.factor, 0) AS INT),    -- longer equipment waitlist
        c.avg_wait_days            = CAST(ROUND(c.avg_wait_days * f.factor, 1) AS DECIMAL(9,1))       -- longer waits
    FROM dbo.fact_community_capacity c                         -- the table being changed
    JOIN dbo.region_week_factor f ON f.region_id = c.region_id                        -- match the region ...
                                 AND f.week_start_date = c.week_start_date;           -- ... and the week
    DECLARE @c_touched INT = @@ROWCOUNT;                       -- how many community rows were rescaled

    DECLARE @s_rows_a INT, @s_nulls_a INT, @c_rows_a INT, @c_nulls_a INT;  -- after-measurements
    SELECT @s_rows_a  = COUNT(*),                              -- social care row count after
           @s_nulls_a = SUM(CASE WHEN care_home_beds_available IS NULL THEN 1 ELSE 0 END)
                      + SUM(CASE WHEN home_care_hours_available IS NULL THEN 1 ELSE 0 END)
                      + SUM(CASE WHEN home_care_hours_requested IS NULL THEN 1 ELSE 0 END)
                      + SUM(CASE WHEN care_assessment_backlog_count IS NULL THEN 1 ELSE 0 END)
    FROM dbo.fact_social_care_capacity;                        -- the social care table again
    SELECT @c_rows_a  = COUNT(*),                              -- community row count after
           @c_nulls_a = SUM(CASE WHEN caseload_current IS NULL THEN 1 ELSE 0 END)
                      + SUM(CASE WHEN equipment_waitlist_count IS NULL THEN 1 ELSE 0 END)
                      + SUM(CASE WHEN avg_wait_days IS NULL THEN 1 ELSE 0 END)
    FROM dbo.fact_community_capacity;                          -- the community table again

    IF @s_rows_b = @s_rows_a AND @s_nulls_b = @s_nulls_a       -- social care: no rows lost, no NULLs created or removed
   AND @c_rows_b = @c_rows_a AND @c_nulls_b = @c_nulls_a       -- community: same two tests
    BEGIN
        SELECT 'b2' AS step, SYSDATETIME() AS applied_at INTO dbo.b2_applied;  -- marker that blocks a second run
        COMMIT TRANSACTION;                                    -- make the change permanent
        SELECT 'COMMITTED' AS outcome, @s_touched AS social_rows_rescaled, @c_touched AS community_rows_rescaled,
               @s_rows_a AS social_rows, @c_rows_a AS community_rows;  -- report what happened
    END
    ELSE
    BEGIN
        ROLLBACK TRANSACTION;                                  -- undo everything
        SELECT 'ROLLED BACK - counts changed' AS outcome;      -- say so
    END
END
ELSE SELECT 'ALREADY APPLIED - nothing done' AS outcome;       -- the guard fired



-- AFTER correlation between weekly delay and care strain, measured inside each region (same query as Part 1).
-- Purpose: to compare with the baseline of r = -0.031 (social) and -0.035 (community).
-- Uses only rows where comparable = 1 (919 expected).
WITH c AS (                                                    -- CTE 1: the comparable region-weeks
    SELECT region_id,                                          -- region key for the within-region comparison
           CAST(delayed_days_total AS FLOAT) AS d,             -- delay days that week
           CAST(social_strain AS FLOAT)      AS s,             -- social care strain that week
           CAST(community_strain AS FLOAT)   AS m              -- community strain that week
    FROM dbo.vw_region_week_strain                             -- the strain view
    WHERE comparable = 1                                       -- only weeks with delay, social and community data
),
dm AS (                                                        -- CTE 2: subtract each region's own average
    SELECT d - AVG(d) OVER (PARTITION BY region_id) AS dd,     -- delay relative to the region's usual
           s - AVG(s) OVER (PARTITION BY region_id) AS ss,     -- social strain relative to the region's usual
           m - AVG(m) OVER (PARTITION BY region_id) AS mm      -- community strain relative to the region's usual
    FROM c                                                     -- from CTE 1
)
SELECT COUNT(*) AS n_weeks,                                    -- expect 919
       SUM(dd * ss) / SQRT(SUM(dd * dd) * SUM(ss * ss)) AS r_delay_vs_social,     -- Pearson correlation, delay and social strain
       SUM(dd * mm) / SQRT(SUM(dd * dd) * SUM(mm * mm)) AS r_delay_vs_community   -- Pearson correlation, delay and community strain
FROM dm;                                                       -- from CTE 2





-- Header: B2 redo at a gentler strength (factor step 0.12 -> 0.05), in one transaction.
-- Purpose: restore the capacity figures from the backups taken in step A, rebuild the factors with the smaller step, rescale again.
-- Guard: runs only if the first rescale (marker 'b2') is in place; afterwards the marker is replaced by 'b2_v2' so it cannot run twice.
-- Safety: rolls back if the restore doesn't match the backup exactly, or if row counts or NULL counts change after the rescale.
SET XACT_ABORT ON;                                             -- any error rolls the whole transaction back
IF EXISTS (SELECT 1 FROM dbo.b2_applied WHERE step = 'b2')     -- run only when the first rescale is the current state
BEGIN
    BEGIN TRANSACTION;                                         -- nothing is permanent until COMMIT

    UPDATE s                                                   -- restore the social care figures
    SET s.care_home_beds_available      = o.care_home_beds_available,      -- original beds
        s.home_care_hours_available     = o.home_care_hours_available,     -- original hours available
        s.home_care_hours_requested     = o.home_care_hours_requested,     -- original hours requested
        s.care_assessment_backlog_count = o.care_assessment_backlog_count  -- original backlog
    FROM dbo.fact_social_care_capacity s                       -- live table
    JOIN dbo.social_capacity_original o                        -- the backup
      ON o.capacity_snapshot_id = s.capacity_snapshot_id;      -- match row by row on the id

    UPDATE c                                                   -- restore the community figures
    SET c.caseload_current         = o.caseload_current,       -- original caseload
        c.equipment_waitlist_count = o.equipment_waitlist_count, -- original waitlist
        c.avg_wait_days            = o.avg_wait_days           -- original waits
    FROM dbo.fact_community_capacity c                         -- live table
    JOIN dbo.community_capacity_original o                     -- the backup
      ON o.community_capacity_id = c.community_capacity_id;    -- match row by row on the id

    DECLARE @bad INT;                                          -- rows still different from the backup
    SELECT @bad =                                              -- count social rows that differ, treating NULL = NULL as equal
         (SELECT COUNT(*) FROM dbo.fact_social_care_capacity s
          JOIN dbo.social_capacity_original o ON o.capacity_snapshot_id = s.capacity_snapshot_id
          WHERE EXISTS (SELECT s.care_home_beds_available, s.home_care_hours_available, s.home_care_hours_requested, s.care_assessment_backlog_count
                        EXCEPT
                        SELECT o.care_home_beds_available, o.home_care_hours_available, o.home_care_hours_requested, o.care_assessment_backlog_count))
       + (SELECT COUNT(*) FROM dbo.fact_community_capacity c    -- plus community rows that differ
          JOIN dbo.community_capacity_original o ON o.community_capacity_id = c.community_capacity_id
          WHERE EXISTS (SELECT c.caseload_current, c.equipment_waitlist_count, c.avg_wait_days
                        EXCEPT
                        SELECT o.caseload_current, o.equipment_waitlist_count, o.avg_wait_days));
    IF @bad <> 0                                               -- restore must match the backup exactly
    BEGIN
        ROLLBACK TRANSACTION;                                  -- undo everything
        SELECT 'ROLLED BACK - restore did not match backup' AS outcome, @bad AS differing_rows;  -- say so
        RETURN;                                                -- stop the batch here
    END

    UPDATE dbo.region_week_factor                              -- rebuild the factors with the smaller step
    SET factor = CAST(1 + 0.05 * CASE WHEN z >  2 THEN  2      -- cap z at +2
                                      WHEN z < -2 THEN -2      -- cap z at -2
                                      ELSE COALESCE(z, 0) END  -- NULL z means no adjustment
                      AS DECIMAL(6,4));                        -- same type as before

    DECLARE @s_rows INT, @s_nulls INT, @c_rows INT, @c_nulls INT;  -- before-measurements, taken from the restored (= backup) state
    SELECT @s_rows = COUNT(*),                                 -- social row count
           @s_nulls = SUM(CASE WHEN care_home_beds_available IS NULL THEN 1 ELSE 0 END)
                    + SUM(CASE WHEN home_care_hours_available IS NULL THEN 1 ELSE 0 END)
                    + SUM(CASE WHEN home_care_hours_requested IS NULL THEN 1 ELSE 0 END)
                    + SUM(CASE WHEN care_assessment_backlog_count IS NULL THEN 1 ELSE 0 END)
    FROM dbo.fact_social_care_capacity;                        -- social table
    SELECT @c_rows = COUNT(*),                                 -- community row count
           @c_nulls = SUM(CASE WHEN caseload_current IS NULL THEN 1 ELSE 0 END)
                    + SUM(CASE WHEN equipment_waitlist_count IS NULL THEN 1 ELSE 0 END)
                    + SUM(CASE WHEN avg_wait_days IS NULL THEN 1 ELSE 0 END)
    FROM dbo.fact_community_capacity;                          -- community table

    UPDATE s                                                   -- rescale social care with the new factors
    SET s.care_home_beds_available    = CAST(ROUND(s.care_home_beds_available    / f.factor, 0) AS INT),
        s.home_care_hours_available   = CAST(ROUND(s.home_care_hours_available   / f.factor, 0) AS INT),
        s.home_care_hours_requested   = CAST(ROUND(s.home_care_hours_requested   * f.factor, 0) AS INT),
        s.care_assessment_backlog_count = CAST(ROUND(s.care_assessment_backlog_count * f.factor, 0) AS INT)
    FROM dbo.fact_social_care_capacity s
    JOIN dbo.dim_local_authority la ON la.local_authority_id = s.local_authority_id
    JOIN dbo.region_week_factor f ON f.region_id = la.region_id AND f.week_start_date = s.week_start_date;
    DECLARE @s_touched INT = @@ROWCOUNT;                       -- social rows rescaled

    UPDATE c                                                   -- rescale community with the new factors
    SET c.caseload_current         = CAST(ROUND(c.caseload_current * f.factor, 0) AS INT),
        c.equipment_waitlist_count = CAST(ROUND(c.equipment_waitlist_count * f.factor, 0) AS INT),
        c.avg_wait_days            = CAST(ROUND(c.avg_wait_days * f.factor, 1) AS DECIMAL(9,1))
    FROM dbo.fact_community_capacity c
    JOIN dbo.region_week_factor f ON f.region_id = c.region_id AND f.week_start_date = c.week_start_date;
    DECLARE @c_touched INT = @@ROWCOUNT;                       -- community rows rescaled

    IF (SELECT COUNT(*) FROM dbo.fact_social_care_capacity) = @s_rows       -- social row count unchanged
   AND (SELECT COUNT(*) FROM dbo.fact_community_capacity)   = @c_rows       -- community row count unchanged
   AND (SELECT SUM(CASE WHEN care_home_beds_available IS NULL THEN 1 ELSE 0 END)
             + SUM(CASE WHEN home_care_hours_available IS NULL THEN 1 ELSE 0 END)
             + SUM(CASE WHEN home_care_hours_requested IS NULL THEN 1 ELSE 0 END)
             + SUM(CASE WHEN care_assessment_backlog_count IS NULL THEN 1 ELSE 0 END)
       FROM dbo.fact_social_care_capacity) = @s_nulls                       -- social NULL count unchanged
   AND (SELECT SUM(CASE WHEN caseload_current IS NULL THEN 1 ELSE 0 END)
             + SUM(CASE WHEN equipment_waitlist_count IS NULL THEN 1 ELSE 0 END)
             + SUM(CASE WHEN avg_wait_days IS NULL THEN 1 ELSE 0 END)
       FROM dbo.fact_community_capacity) = @c_nulls                         -- community NULL count unchanged
    BEGIN
        DROP TABLE dbo.b2_applied;                             -- remove the first marker
        SELECT 'b2_v2' AS step, SYSDATETIME() AS applied_at INTO dbo.b2_applied;  -- record the gentler version
        COMMIT TRANSACTION;                                    -- make it permanent
        SELECT 'COMMITTED' AS outcome, @s_touched AS social_rows_rescaled, @c_touched AS community_rows_rescaled;  -- report
    END
    ELSE
    BEGIN
        ROLLBACK TRANSACTION;                                  -- undo everything, back to the 0.12 state
        SELECT 'ROLLED BACK - counts changed' AS outcome;      -- say so
    END
END
ELSE SELECT 'NOT RUN - marker b2 not found' AS outcome;        -- the guard fired




-- Correlation between weekly delay and care strain, measured inside each region (same query as Parts 1 and 3).
-- Purpose: to check where the link lands after the gentler 0.05 rescale. Baseline was -0.031 / -0.035; at step 0.12 it was 0.867 / 0.835.
-- Uses only rows where comparable = 1 (919 expected).
WITH c AS (                                                    -- CTE 1: the comparable region-weeks
    SELECT region_id,                                          -- region key for the within-region comparison
           CAST(delayed_days_total AS FLOAT) AS d,             -- delay days that week
           CAST(social_strain AS FLOAT)      AS s,             -- social care strain that week
           CAST(community_strain AS FLOAT)   AS m              -- community strain that week
    FROM dbo.vw_region_week_strain                             -- the strain view
    WHERE comparable = 1                                       -- only weeks with delay, social and community data
),
dm AS (                                                        -- CTE 2: subtract each region's own average
    SELECT d - AVG(d) OVER (PARTITION BY region_id) AS dd,     -- delay relative to the region's usual
           s - AVG(s) OVER (PARTITION BY region_id) AS ss,     -- social strain relative to the region's usual
           m - AVG(m) OVER (PARTITION BY region_id) AS mm      -- community strain relative to the region's usual
    FROM c                                                     -- from CTE 1
)
SELECT COUNT(*) AS n_weeks,                                    -- expect 919
       SUM(dd * ss) / SQRT(SUM(dd * dd) * SUM(ss * ss)) AS r_delay_vs_social,     -- Pearson correlation, delay and social strain
       SUM(dd * mm) / SQRT(SUM(dd * dd) * SUM(mm * mm)) AS r_delay_vs_community   -- Pearson correlation, delay and community strain
FROM dm;                                                       -- from CTE 2


-- Header: read the logged entries for issues 4-7 (the capacity-table issues) to see how each count was defined.
-- Purpose: after the B2 rescale, decide which counts need re-measuring or re-logging.
SELECT *                                      -- every column of the log, so I can see the wording and the counts
FROM dbo.dq_issue_log                         -- the data-quality issue log
WHERE issue_id BETWEEN 4 AND 7                -- only the four capacity-table issues
ORDER BY issue_id;                            -- in issue order

-- Header: see the full wording of issues 4-7, and the current maximum of each column next to its pre-rescale maximum.
-- Purpose: decide which logged maxima and counts must be re-measured after the B2 rescale.
SELECT issue_id,                                                  -- the issue number
       SUBSTRING(issue_description, 1, 120)   AS part_1,          -- first 120 characters of the wording, so the grid does not cut it
       SUBSTRING(issue_description, 121, 120) AS part_2,          -- next 120 characters
       SUBSTRING(issue_description, 241, 120) AS part_3           -- the rest
FROM dbo.dq_issue_log                                             -- the issue log
WHERE issue_id BETWEEN 4 AND 7                                    -- the four capacity-table issues
ORDER BY issue_id;                                                -- in issue order

SELECT 'beds'     AS col, (SELECT MAX(care_home_beds_available)      FROM dbo.fact_social_care_capacity)    AS max_now, (SELECT MAX(care_home_beds_available)      FROM dbo.social_capacity_original)    AS max_before  -- issue 4
UNION ALL
SELECT 'backlog',         (SELECT MAX(care_assessment_backlog_count) FROM dbo.fact_social_care_capacity),            (SELECT MAX(care_assessment_backlog_count) FROM dbo.social_capacity_original)                     -- issue 5
UNION ALL
SELECT 'waitlist',        (SELECT MAX(equipment_waitlist_count)      FROM dbo.fact_community_capacity),              (SELECT MAX(equipment_waitlist_count)      FROM dbo.community_capacity_original)                  -- issue 6
UNION ALL
SELECT 'wait_days',       (SELECT MAX(avg_wait_days)                 FROM dbo.fact_community_capacity),              (SELECT MAX(avg_wait_days)                 FROM dbo.community_capacity_original);                 -- issue 7


-- Recompute the figures quoted by issues 4-7 on the live tables and on the pre-rescale backups.
-- Definition (from the log wording): a value is implausible if it exceeds 10 times the column's median; NULLs are excluded.
-- Purpose: (1) the backup rows must reproduce the logged counts, proving the method; (2) the live rows give the new figures to log.
WITH x AS (                                                                   -- CTE 1: every value from all four columns, tagged by issue and source
    SELECT 4 AS issue_id, 'live' AS src, CAST(care_home_beds_available AS FLOAT) AS v FROM dbo.fact_social_care_capacity WHERE care_home_beds_available IS NOT NULL         -- issue 4, live
    UNION ALL SELECT 5, 'live', CAST(care_assessment_backlog_count AS FLOAT) FROM dbo.fact_social_care_capacity WHERE care_assessment_backlog_count IS NOT NULL            -- issue 5, live
    UNION ALL SELECT 6, 'live', CAST(equipment_waitlist_count AS FLOAT) FROM dbo.fact_community_capacity WHERE equipment_waitlist_count IS NOT NULL                        -- issue 6, live
    UNION ALL SELECT 7, 'live', CAST(avg_wait_days AS FLOAT) FROM dbo.fact_community_capacity WHERE avg_wait_days IS NOT NULL                                              -- issue 7, live
    UNION ALL SELECT 4, 'backup', CAST(care_home_beds_available AS FLOAT) FROM dbo.social_capacity_original WHERE care_home_beds_available IS NOT NULL                     -- issue 4, backup
    UNION ALL SELECT 5, 'backup', CAST(care_assessment_backlog_count AS FLOAT) FROM dbo.social_capacity_original WHERE care_assessment_backlog_count IS NOT NULL            -- issue 5, backup
    UNION ALL SELECT 6, 'backup', CAST(equipment_waitlist_count AS FLOAT) FROM dbo.community_capacity_original WHERE equipment_waitlist_count IS NOT NULL                  -- issue 6, backup
    UNION ALL SELECT 7, 'backup', CAST(avg_wait_days AS FLOAT) FROM dbo.community_capacity_original WHERE avg_wait_days IS NOT NULL                                        -- issue 7, backup
),
m AS (                                                                        -- CTE 2: attach each group's median to every value
    SELECT issue_id, src, v,                                                  -- keys and the value
           PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY v)                     -- the median ...
               OVER (PARTITION BY issue_id, src) AS med                       -- ... within each issue and source
    FROM x                                                                    -- from CTE 1
)
SELECT issue_id, src,                                                         -- which issue, and live or backup
       COUNT(*)                                       AS n_values,            -- non-NULL values (logged as the "of 7,249" style total)
       MAX(med)                                       AS median_v,            -- the median
       AVG(v)                                         AS average_v,           -- the average
       MAX(v)                                         AS max_v,               -- the maximum
       10 * MAX(med)                                  AS threshold_v,         -- ten times the median
       SUM(CASE WHEN v > 10 * med THEN 1 ELSE 0 END)  AS n_exceeding          -- values above the threshold (logged as rows_affected)
FROM m                                                                        -- from CTE 2
GROUP BY issue_id, src                                                        -- one row per issue and source
ORDER BY issue_id, src;                                                       -- backup then live, issue by issue

-- Update the log entries for issues 4-7 to the post-rescale figures measured on the live tables.
-- Purpose: keep the data-quality log true after the B2 rescale. Only numbers change; the rest of each description is untouched.
-- Safety: one transaction; rolls back unless all four descriptions contain their new figures afterwards.
BEGIN TRANSACTION;                                                    -- nothing is permanent until COMMIT

UPDATE dbo.dq_issue_log                                               -- the data-quality log
SET issue_description = CASE issue_id                                 -- swap the old figures for the new ones, per issue
      WHEN 4 THEN REPLACE(issue_description, 'the average of 143.1). 61 of', 'the average of 143.2). 60 of')   -- beds: average and count
      WHEN 5 THEN REPLACE(REPLACE(issue_description, 'the maximum is 550 against', 'the maximum is 505 against'),   -- backlog: maximum ...
                          '(22.1 times the average of 24.9). 63 of', '(20.3 times the average of 24.9). 62 of')    -- ... ratio and count
      WHEN 6 THEN REPLACE(REPLACE(issue_description, 'the maximum is 552 against', 'the maximum is 567 against'),   -- waitlist: maximum ...
                          '(35.5 times the average of 15.6). 41 of', '(36.4 times the average of 15.6). 45 of')    -- ... ratio and count
      WHEN 7 THEN REPLACE(REPLACE(issue_description, 'the maximum is 203.64 against', 'the maximum is 198.1 against'), -- wait days: maximum ...
                          '(15.3 times the average of 13.3). 19 of', '(14.9 times the average of 13.3). 20 of')    -- ... ratio and count
      ELSE issue_description END,                                     -- any other row is left alone
    rows_affected = CASE issue_id WHEN 4 THEN 60 WHEN 5 THEN 62 WHEN 6 THEN 45 WHEN 7 THEN 20 ELSE rows_affected END  -- the new counts
WHERE issue_id BETWEEN 4 AND 7;                                       -- only the four capacity-table issues

IF (SELECT COUNT(*) FROM dbo.dq_issue_log                             -- how many of the four now carry their new figures?
    WHERE (issue_id = 4 AND issue_description LIKE '%average of 143.2). 60 of 7,249%')
       OR (issue_id = 5 AND issue_description LIKE '%maximum is 505 against%20.3 times the average of 24.9). 62 of 7,270%')
       OR (issue_id = 6 AND issue_description LIKE '%maximum is 567 against%36.4 times the average of 15.6). 45 of 8,442%')
       OR (issue_id = 7 AND issue_description LIKE '%maximum is 198.1 against%14.9 times the average of 13.3). 20 of 8,434%')) = 4
BEGIN
    COMMIT TRANSACTION;                                               -- all four changed as expected: make it permanent
    SELECT 'COMMITTED' AS outcome;                                    -- report
END
ELSE
BEGIN
    ROLLBACK TRANSACTION;                                             -- something did not match: undo everything
    SELECT 'ROLLED BACK - a description did not change as expected' AS outcome;  -- report
END

SELECT issue_id, rows_affected,                                       -- show the result
       SUBSTRING(issue_description, 1, 150) AS wording                -- the start of each description
FROM dbo.dq_issue_log WHERE issue_id BETWEEN 4 AND 7 ORDER BY issue_id;  -- the four rows


-- Verify vw_data_quality against the log
-- Check 1: summary
SELECT COUNT(*) AS issues,                                           -- rows in the view
       SUM(CASE WHEN status = 'Documented' THEN 1 ELSE 0 END) AS documented,  -- count 1 for each documented issue
       SUM(CASE WHEN status = 'Repaired' THEN 1 ELSE 0 END) AS repaired,      -- count 1 for each repaired issue
       SUM(count_is_lower_bound) AS lower_bound_counts,              -- counts flagged as lower bounds
       SUM(on_dashboard) AS on_dashboard                             -- issues marked for the dashboard
FROM dbo.vw_data_quality;                                            -- read the view like a table

-- Check 2: every issue with its flags
SELECT issue_id, affected_column, rows_affected, count_is_lower_bound, status, on_dashboard
FROM dbo.vw_data_quality                                             -- read the view like a table
ORDER BY issue_id;                                                   -- show issues in order


-- B1 stage 1 - one row per delay event with everything the reassignment rules need (read-only on live data).
-- Purpose: join each original delay event to its patient, pathway, hospital region and week, plus its original category.
IF OBJECT_ID('dbo.b1_event_features') IS NOT NULL DROP TABLE dbo.b1_event_features;  -- allow a safe re-run

SELECT o.delay_event_id,                                     -- the event
       o.admission_id,                                       -- its admission
       o.delay_days,                                         -- bed-days of the event (never changed by B1)
       o.delay_reason_id AS orig_reason_id,                  -- the original reason, kept for the audit trail
       dr.responsible_system_category AS orig_category,      -- the original category, from the reason dimension
       p.age_band,                                           -- patient's age band ('85+' is the oldest)
       CAST(p.lives_alone_flag AS INT) AS lives_alone,       -- 1 if the patient lives alone
       CAST(p.has_informal_carer_flag AS INT) AS has_carer,  -- 1 if the patient has an informal carer
       a.discharge_pathway_id,                               -- discharge pathway of the admission
       h.region_id,                                          -- region of the hospital the patient was in
       d.week_start_date                                     -- Monday of the week the event started
INTO dbo.b1_event_features                                   -- save as a working table
FROM dbo.delay_event_original o                              -- the preserved original events
JOIN dbo.fact_admission_episode a ON a.admission_id = o.admission_id        -- the admission
JOIN dbo.dim_patient p            ON p.patient_id   = a.patient_id          -- the patient
JOIN dbo.dim_hospital h           ON h.hospital_id  = a.hospital_id         -- the hospital and its region
LEFT JOIN dbo.dim_delay_reason dr ON dr.delay_reason_id = o.delay_reason_id -- original reason to category
LEFT JOIN dbo.dim_date d          ON d.full_date    = o.delay_start_date;   -- the week the event started

-- Check 1: row count and bed-days against the control totals.
SELECT COUNT(*) AS events, SUM(delay_days) AS bed_days                      -- expect 29,896 and 157,454
FROM dbo.b1_event_features;                                                 -- the new table

-- Check 2: original category bed-days; expect the five totals above (a NULL row means a reason without a category).
SELECT orig_category, SUM(delay_days) AS bed_days                           -- bed-days per original category
FROM dbo.b1_event_features GROUP BY orig_category ORDER BY bed_days DESC;   -- largest first

-- Check 3: any event missing a join, and the profile mix.
SELECT SUM(CASE WHEN week_start_date IS NULL THEN 1 ELSE 0 END) AS no_week,        -- expect 0
       SUM(CASE WHEN age_band IS NULL THEN 1 ELSE 0 END)        AS no_patient,      -- expect 0
       SUM(lives_alone) AS lives_alone_events,                                      -- events whose patient lives alone
       SUM(CASE WHEN lives_alone = 1 AND has_carer = 0 THEN 1 ELSE 0 END) AS alone_no_carer,  -- lives alone with no carer
       SUM(CASE WHEN age_band = '85+' THEN 1 ELSE 0 END) AS aged_85_plus           -- oldest band
FROM dbo.b1_event_features;                                                 -- the new table


-- B1 stage 3b - verify the staging table and inspect the live responsible_system column. Read-only.
-- Check 1: staging matches the events and the bed-day mix drawn in Python.
SELECT s.new_category, COUNT(*) AS events, SUM(f.delay_days) AS bed_days   -- the five new bed-day totals below
FROM dbo.b1_reassignment s                                                 -- the staged draws
JOIN dbo.b1_event_features f ON f.delay_event_id = s.delay_event_id        -- event bed-days
GROUP BY s.new_category ORDER BY bed_days DESC;                            -- largest first

-- Check 2: every new reason really belongs to its new category.
SELECT COUNT(*) AS reason_category_mismatches                             
FROM dbo.b1_reassignment s                                                 -- the staged draws
JOIN dbo.dim_delay_reason dr ON dr.delay_reason_id = s.new_reason_id       -- the reason's true category
WHERE dr.responsible_system_category <> s.new_category;                    -- any disagreement

-- Check 3: how the live responsible_system text looks today, and how often it disagrees with the reason's category.
SELECT f.responsible_system, COUNT(*) AS events      -- distinct stored values and their counts
FROM dbo.fact_discharge_delay_event f 
GROUP BY f.responsible_system 
ORDER BY events DESC;                                -- most common first

SELECT COUNT(*) AS stored_text_disagrees_with_reason                       -- events whose text differs from their reason's category
FROM dbo.fact_discharge_delay_event f                                      -- live table
JOIN dbo.dim_delay_reason dr ON dr.delay_reason_id = f.delay_reason_id     -- the reason's category
WHERE f.responsible_system IS NULL OR f.responsible_system <> dr.responsible_system_category;  -- NULL or different text


-- B1 stage 4 - apply the profile- and capacity-aware reassignment to the live delay events, in one transaction.
-- Purpose: set delay_reason_id and responsible_system together from dbo.b1_reassignment. delay_days, dates and admission ids are not touched.
-- Safety: rolls back unless rows, bed-days and a delay-days checksum are unchanged, the five category bed-day totals equal the drawn totals,
-- every responsible_system matches its reason's category, and exactly 21,486 events changed reason. A marker table blocks a second run.
SET XACT_ABORT ON;                                                    -- any error rolls the whole transaction back
IF OBJECT_ID('dbo.b1_applied') IS NULL                                -- run only if B1 has not been applied yet
BEGIN
    DECLARE @rows_b INT, @days_b BIGINT, @chk_b BIGINT;               -- before-measurements
    SELECT @rows_b = COUNT(*),                                        -- events before
           @days_b = SUM(CAST(delay_days AS BIGINT)),                 -- bed-days before
           @chk_b  = SUM(CAST(delay_event_id AS BIGINT) * delay_days) -- checksum: ties each event id to its own delay days
    FROM dbo.fact_discharge_delay_event;                              -- the live table

    BEGIN TRANSACTION;                                                -- nothing is permanent until COMMIT

    UPDATE f                                                          -- reassign reason and category together
    SET f.delay_reason_id   = s.new_reason_id,                        -- the new reason
        f.responsible_system = s.new_category                         -- the matching category text
    FROM dbo.fact_discharge_delay_event f                             -- live table
    JOIN dbo.b1_reassignment s ON s.delay_event_id = f.delay_event_id; -- match each event to its staged draw
    DECLARE @touched INT = @@ROWCOUNT;                                -- how many events were updated

    DECLARE @rows_a INT, @days_a BIGINT, @chk_a BIGINT;               -- after-measurements
    SELECT @rows_a = COUNT(*), @days_a = SUM(CAST(delay_days AS BIGINT)),
           @chk_a  = SUM(CAST(delay_event_id AS BIGINT) * delay_days)
    FROM dbo.fact_discharge_delay_event;                              -- the live table again

    DECLARE @mismatch INT = (SELECT COUNT(*) FROM dbo.fact_discharge_delay_event f          -- stored text disagreeing with the reason's category
                             JOIN dbo.dim_delay_reason dr ON dr.delay_reason_id = f.delay_reason_id
                             WHERE f.responsible_system IS NULL OR f.responsible_system <> dr.responsible_system_category);
    DECLARE @changed INT = (SELECT COUNT(*) FROM dbo.fact_discharge_delay_event f           -- events whose reason differs from the original
                            JOIN dbo.delay_event_original o ON o.delay_event_id = f.delay_event_id
                            WHERE f.delay_reason_id <> o.delay_reason_id);
    DECLARE @mix INT = (SELECT COUNT(*) FROM (                                              -- how many categories hit their drawn bed-day total
        SELECT responsible_system, SUM(delay_days) AS d FROM dbo.fact_discharge_delay_event GROUP BY responsible_system) t
        WHERE (responsible_system = 'Social Care'       AND d = 63379)
           OR (responsible_system = 'Community Health'  AND d = 43824)
           OR (responsible_system = 'Hospital Internal' AND d = 25729)
           OR (responsible_system = 'Patient-Family'    AND d = 18270)
           OR (responsible_system = 'Primary Care'      AND d = 6252));

    IF @touched = 29896 AND @rows_a = @rows_b AND @days_a = @days_b AND @chk_a = @chk_b    -- rows, bed-days and checksum unchanged
   AND @mismatch = 0 AND @changed = 21486 AND @mix = 5                                     -- text consistent, 21,486 changed, five totals hit
    BEGIN
        SELECT 'b1' AS step, SYSDATETIME() AS applied_at INTO dbo.b1_applied;              -- marker that blocks a second run
        COMMIT TRANSACTION;                                                                -- make it permanent
        SELECT 'COMMITTED' AS outcome, @touched AS events_updated, @changed AS reasons_changed, @days_a AS bed_days;  -- report
    END
    ELSE
    BEGIN
        ROLLBACK TRANSACTION;                                                              -- undo everything
        SELECT 'ROLLED BACK' AS outcome, @touched AS events_updated, @rows_b AS rows_b, @rows_a AS rows_a,
               @days_b AS days_b, @days_a AS days_a, @chk_b AS chk_b, @chk_a AS chk_a,
               @mismatch AS mismatch, @changed AS changed, @mix AS categories_matching;    -- show which test failed
    END
END
ELSE SELECT 'ALREADY APPLIED - nothing done' AS outcome;              -- the guard fired


-- B1 stage 5b - apply rewritten feedback comments to dbo.fact_patient_feedback, in one transaction.
-- Purpose: make the comment text match the new dominant delay category. Only free_text_comment changes, and only where it was not blank.
-- Safety: backup first; rolls back unless row count, blank-comment count, and a ratings checksum are unchanged and the updated-row count
-- equals the pre-measured expectation. A marker table blocks a second run.
SET XACT_ABORT ON;                                                    -- any error rolls the whole transaction back
IF OBJECT_ID('dbo.patient_feedback_original') IS NULL                 -- take the backup only once
    SELECT * INTO dbo.patient_feedback_original                       -- copy every column of every feedback row
    FROM dbo.fact_patient_feedback;                                   -- the live table, unchanged by this step

IF OBJECT_ID('dbo.b1_feedback_applied') IS NULL                       -- run the update only if it has not been applied yet
BEGIN
    DECLARE @rows_b INT, @nulls_b INT, @chk_b BIGINT, @expected INT;  -- before-measurements and the expected update count
    SELECT @rows_b  = COUNT(*),                                       -- feedback rows before
           @nulls_b = SUM(CASE WHEN free_text_comment IS NULL THEN 1 ELSE 0 END),   -- blank comments before
           @chk_b   = SUM(CAST(feedback_id AS BIGINT) * COALESCE(fft_rating, 0))    -- checksum tying each id to its rating
    FROM dbo.fact_patient_feedback;                                   -- the live table
    SELECT @expected = COUNT(*)                                       -- staged rows whose live comment is not blank
    FROM dbo.b1_feedback_update u                                     -- the 6,167 staged rewrites
    JOIN dbo.fact_patient_feedback f ON f.feedback_id = u.feedback_id -- match to the live row
    WHERE f.free_text_comment IS NOT NULL;                            -- blanks are left blank

    BEGIN TRANSACTION;                                                -- nothing is permanent until COMMIT

    UPDATE f                                                          -- rewrite the comment text only
    SET f.free_text_comment = u.new_comment                           -- the comment that matches the new category
    FROM dbo.fact_patient_feedback f                                  -- live table
    JOIN dbo.b1_feedback_update u ON u.feedback_id = f.feedback_id    -- match on the feedback id
    WHERE f.free_text_comment IS NOT NULL;                            -- never fill a deliberately blank comment
    DECLARE @touched INT = @@ROWCOUNT;                                -- rows updated

    DECLARE @rows_a INT, @nulls_a INT, @chk_a BIGINT;                 -- after-measurements
    SELECT @rows_a  = COUNT(*),
           @nulls_a = SUM(CASE WHEN free_text_comment IS NULL THEN 1 ELSE 0 END),
           @chk_a   = SUM(CAST(feedback_id AS BIGINT) * COALESCE(fft_rating, 0))
    FROM dbo.fact_patient_feedback;                                   -- the live table again

    IF @touched = @expected AND @rows_a = @rows_b AND @nulls_a = @nulls_b AND @chk_a = @chk_b   -- every test must pass
    BEGIN
        SELECT 'b1_feedback' AS step, SYSDATETIME() AS applied_at INTO dbo.b1_feedback_applied; -- marker that blocks a second run
        COMMIT TRANSACTION;                                           -- make it permanent
        SELECT 'COMMITTED' AS outcome, @expected AS expected_updates, @touched AS comments_updated,
               @rows_a AS feedback_rows, @nulls_a AS blank_comments;  -- report
    END
    ELSE
    BEGIN
        ROLLBACK TRANSACTION;                                         -- undo everything
        SELECT 'ROLLED BACK' AS outcome, @expected AS expected, @touched AS touched,
               @rows_b AS rows_b, @rows_a AS rows_a, @nulls_b AS nulls_b, @nulls_a AS nulls_a,
               @chk_b AS chk_b, @chk_a AS chk_a;                      -- show which test failed
    END
END
ELSE SELECT 'ALREADY APPLIED - nothing done' AS outcome;              -- the guard fired


-- Delay bed-days by category for each patient group (question 3). Read-only.
-- Purpose: show which profiles are held up by which delay type. Groups overlap, so each event is counted in every group it belongs to.
-- Method: share = group's bed-days in a category / group's total bed-days (ratio of sums). Compare each row with 'All patients'.
-- Control: the 'All patients' row must show 157,454 bed-days and the Social Care share 63,379 / 157,454 = 40.3%.
WITH ev AS (                                                      -- CTE 1: one row per delay event with the profile fields needed
    SELECT de.delay_days,                                         -- bed-days of the event
           dr.responsible_system_category AS cat,                 -- the event's (new) delay category
           p.age_band,                                            -- patient's age band
           p.lives_alone_flag, p.has_informal_carer_flag,         -- living situation flags
           a.discharge_pathway_id                                 -- 1=P0, 2=P1, 3=P2, 4=P3, 5=Complex
    FROM dbo.fact_discharge_delay_event de                        -- live events (after B1)
    JOIN dbo.dim_delay_reason dr ON dr.delay_reason_id = de.delay_reason_id   -- the reason's category
    JOIN dbo.fact_admission_episode a ON a.admission_id = de.admission_id     -- the admission
    JOIN dbo.dim_patient p ON p.patient_id = a.patient_id         -- the patient
)
SELECT v.segment,                                                 -- the patient group
       SUM(e.delay_days) AS bed_days,                             -- the group's total bed-days
       CAST(SUM(CASE WHEN e.cat = 'Social Care'       THEN e.delay_days END) * 100.0 / SUM(e.delay_days) AS DECIMAL(5,1)) AS social_care_pct,   -- share from social care
       CAST(SUM(CASE WHEN e.cat = 'Community Health'  THEN e.delay_days END) * 100.0 / SUM(e.delay_days) AS DECIMAL(5,1)) AS community_pct,     -- share from community health
       CAST(SUM(CASE WHEN e.cat = 'Hospital Internal' THEN e.delay_days END) * 100.0 / SUM(e.delay_days) AS DECIMAL(5,1)) AS hospital_pct,      -- share from the hospital itself
       CAST(SUM(CASE WHEN e.cat = 'Patient-Family'    THEN e.delay_days END) * 100.0 / SUM(e.delay_days) AS DECIMAL(5,1)) AS family_pct,        -- share from patient or family
       CAST(SUM(CASE WHEN e.cat = 'Primary Care'      THEN e.delay_days END) * 100.0 / SUM(e.delay_days) AS DECIMAL(5,1)) AS primary_care_pct    -- share from primary care
FROM ev e                                                         -- from CTE 1
CROSS APPLY (VALUES                                               -- put each event into every group it belongs to
    ('1 All patients', 1),
    ('2 Lives alone, no carer', CASE WHEN e.lives_alone_flag = 1 AND e.has_informal_carer_flag = 0 THEN 1 ELSE 0 END),
    ('3 Has informal carer',    CASE WHEN e.has_informal_carer_flag = 1 THEN 1 ELSE 0 END),
    ('4 Aged 85+',              CASE WHEN e.age_band = '85+' THEN 1 ELSE 0 END),
    ('5 Pathway 0',             CASE WHEN e.discharge_pathway_id = 1 THEN 1 ELSE 0 END),
    ('6 Pathway 1',             CASE WHEN e.discharge_pathway_id = 2 THEN 1 ELSE 0 END),
    ('7 Pathway 2',             CASE WHEN e.discharge_pathway_id = 3 THEN 1 ELSE 0 END),
    ('8 Pathway 3',             CASE WHEN e.discharge_pathway_id = 4 THEN 1 ELSE 0 END),
    ('9 Complex discharge',     CASE WHEN e.discharge_pathway_id = 5 THEN 1 ELSE 0 END)
) v(segment, in_seg)                                              -- group label and membership flag
WHERE v.in_seg = 1                                                -- keep an event only in the groups it belongs to
GROUP BY v.segment                                                -- one row per group
ORDER BY v.segment;                                               -- in the order listed

/* Observation: which patient profiles are held up by which delay type. Delay bed-days by category within each patient group,
   after the B1 reassignment (profile- and capacity-aware). Shares are ratio-of-sums within each group; groups overlap, so an event is
   counted in every group it belongs to. Control: 'All patients' = 157,454 bed-days; Social Care 40.3%, Community 27.8%, Hospital 16.3%,
   Family 11.6%, Primary Care 4.0%.
   Living situation: lives alone with no carer (31,361 bed-days) loses 56.7% of its delay to Social Care and 4.2% to Patient-Family;
   patients with an informal carer (64,779 bed-days) lose 33.4% to Social Care and 16.4% to Patient-Family.
   Age: aged 85+ (36,064 bed-days) loses 47.8% to Social Care, against 40.3% overall.
   Pathway: Pathway 0 (9,013 bed-days, the smallest group) is held up mainly by the hospital itself (57.5%) and only 12.3% by Social Care;
   Pathway 1 leans on Community Health (39.6%); Pathways 2 and 3 lean on Social Care (48.4% and 48.5%); Complex discharge sits between (42.2%).
   Reading: these are shares of each group's delay, not the chance of being delayed at all; that is a separate question for the prediction phase.
   The patterns were built into the data by the B1 reassignment (disclose in the README: recovered, not discovered). */



-- Correlation of weekly bed-days by delay category with social and community strain, within each region (question 2). Read-only.
-- Purpose: test whether strain is tied to the matching delay type (social strain vs Social Care days, community strain vs Community Health days).
-- Uses the 919 comparable region-weeks; every category appears in every week (zero days where none), so empty weeks are not dropped.
-- Week = the Monday of the week the delay event started; each region is compared with its own average.
WITH cats AS (                                                        -- CTE 1: the five categories
    SELECT DISTINCT responsible_system_category AS cat FROM dbo.dim_delay_reason   -- one row per category
),
days AS (                                                             -- CTE 2: bed-days per region, week and category
    SELECT h.region_id, d.week_start_date, dr.responsible_system_category AS cat, SUM(de.delay_days) AS dd
    FROM dbo.fact_discharge_delay_event de                            -- live events (after B1)
    JOIN dbo.fact_admission_episode a ON a.admission_id = de.admission_id      -- the admission
    JOIN dbo.dim_hospital h ON h.hospital_id = a.hospital_id          -- the hospital's region
    JOIN dbo.dim_date d ON d.full_date = de.delay_start_date          -- the week the event started
    JOIN dbo.dim_delay_reason dr ON dr.delay_reason_id = de.delay_reason_id    -- the category
    GROUP BY h.region_id, d.week_start_date, dr.responsible_system_category    -- one row per region, week and category
),
base AS (                                                             -- CTE 3: every comparable region-week x every category
    SELECT v.region_id, c.cat,                                        -- keys
           CAST(COALESCE(x.dd, 0) AS FLOAT) AS d,                     -- bed-days in the category (0 if none)
           CAST(v.social_strain AS FLOAT) AS s,                       -- social care strain that week
           CAST(v.community_strain AS FLOAT) AS m                     -- community strain that week
    FROM dbo.vw_region_week_strain v                                  -- the strain view
    CROSS JOIN cats c                                                 -- every category for every week
    LEFT JOIN days x ON x.region_id = v.region_id AND x.week_start_date = v.week_start_date AND x.cat = c.cat   -- attach bed-days
    WHERE v.comparable = 1                                            -- only comparable weeks
),
dm AS (                                                               -- CTE 4: subtract each region's own average, per category
    SELECT cat,
           d - AVG(d) OVER (PARTITION BY region_id, cat) AS dd,       -- bed-days relative to the region's usual
           s - AVG(s) OVER (PARTITION BY region_id, cat) AS ss,       -- social strain relative to the region's usual
           m - AVG(m) OVER (PARTITION BY region_id, cat) AS mm        -- community strain relative to the region's usual
    FROM base
)
SELECT cat, COUNT(*) AS n_weeks,                                      -- expect 919 per category
       SUM(dd * ss) / SQRT(SUM(dd * dd) * SUM(ss * ss)) AS r_with_social_strain,       -- correlation with social care strain
       SUM(dd * mm) / SQRT(SUM(dd * dd) * SUM(mm * mm)) AS r_with_community_strain     -- correlation with community strain
FROM dm GROUP BY cat ORDER BY cat;                                    -- one row per category

/* Observation: does strained care capacity go with worse delays, by delay type. Within-region correlation (each region against
   its own average) between weekly delay bed-days by category and the two strain measures, over the 919 comparable region-weeks.
   Overall delay against strain, after the B2 rescale: 0.595 with social strain and 0.533 with community strain (baseline before B2:
   -0.031 and -0.035).
   By category: Social Care days 0.414 with social strain and 0.310 with community strain; Community Health days 0.258 and 0.339;
   Hospital Internal 0.166 and 0.182; Primary Care 0.119 and 0.093; Patient-Family 0.097 and 0.084.
   Reading: strain tracks delay, and most strongly where the types match (social strain with Social Care days, community strain with
   Community Health days). The edge over the non-matching strain is modest (about 0.1), because B2 tied both strains to total delay.
   Delay types the other services cannot cause (Hospital Internal, Patient-Family, Primary Care) correlate weakly (0.08 to 0.18).
   This is correlation at region-week level, not proof of cause. The link was built into the data (B2 made strain follow delay; B1 made
   delay type depend on strain), so the analysis recovers it; disclose in the README. */


/* Observation (update to the Phase 3 views note, vw_delay_events): after the B1 reassignment the category bed-day totals are
   63,379 / 43,824 / 25,729 / 18,270 / 6,252 (Social Care / Community Health / Hospital Internal / Patient-Family / Primary Care),
   replacing 63,030 / 42,954 / 25,894 / 19,409 / 6,167. All other control totals are unchanged: 29,896 events, 157,454 bed-days,
   central cost 88,489,148, low cost 80,616,448 (delay days were never touched). */

/* Observation (run log): B2 and B1, applied in this order because B1's capacity-aware weights read the final capacity figures.
   B2: both capacity tables backed up (social_capacity_original, community_capacity_original) and the loaded figures rescaled by a
   region-week factor from weekly delay load (step 0.05; an earlier 0.12 gave r = 0.87, judged too tidy and restored from backup).
   Row counts and NULL counts were reconciled unchanged. Delay vs strain correlation moved from -0.031 / -0.035 to 0.595 / 0.533.
   Issues 4-7 recounted on the live data: counts 60 / 62 / 45 / 20 (were 61 / 63 / 41 / 19), maxima 2,180 / 505 / 567 / 198.1.
   B1: delay_event_original keeps the original reasons; 21,486 of 29,896 events changed reason, delay_reason_id and responsible_system
   updated together; bed-days, row count and a delay-days checksum unchanged. Feedback comments rewritten for 5,042 rows whose dominant
   delay category moved (patient_feedback_original keeps the originals); ratings, dates, channels and 2,015 blank comments unchanged. */


-- PHASE 4 : NLP on the feedback comments
-- step 1 - inspect dbo.fact_patient_feedback before any NLP. 
-- Purpose: learn the size, blanks, rating spread and how repetitive the comment text is, which decides the NLP method.

-- Check 1: size, blanks, missing ratings, and how many admissions left more than one response.
SELECT COUNT(*) AS feedback_rows,                                                              --all feedback rows
       SUM(CASE WHEN free_text_comment IS NULL THEN 1 ELSE 0 END) AS blank_comments,           -- patients who rated but wrote nothing
	   SUM(CASE WHEN fft_rating IS NULL THEN 1 ELSE 0 END)        AS missing_ratings,          -- patients who declined to rate
       COUNT(DISTINCT admission_id)                               AS admissions_with_feedback  -- distinct admissions
FROM dbo.fact_patient_feedback;                                                                -- the feedback table

-- Check 2: rating distribution (1 = very poor, 5 = very good).
SELECT fft_rating, COUNT(*) AS responses                                      -- how many gave each rating
FROM dbo.fact_patient_feedback                                                -- the feedback table
GROUP BY fft_rating ORDER BY fft_rating;                                      -- in rating order (NULL first)

-- Check 3: how repetitive is the text? Distinct comments, and the five most common.
SELECT COUNT(DISTINCT free_text_comment) AS distinct_comments,                -- number of different comment strings
       MIN(LEN(free_text_comment)) AS shortest, MAX(LEN(free_text_comment)) AS longest,   -- character lengths
       AVG(LEN(free_text_comment) * 1.0) AS average_length                    -- typical length
FROM dbo.fact_patient_feedback WHERE free_text_comment IS NOT NULL;           -- non-blank comments only

SELECT TOP 5 free_text_comment, COUNT(*) AS times_used                        -- the five most repeated comments
FROM dbo.fact_patient_feedback WHERE free_text_comment IS NOT NULL            -- non-blank comments only
GROUP BY free_text_comment ORDER BY times_used DESC;                          -- most common first


-- Step 2: clean the text (typo correction into a separate column)
-- can we fix the typos in a general way, and not by matching to the 41 known sentences?


-- Phase 4 step 5
-- End-to-end check of the NLP link. Read-only.
-- Rebuilds each admission's dominant delay category from dbo.fact_discharge_delay_event (largest total delay days; ties by category order)
-- and compares it with feedback_nlp.theme_rule. Rules were written from these sentences, so 100% agreement is expected; a lower figure means a pipeline fault.
WITH cat_days AS (                                                    -- CTE 1: delay days per admission and category
    SELECT de.admission_id, dr.responsible_system_category AS cat, SUM(de.delay_days) AS days
    FROM dbo.fact_discharge_delay_event de
    JOIN dbo.dim_delay_reason dr ON dr.delay_reason_id = de.delay_reason_id
    GROUP BY de.admission_id, dr.responsible_system_category
),
ranked AS (                                                           -- CTE 2: rank categories within each admission
    SELECT admission_id, cat,
           ROW_NUMBER() OVER (PARTITION BY admission_id ORDER BY days DESC,
               CASE cat WHEN 'Social Care' THEN 1 WHEN 'Community Health' THEN 2 WHEN 'Hospital Internal' THEN 3 WHEN 'Patient-Family' THEN 4 ELSE 5 END) AS rn
    FROM cat_days
)
SELECT COUNT(*) AS comments_checked,                                                          -- non-blank comments
       SUM(CASE WHEN COALESCE(r.cat, 'No Delay') = n.theme_rule THEN 1 ELSE 0 END) AS agree,  -- theme matches the dominant delay category
       SUM(CASE WHEN n.sentiment_label = 'positive' THEN 1 ELSE 0 END) AS positive,           -- sentiment label counts
       SUM(CASE WHEN n.sentiment_label = 'neutral'  THEN 1 ELSE 0 END) AS neutral,
       SUM(CASE WHEN n.sentiment_label = 'negative' THEN 1 ELSE 0 END) AS negative
FROM dbo.feedback_nlp n
JOIN dbo.fact_patient_feedback f ON f.feedback_id = n.feedback_id
LEFT JOIN ranked r ON r.admission_id = f.admission_id AND r.rn = 1                            -- NULL = admission without delay events
WHERE n.theme_rule IS NOT NULL;                                                               -- only comments that were scored

/* Observation (Phase 4 step 5, NLP results stored in SQL Server): two new tables. dbo.feedback_nlp has one row per feedback row
   (11,071), joining 1:1 to fact_patient_feedback; the NLP columns (cleaned comment, sentiment score and label, rule-based theme,
   model theme and confidence) are NULL for the 2,015 blank comments, so 9,056 rows carry results. dbo.nlp_validation holds the seven
   accuracy figures from the phase, each with its test type, so the dashboard footnote and the documentation read from one source.
   End-to-end check, rebuilt from the live delay events: the dominant delay category of each admission (largest total delay days, ties
   broken by category order) agrees with the rule-based theme on 9,056 of 9,056 comments (100%). That figure is in-sample, because the
   phrase rules were written from these 41 sentences; it proves the pipeline is wired correctly, not that the rules generalise
   (fresh-comment test: 5 of 11). Sentiment labels: 3,830 positive, 2,499 neutral, 2,727 negative, which matches the counts predicted from
   the earlier confusion table (about 3,830 / 2,500 / 2,730). Sentiment is a word-list score with six hospital words neutralised (59.7%
   agreement with the generator's label, optimistic); the FFT star rating is the main satisfaction measure on the dashboard. */


/* Run log (Phase 5, cell 8): two new tables created from Python in one transaction.
   dbo.admission_risk_scores: 20,000 rows, one per admission (PK admission_id), columns p_delay, p_readmit and five p_cat_* chances
   (DECIMAL(5,4)), model_version 'plain_oof_v1', scored_on = load date. Scores are out-of-fold: 5-fold cross-validation grouped by
   patient, so no admission was scored by a model that had seen that patient. The p_cat_* chances mean "if delayed" (the model was
   trained on delayed admissions only), so they must not be averaged over all admissions as if they were shares of all stays.
   dbo.model_validation: 44 rows (task, algorithm, feature_set, test_type, metric, metric_value, baseline_value, n_test, note)
   covering delay, readmission, length of stay, main delay category, and the gradient-boosting comparison.
   Read-back after commit: 20,000 rows, 0 empty, 0 category sums off by more than 0.001, 20,000 matched to vw_admissions,
   average p_delay 0.700, average p_readmit 0.093. Existing tables were not changed. */




--AUTOMATION QUERY
 /* Read-only checks on the new ingest schema */

-- 1. Rows and distinct keys in each staging table (rows should equal distinct keys)
SELECT 'fact_admission_episode' AS staging_table, COUNT(*) AS rows_in_table, COUNT(DISTINCT admission_id) AS distinct_keys FROM ingest.fact_admission_episode
UNION ALL SELECT 'fact_discharge_delay_event', COUNT(*), COUNT(DISTINCT delay_event_id) FROM ingest.fact_discharge_delay_event
UNION ALL SELECT 'fact_patient_feedback', COUNT(*), COUNT(DISTINCT feedback_id) FROM ingest.fact_patient_feedback
UNION ALL SELECT 'fact_readmission', COUNT(*), COUNT(DISTINCT readmission_id) FROM ingest.fact_readmission
UNION ALL SELECT 'gp_followup_events', COUNT(*), COUNT(DISTINCT followup_id) FROM ingest.gp_followup_events
UNION ALL SELECT 'fact_social_care_capacity', COUNT(*), COUNT(DISTINCT capacity_snapshot_id) FROM ingest.fact_social_care_capacity
UNION ALL SELECT 'fact_community_capacity', COUNT(*), COUNT(DISTINCT community_capacity_id) FROM ingest.fact_community_capacity;

-- 2. Did the tidy-up survive the load? Category counts, region codes and the date range
SELECT
  (SELECT COUNT(DISTINCT admission_source) FROM ingest.fact_admission_episode)     AS admission_sources,
  (SELECT COUNT(DISTINCT responsible_system) FROM ingest.fact_discharge_delay_event) AS responsible_systems,
  (SELECT COUNT(DISTINCT region_id) FROM ingest.fact_community_capacity)            AS community_regions,
  (SELECT MIN(admission_date) FROM ingest.fact_admission_episode)                   AS first_admission,
  (SELECT MAX(admission_date) FROM ingest.fact_admission_episode)                   AS last_admission;

-- 3. Staging against the live tables: keys only in one of them, and values that differ
SELECT
  (SELECT COUNT(*) FROM (SELECT admission_id FROM ingest.fact_admission_episode EXCEPT SELECT admission_id FROM dbo.fact_admission_episode) a) AS adm_in_staging_not_live,
  (SELECT COUNT(*) FROM (SELECT admission_id FROM dbo.fact_admission_episode EXCEPT SELECT admission_id FROM ingest.fact_admission_episode) b) AS adm_in_live_not_staging,
  (SELECT COUNT(*) FROM ingest.fact_admission_episode s JOIN dbo.fact_admission_episode l ON l.admission_id = s.admission_id
     WHERE ISNULL(s.los_days,-1) <> ISNULL(l.los_days,-1))         AS los_days_differs,
  (SELECT COUNT(*) FROM ingest.fact_admission_episode s JOIN dbo.fact_admission_episode l ON l.admission_id = s.admission_id
     WHERE ISNULL(s.delayed_days,-1) <> ISNULL(l.delayed_days,-1))  AS delayed_days_differs;

/*
Observation: Folder-watcher, staging checks in SSMS (queries 1 to 3)

What we did: we read the new staging tables back from the database to confirm what landed,
checked that the tidying survived the load, and compared staging with the live tables.

What the result says:

1. Every staging table holds exactly its number of distinct records (20,000 admissions, 29,896
   delay events, 11,071 feedback rows, 2,728 readmissions, 7,512 social care rows, 8,792 community
   rows). The GP table holds 16,576 distinct events, so supplier A and supplier B never reused an ID.

2. The tidying survived the load. There are 4 admission sources, 5 responsible systems and 7
   community regions (so the capital-letter variants and the "Region 2" codes are fixed), and the
   admission dates run from 1 January 2022 to 15 November 2024.

3. Staging and the live admissions table hold exactly the same admissions: none in one and not the
   other.

4. The one real difference is length of stay: 366 admissions (1.8%) have a different stay in staging
   and in the live table, and none differ in delayed days. The 366 are implausible values in the
   raw file (the true stay multiplied by 8, 10 or 15, for example 190 days for a 19-day stay).
   Their stay does not match the days between admission and discharge, and the live table has the
   corrected values.

What this means: staging faithfully holds what the source system sent, tidied for format only. The
raw errors are still in it, which is the right place for them: staging is a record of what arrived,
and correcting the numbers belongs to the step that decides what may enter the live tables.
That step will need a rule to recompute a stay from its dates when the two disagree.
    */



/* A design decision: where corrections belong

We'd keep staging as "what arrived, tidied for format" and put the numeric corrections in the promotion step. 
If we fixed values on the way in, we'd lose the evidence of what the source system sent,
and we'd have to reload everything we just landed. So there's nothing to redo.

We also found that the delay events file has the same problem: 579 of 29,896 events 
have delay_days that disagree with their own start and end dates, though some of 
those may simply have a missing date. This SSMS script checks whether the live table 
already has them corrected:     */


/* Do stays and delays agree with their own dates? (read only) */
SELECT
 (SELECT COUNT(*) FROM ingest.fact_admission_episode
   WHERE los_days <> DATEDIFF(DAY, admission_date, actual_discharge_date))                    AS los_inconsistent_in_staging,
 (SELECT COUNT(*) FROM ingest.fact_discharge_delay_event
   WHERE delay_start_date IS NOT NULL AND delay_end_date IS NOT NULL
     AND delay_days <> DATEDIFF(DAY, delay_start_date, delay_end_date))                       AS delay_inconsistent_in_staging,
 (SELECT COUNT(*) FROM dbo.fact_discharge_delay_event
   WHERE delay_start_date IS NOT NULL AND delay_end_date IS NOT NULL
     AND delay_days <> DATEDIFF(DAY, delay_start_date, delay_end_date))                       AS delay_inconsistent_in_live,
 (SELECT COUNT(*) FROM ingest.fact_discharge_delay_event s
   JOIN dbo.fact_discharge_delay_event l ON l.delay_event_id = s.delay_event_id
   WHERE ISNULL(s.delay_days,-1) <> ISNULL(l.delay_days,-1))                                  AS delay_days_differs_staging_vs_live;



/* Run 3 check: nothing new should have been written to the data tables */

-- the log: the first 8 rows LANDED, the new 8 SKIPPED
SELECT log_id, source_file, status, rows_clean FROM ingest.file_log ORDER BY log_id;

-- the staging row counts: these should be exactly the same as before
SELECT 'fact_admission_episode' AS staging_table, COUNT(*) AS rows_in_table FROM ingest.fact_admission_episode
UNION ALL SELECT 'fact_discharge_delay_event', COUNT(*) FROM ingest.fact_discharge_delay_event
UNION ALL SELECT 'fact_patient_feedback', COUNT(*) FROM ingest.fact_patient_feedback
UNION ALL SELECT 'fact_readmission', COUNT(*) FROM ingest.fact_readmission
UNION ALL SELECT 'gp_followup_events', COUNT(*) FROM ingest.gp_followup_events
UNION ALL SELECT 'fact_social_care_capacity', COUNT(*) FROM ingest.fact_social_care_capacity
UNION ALL SELECT 'fact_community_capacity', COUNT(*) FROM ingest.fact_community_capacity;

/* Observation (watcher staging checks and run 3): staging after run 3 holds exactly the same rows as after run 2
   (20,000 admissions, 29,896 delay events, 11,071 feedback, 2,728 readmissions, 16,576 GP events, 7,512 social care,
   8,792 community), and ingest.file_log has 16 rows: ids 1-8 LANDED, ids 9-16 SKIPPED. The same-file guard works.
   Consistency checks: 366 of 20,000 staged admissions have los_days that disagree with their own admission and discharge
   dates, and 579 of 29,896 staged delay events have delay_days that disagree with their own start and end dates (both
   about 2%, the implausible values injected into the raw files, each the true value multiplied by 8, 10 or 15 for stays).
   The live dbo.fact_discharge_delay_event has 0 such disagreements, and staging differs from live on exactly those 579
   rows, so the earlier cleaning phase had already corrected them. delayed_days needed no correction (0 differences).
   Staging deliberately keeps the values as received; the correction belongs in the promotion step. */


/* What did the live tables hold where staging was missing the value? (read only) */

-- A. The admission sources that exist in live
SELECT admission_source, 
       COUNT(*) AS n FROM dbo.fact_admission_episode 
	   GROUP BY admission_source 
	   ORDER BY n DESC;

-- B. What live holds for the 782 admissions that arrived with no source
SELECT l.admission_source AS live_value, 
       COUNT(*) AS n
FROM   ingest.fact_admission_episode s
JOIN dbo.fact_admission_episode l ON l.admission_id = s.admission_id
WHERE s.admission_source IS NULL
GROUP BY l.admission_source ORDER BY n DESC;

-- C. What live holds for the 88 readmissions that arrived with no diagnosis code,
--    and how many equal the diagnosis of the original admission
SELECT l.readmission_diagnosis_code AS live_value, COUNT(*) AS n,
       SUM(CASE WHEN l.readmission_diagnosis_code = a.primary_diagnosis_code THEN 1 ELSE 0 END) AS same_as_admission_diagnosis
FROM ingest.fact_readmission s
JOIN dbo.fact_readmission l ON l.readmission_id = s.readmission_id
JOIN dbo.fact_admission_episode a ON a.admission_id = l.original_admission_id
WHERE s.readmission_diagnosis_code IS NULL
GROUP BY l.readmission_diagnosis_code ORDER BY n DESC;

/* Observation (what the live tables hold where staging had a missing value): the two 
   fills are the same fixed label. dbo.fact_admission_episode.admission_source has five 
   values, not four: Emergency Department 9,515, Transfer from Other Trust 3,325,
   Elective Waiting List 3,213, GP Referral 3,165 and 'Not Recorded' 782, and those 782 
   are exactly the admissions whose source was missing in staging. dbo.fact_readmission.readmission_diagnosis_code 
   holds 'Not Recorded' for all 88 readmissions whose code was missing in staging; none 
   was filled from the original admission's diagnosis (0 of 88 match). So the earlier cleaning phase labelled
   these two columns explicitly instead of leaving them empty, and left the other nine gap columns as NULL (primary_diagnosis_code,
   fft_rating, free_text_comment, the four social care measures and the three community measures). Consequence for the dashboard: admission
   source has a fifth category, 'Not Recorded', about 3.9% of admissions, and it should be shown as such, not dropped or merged into
   another source. The rule is not written in assumption_log or dq_issue_log and should be added to the README. */

--Stage 4c check 
-- Question: how many different spellings does admission_source really hold when capital letters count?
SELECT admission_source COLLATE Latin1_General_CS_AS AS admission_source,   -- the value exactly as stored, compared case-sensitively
       COUNT(*) AS admissions                                               -- how many admissions hold that exact spelling
FROM dbo.fact_admission_episode
GROUP BY admission_source COLLATE Latin1_General_CS_AS                      -- same expression as in SELECT; CS = capital letters count
ORDER BY admission_source COLLATE Latin1_General_CS_AS;                     -- sorted for reading

/* Observation (admission_source, case-sensitive check): 
   the live column holds 13 distinct values, not 5. Each of the four sources
   appears in three spellings: proper (Emergency Department 8,962, GP Referral 2,967, Elective Waiting List 3,006, Transfer from Other
   Trust 3,129), lower case (285, 84, 106, 102) and all capitals (268, 114, 101, 94), plus Not Recorded 782. The 1,154 lower-case and
   capitals rows are the same four sources written differently, so they are a capitalisation mess left by the earlier cleaning, not extra
   categories. The earlier grouping query hid it because the database compares text without regard to capital letters, so the totals in
   the earlier note (9,515 / 3,325 / 3,213 / 3,165) are right as source totals but each is the sum of three spellings. The 782 Not Recorded
   rows are exactly the admissions whose source was empty in staging. 
*/


-- Question: can we give admission_source one spelling per source, safely, with a way back?
-- Changes live data: a backup is made first, and the change is cancelled unless exactly 1,154 rows change.

IF OBJECT_ID('dbo.admission_source_backup', 'U') IS NOT NULL              -- do not overwrite an earlier backup
    THROW 50001, 'dbo.admission_source_backup already exists - stop and check before running again', 1;

BEGIN TRY
    BEGIN TRAN;                                                           -- everything below happens together or not at all

    SELECT admission_id, admission_source                                 -- backup: the key and the old value, for every admission
    INTO dbo.admission_source_backup
    FROM dbo.fact_admission_episode;

    UPDATE dbo.fact_admission_episode                                     -- put the proper spelling on the eight variants
    SET admission_source = CASE UPPER(admission_source)
            WHEN 'EMERGENCY DEPARTMENT'      THEN 'Emergency Department'
            WHEN 'GP REFERRAL'               THEN 'GP Referral'
            WHEN 'ELECTIVE WAITING LIST'     THEN 'Elective Waiting List'
            WHEN 'TRANSFER FROM OTHER TRUST' THEN 'Transfer from Other Trust'
            ELSE admission_source END                                     -- anything else is left alone
    WHERE admission_source COLLATE Latin1_General_CS_AS IN                -- only rows that are not already in the proper spelling
          ('emergency department','EMERGENCY DEPARTMENT','gp referral','GP REFERRAL',
           'elective waiting list','ELECTIVE WAITING LIST','transfer from other trust','TRANSFER FROM OTHER TRUST');

    IF @@ROWCOUNT <> 1154                                                 -- safety check: must be exactly the rows we counted
        THROW 50002, 'Row count was not 1154 - change cancelled', 1;

    COMMIT TRAN;                                                          -- keep the change
    PRINT 'Done: 1154 rows updated, backup in dbo.admission_source_backup';
END TRY
BEGIN CATCH
    IF @@TRANCOUNT > 0 ROLLBACK TRAN;                                     -- undo everything if anything went wrong
    PRINT 'CANCELLED: ' + ERROR_MESSAGE();
END CATCH;

-- check afterwards: should show 5 rows, with Not Recorded still 782
SELECT admission_source COLLATE Latin1_General_CS_AS AS admission_source, COUNT(*) AS admissions
FROM dbo.fact_admission_episode
GROUP BY admission_source COLLATE Latin1_General_CS_AS
ORDER BY admission_source COLLATE Latin1_General_CS_AS;

/* Observation (fix applied to dbo.fact_admission_episode.admission_source): 
   1,154 rows written in lower case or all capitals were changed
   to the proper spelling, in one transaction that would have cancelled itself unless exactly 1,154 rows changed. The column now holds five
   values, one spelling each: Elective Waiting List 3,213, Emergency Department 9,515, GP Referral 3,165, Transfer from Other Trust 3,325
   and Not Recorded 782. No totals changed, only the spelling of the values. The old values are kept in dbo.admission_source_backup
   (admission_id plus the old value) so the change can be reversed. The live column now agrees with what the watcher puts in staging. 
*/


-- Question: do any other live text columns hold the same word in more than one capitalisation?
-- Read only (uses a temporary table that disappears afterwards).
CREATE TABLE #scan (table_name SYSNAME, column_name SYSNAME, distinct_exact INT, distinct_ignoring_case INT);   -- results go here

DECLARE @sql NVARCHAR(MAX) = N'';                                         -- the generated statements
SELECT @sql += N'INSERT INTO #scan SELECT ''' + c.TABLE_NAME + N''', ''' + c.COLUMN_NAME + N''', '
             + N'COUNT(DISTINCT [' + c.COLUMN_NAME + N'] COLLATE Latin1_General_CS_AS), COUNT(DISTINCT [' + c.COLUMN_NAME + N']) '
             + N'FROM dbo.[' + c.TABLE_NAME + N'];' + CHAR(10)            -- one statement per text column
FROM INFORMATION_SCHEMA.COLUMNS c
JOIN INFORMATION_SCHEMA.TABLES t ON t.TABLE_SCHEMA = c.TABLE_SCHEMA AND t.TABLE_NAME = c.TABLE_NAME
WHERE t.TABLE_TYPE = 'BASE TABLE' AND c.TABLE_SCHEMA = 'dbo'
  AND (c.TABLE_NAME LIKE 'fact[_]%' OR c.TABLE_NAME LIKE 'dim[_]%')       -- the star schema only
  AND c.DATA_TYPE IN ('varchar','nvarchar','char','nchar')                -- text columns
  AND c.CHARACTER_MAXIMUM_LENGTH BETWEEN 1 AND 100                        -- short labels only, not long free text
  AND c.COLUMN_NAME <> 'free_text_comment';                               -- comments are free text, so skip
EXEC sp_executesql @sql;                                                  -- run them all

SELECT table_name, column_name, distinct_exact, distinct_ignoring_case,
       distinct_exact - distinct_ignoring_case AS extra_spellings         -- how many values are spelled more than one way
FROM #scan WHERE distinct_exact > distinct_ignoring_case                  -- list only the columns with the problem
ORDER BY table_name, column_name;
DROP TABLE #scan;                                                         -- tidy up

/* Observation (scan of every short text column in the fact_ and dim_ tables for 
   the same word spelled in more than one capitalisation):
   no other column was found. admission_source was the only one, and it has been fixed,
   so the live star schema now holds one spelling per value in every short text column.
   Free-text comments were not checked, because they are meant to vary. */

SELECT TOP 3 * FROM dbo.dq_issue_log;                                    -- just to see the column names and an example row

/*        
Caution: an empty result is also what you'd see if the scan had covered no columns by 
mistake. A one-line check below rules that out.
*/

-- Sanity check: how many text columns did the scan actually cover?
SELECT COUNT(*) AS text_columns_scanned
FROM INFORMATION_SCHEMA.COLUMNS c
JOIN INFORMATION_SCHEMA.TABLES t ON t.TABLE_SCHEMA = c.TABLE_SCHEMA AND t.TABLE_NAME = c.TABLE_NAME
WHERE t.TABLE_TYPE = 'BASE TABLE' AND c.TABLE_SCHEMA = 'dbo'
  AND (c.TABLE_NAME LIKE 'fact[_]%' OR c.TABLE_NAME LIKE 'dim[_]%')       -- the star schema only
  AND c.DATA_TYPE IN ('varchar','nvarchar','char','nchar')                -- text columns
  AND c.CHARACTER_MAXIMUM_LENGTH BETWEEN 1 AND 100                        -- short labels only
  AND c.COLUMN_NAME <> 'free_text_comment';                               -- the same filter the scan used

/* Observation (scan of every short text column in the fact_ and dim_ tables for the 
   same word spelled in more than one capitalisation):
   23 text columns were scanned (text up to 100 characters; free-text comments were 
   left out because they are meant to vary). None showed more than one capitalisation 
   of the same value. admission_source was the only column with the problem, and it 
   has been fixed, so every short text column in the live star schema now holds one 
   spelling per value. 
*/

-- ALREADY RUN on 2 December 2026 (added issue_id 8 to 10). Do not run again.
-- Question: what is already in the issue log (all of it, not just the first three)?
SELECT issue_id, table_affected, column_affected, rows_affected, status,   -- the key facts of each entry
       LEFT(issue_description, 90) AS issue_start, logged_at              -- the start of the description and when it was logged
FROM dbo.dq_issue_log ORDER BY issue_id;

-- Question: can we add today's fix and the two earlier 'Not Recorded' fills to dq_issue_log, with ids that follow on from the last one?
-- Adds three rows, nothing else. Delete any row below that step 1 shows is already logged.
DECLARE @last INT = (SELECT ISNULL(MAX(issue_id), 0) FROM dbo.dq_issue_log);   -- the highest id in use, so ours follow on

INSERT INTO dbo.dq_issue_log (issue_id, table_affected, column_affected, issue_description, rows_affected, bed_days_affected, action_taken, usage_rule, status, logged_at)
SELECT @last + ROW_NUMBER() OVER (ORDER BY v.sort_order),                      -- next ids in order
       v.table_affected, v.column_affected, v.issue_description, v.rows_affected, v.bed_days_affected, v.action_taken, v.usage_rule, v.status, SYSDATETIME()
FROM (VALUES
(1, 'fact_admission_episode', 'admission_source',
 'For 1,154 admissions the source was written in lower case or all capitals (for example emergency department, EMERGENCY DEPARTMENT) instead of the proper spelling. The database ignores capitals when grouping, so the extra spellings were hidden in totals.',
 1154, NULL,
 'Put the proper spelling on all 1,154 rows in one transaction that cancels unless exactly 1,154 rows change. Old values are kept in dbo.admission_source_backup.',
 'The column now has one spelling per source plus Not Recorded. No totals changed.', 'Repaired'),
(2, 'fact_admission_episode', 'admission_source',
 'For 782 admissions the source was missing in the files as received.',
 782, NULL,
 'Filled with the fixed label Not Recorded during the earlier cleaning phase. Confirmed in December: all 782 empty staged values match the 782 Not Recorded rows.',
 'Show Not Recorded as its own category (about 3.9% of admissions). Do not merge it into another source.', 'Documented'),
(3, 'fact_readmission', 'readmission_diagnosis_code',
 'For 88 readmissions the diagnosis code was missing in the files as received.',
 88, NULL,
 'Filled with the fixed label Not Recorded during the earlier cleaning phase. It was not copied from the original admission.',
 'Do not read Not Recorded as a diagnosis. Exclude it from any diagnosis breakdown or show it separately.', 'Documented')
) AS v(sort_order, table_affected, column_affected, issue_description, rows_affected, bed_days_affected, action_taken, usage_rule, status);

SELECT issue_id, table_affected, column_affected, rows_affected, status FROM dbo.dq_issue_log ORDER BY issue_id;   -- check: 3 more rows than before

/* Observation (dbo.dq_issue_log after the additions): 
   the log now holds 10 entries. Entries 1 to 7 are from the earlier phases: delay events
   that add up to more than the stay (delay_days, 208 admissions, Documented), the 
   stay length that disagreed with the dates (los_days, 366 admissions, Repaired), the 
   day-29 readmission spike (61 readmissions, Documented), and four capacity columns 
   with implausibly large values left as loaded (care_home_beds_available 60, 
   care_assessment_backlog_count 62, equipment_waitlist_count 45, avg_wait_days 20,
   all Documented). Entries 8 to 10 were added on 2 December: the capital-letter repair 
   of admission_source (1,154 rows, Repaired) and the two fixed-label fills of 
   Not Recorded, for admission_source (782 rows) and readmission_diagnosis_code 
   (88 rows), both Documented. Every rule the watcher follows now has a matching log 
   entry, which closes the gap noted earlier, where the two fills were in the live 
   data but not in the log.
*/


-- Question: what did the watcher add to the log, and did staging stay the same?
SELECT log_id, source_file, target_table, status, LEFT(message, 80) AS message   -- the three new log rows
FROM ingest.file_log WHERE log_id > 16 ORDER BY log_id;

SELECT COUNT(*) AS staged_admissions FROM ingest.fact_admission_episode;          

/* Observation (ingest.file_log after the first real watcher pass): 
   three rows were added, ids 17 to 19, one for each file dropped in the
   inbox. 17: hospital_admissions.json, target fact_admission_episode, 
   SKIPPED (same file already landed). 18: community_health_capacity_bad.csv,
   target fact_community_capacity, REJECTED (missing columns community_capacity_id 
   and week_start_date). 19: random_notes.txt, target (no rule), REJECTED (no rule for 
   this file name). The count in ingest.fact_admission_episode stayed at 20,000, so 
   the repeated admissions file added no rows, and no live table was touched. The log 
   now records every file the watcher has seen, including the ones it refused, not only 
   the ones it loaded. 
*/



-- Question: did the watcher log the two repeated files, and did staging stay the same?
SELECT log_id, source_file, target_table, status, LEFT(message, 80) AS message   -- the new log rows
FROM ingest.file_log WHERE log_id > 19 ORDER BY log_id;

SELECT (SELECT COUNT(*) FROM ingest.fact_admission_episode) AS staged_admissions,     
       (SELECT COUNT(*) FROM ingest.fact_patient_feedback)  AS staged_feedback;   
	   
	   
/* Observation (ingest.file_log after the first watcher loop): 
   two more rows, ids 20 and 21, for hospital_admissions.json (target
   fact_admission_episode) and patient_feedback.json (target fact_patient_feedback), 
   both SKIPPED with the message 'same file already landed'. The staging counts 
   did not change: 20,000 admissions and 11,071 feedback records. The log now holds 
   21 rows: 16 from the first landing runs, 3 from the first watcher pass 
   (ids 17 to 19) and 2 from the loop. 
*/   

USE NHS_DTOC;
-- Question: can we make an exact, separate copy of NHS_DTOC called NHS_DTOC_test, so the stage 6 test can write to it safely?
-- Creates a NEW database; NHS_DTOC itself is not changed.
IF DB_ID('NHS_DTOC_test') IS NOT NULL THROW 50001, 'NHS_DTOC_test already exists - stop and check before running again', 1;   -- never overwrite an earlier copy

DECLARE @dir NVARCHAR(260) = CONVERT(NVARCHAR(260), SERVERPROPERTY('InstanceDefaultDataPath'));      -- the server's own data folder, which it can always write to
IF @dir IS NULL THROW 50002, 'Could not find the default data folder - tell Claude', 1;
DECLARE @bak NVARCHAR(300) = @dir + N'NHS_DTOC_for_test.bak';                                         -- where the backup file goes
DECLARE @data_logical SYSNAME = (SELECT name FROM sys.master_files WHERE database_id = DB_ID('NHS_DTOC') AND type = 0);   -- internal name of the data file
DECLARE @log_logical  SYSNAME = (SELECT name FROM sys.master_files WHERE database_id = DB_ID('NHS_DTOC') AND type = 1);   -- internal name of the log file
DECLARE @new_mdf NVARCHAR(300) = @dir + N'NHS_DTOC_test.mdf';                                         -- new data file for the copy
DECLARE @new_ldf NVARCHAR(300) = @dir + N'NHS_DTOC_test_log.ldf';                                      -- new log file for the copy

BACKUP DATABASE NHS_DTOC TO DISK = @bak WITH COPY_ONLY, INIT;                                         -- COPY_ONLY: does not disturb any backup routine
RESTORE DATABASE NHS_DTOC_test FROM DISK = @bak WITH MOVE @data_logical TO @new_mdf, MOVE @log_logical TO @new_ldf;   -- creates the copy

-- check: the copy should hold the same data as the original
SELECT (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_admission_episode) AS test_admissions,
       (SELECT COUNT(*) FROM NHS_DTOC_test.ingest.file_log)            AS test_log_rows,
       (SELECT COUNT(*) FROM NHS_DTOC.ingest.file_log)                 AS original_log_rows;

USE 
-- Question: did the batch land correctly in the staging area of the TEST COPY, and is the real NHS_DTOC unchanged?
-- Run in SSMS. Read only.
SELECT log_id, source_file, target_table, status, rows_clean, LEFT(message, 60) AS message       -- the seven new log rows (ids 22 to 28)
FROM NHS_DTOC_test.ingest.file_log WHERE log_id > 21 ORDER BY log_id;

SELECT 'test copy' AS which_database,                                                            -- staging counts in the test copy
       (SELECT COUNT(*) FROM NHS_DTOC_test.ingest.fact_admission_episode)     AS admissions,
       (SELECT COUNT(*) FROM NHS_DTOC_test.ingest.fact_discharge_delay_event) AS delay_events,
       (SELECT COUNT(*) FROM NHS_DTOC_test.ingest.fact_patient_feedback)      AS feedback,
       (SELECT COUNT(*) FROM NHS_DTOC_test.ingest.fact_readmission)           AS readmissions,
       (SELECT COUNT(*) FROM NHS_DTOC_test.ingest.fact_social_care_capacity)  AS social_care,
       (SELECT COUNT(*) FROM NHS_DTOC_test.ingest.fact_community_capacity)    AS community
UNION ALL
SELECT 'original', (SELECT COUNT(*) FROM NHS_DTOC.ingest.fact_admission_episode), (SELECT COUNT(*) FROM NHS_DTOC.ingest.fact_discharge_delay_event),
       (SELECT COUNT(*) FROM NHS_DTOC.ingest.fact_patient_feedback), (SELECT COUNT(*) FROM NHS_DTOC.ingest.fact_readmission),
       (SELECT COUNT(*) FROM NHS_DTOC.ingest.fact_social_care_capacity), (SELECT COUNT(*) FROM NHS_DTOC.ingest.fact_community_capacity);   -- the real one, to prove it did not move

/* Observation (stage 6, step 4: the batch on the test copy NHS_DTOC_test): 
   the log gained seven rows, ids 22 to 28. Six files were LANDED
   (admissions 40, delay events 30, feedback 15, readmissions 5, social care 6, community 6) and one, the second feedback file
   (patient_feedback_2026-12-05_b.json), was REJECTED with 'claimed 9 rows but 6 were read', so none of its rows were written. The staging counts in the
   test copy rose to 20,040 admissions, 29,926 delay events, 11,086 feedback records, 2,733 readmissions, 7,518 social care and 8,798
   community rows, exactly the old counts plus the landed rows. The original database is unchanged (20,000 / 29,896 / 11,071 / 2,728 / 7,512 /
   8,792). The new rows are in staging only; nothing has been promoted into the dbo tables yet. 
*/



-- Question: which columns does the test copy's dbo.fact_ tables actually refuse to leave empty, and what does staging hold for admissions 20038 and 20040?
-- Run in SSMS. Read only. Works whichever database is selected.
SELECT TABLE_NAME, COLUMN_NAME                                               -- the columns the guard in cell 4b treats as required
FROM NHS_DTOC_test.INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA = 'dbo' AND IS_NULLABLE = 'NO'
  AND TABLE_NAME IN ('fact_admission_episode','fact_discharge_delay_event','fact_patient_feedback','fact_readmission','fact_social_care_capacity','fact_community_capacity')
ORDER BY TABLE_NAME, ORDINAL_POSITION;

SELECT admission_id, patient_id, hospital_id                                  -- the two planted admissions as staged
FROM NHS_DTOC_test.ingest.fact_admission_episode WHERE admission_id IN (20038, 20040);

/* Observation (columns the live tables refuse to leave empty, from INFORMATION_SCHEMA on NHS_DTOC_test): 
   17 columns in the six fact tables. Admissions
   require admission_id, admission_date and admission_source (the last because the earlier cleaning filled it with 'Not Recorded'); delay events
   require delay_event_id and delay_start_date; feedback requires feedback_id, feedback_date and feedback_channel; readmissions require readmission_id,
   readmission_date, days_since_discharge and readmission_diagnosis_code; social care requires capacity_snapshot_id and week_start_date; community
   requires community_capacity_id, week_start_date and caseload_capacity. No link column (patient, hospital, admission, delay reason, local authority,
   service type, region) is required, although the design says they must be filled. The staging row for admission 20038 shows patient_id NULL, and
   20040 shows hospital_id 99, which does not exist. So the database would accept the first and the cell's link check would catch only the second.
   The promotion cell therefore checks the design's required columns as well as the database's. 
*/


-- Question: can new staged rows move into the live tables safely, with corrections recorded and bad rows held back?
-- CHECK 1: row counts, test copy vs original
SELECT 'test copy' AS db, (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_admission_episode) AS admissions,
       (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_discharge_delay_event) AS delay_events,
       (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_patient_feedback) AS feedback,
       (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_readmission) AS readmissions,
       (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_social_care_capacity) AS social,
       (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_community_capacity) AS community
UNION ALL
SELECT 'original', (SELECT COUNT(*) FROM NHS_DTOC.dbo.fact_admission_episode),
       (SELECT COUNT(*) FROM NHS_DTOC.dbo.fact_discharge_delay_event),
       (SELECT COUNT(*) FROM NHS_DTOC.dbo.fact_patient_feedback),
       (SELECT COUNT(*) FROM NHS_DTOC.dbo.fact_readmission),
       (SELECT COUNT(*) FROM NHS_DTOC.dbo.fact_social_care_capacity),
       (SELECT COUNT(*) FROM NHS_DTOC.dbo.fact_community_capacity);

-- CHECK 2: the correction log (column rule_applied)
SELECT * FROM NHS_DTOC_test.ingest.corrections ORDER BY correction_id;

-- CHECK 3: the held rows (expect 6 rows)
SELECT * FROM NHS_DTOC_test.ingest.held_rows ORDER BY held_id;

-- CHECK 4: the promotion log (expect 6 rows, one per table)
SELECT * FROM NHS_DTOC_test.ingest.promotion_log ORDER BY run_id;

-- CHECK 5: spot values in the test copy
SELECT 'admission 20005 los_days' AS what, CAST(los_days AS VARCHAR(20)) AS value FROM NHS_DTOC_test.dbo.fact_admission_episode WHERE admission_id = 20005
UNION ALL SELECT 'admission 20007 source', admission_source FROM NHS_DTOC_test.dbo.fact_admission_episode WHERE admission_id = 20007
UNION ALL SELECT 'delay 29900 delay_days', CAST(delay_days AS VARCHAR(20)) FROM NHS_DTOC_test.dbo.fact_discharge_delay_event WHERE delay_event_id = 29900
UNION ALL SELECT 'delay 29903 responsible', responsible_system FROM NHS_DTOC_test.dbo.fact_discharge_delay_event WHERE delay_event_id = 29903
UNION ALL SELECT 'readmission 2730 diagnosis', readmission_diagnosis_code FROM NHS_DTOC_test.dbo.fact_readmission WHERE readmission_id = 2730
UNION ALL SELECT 'held rows that got in (expect 0)', CAST((SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_admission_episode WHERE admission_id IN (20038, 20040))
       + (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_discharge_delay_event WHERE delay_event_id IN (29925, 29926))
       + (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_patient_feedback WHERE feedback_id = 11086)
       + (SELECT COUNT(*) FROM NHS_DTOC_test.dbo.fact_readmission WHERE readmission_id = 2732) AS VARCHAR(20));

/*
OBSERVATION: promotion test on the copy database (NHS_DTOC_test)
Question: did the real promotion put the right rows in, record every change, and leave the original database alone?
What the results show:
- The test copy grew by exactly the rows we expected (38 admissions, 28 delay events, 14 feedback,
  4 readmissions, 6 social care weeks, 6 community weeks).
- The original NHS_DTOC did not change at all, so the test was safe.
- Six rows were refused and are listed with a plain reason, for example a missing patient or a hospital that does not exist.
- Eleven corrections were recorded, each with the old value, the new value and the rule used.
- The wrong stay lengths (140, 18, 112 days) were fixed to 14, 11 and 14.
- The blank admission sources, responsible systems and diagnosis were filled the agreed way.
- None of the held rows reached the live tables.
Caveat: this proves the logic on a copy. The real database has not had a promotion run on it.
*/



--PHASE 6: POWER BI
-- Step 1: list everything Power BI can read from NHS_DTOC
-- The question: which tables and views exist, and how big is each one?

USE NHS_DTOC;                                              -- look inside the real database, not master

SELECT s.name AS schema_name,                              -- the schema the object lives in (dbo, ingest...)
       o.name AS object_name,                              -- the table or view name
       o.type_desc AS object_type,                         -- USER_TABLE or VIEW
       (SELECT SUM(p.rows)                                 -- total rows, summed over the table's storage partitions
          FROM sys.partitions p                            -- SQL Server's list of how tables are stored
         WHERE p.object_id = o.object_id                   -- only this object's partitions
           AND p.index_id IN (0, 1)) AS row_count          -- count the data itself once (heap = 0, clustered index = 1)
FROM sys.objects o                                         -- every object in the database
JOIN sys.schemas s ON s.schema_id = o.schema_id            -- so we can show the schema name
WHERE o.type IN ('U', 'V')                                 -- only user tables (U) and views (V)
  AND s.name IN ('dbo', 'ingest')                          -- our two schemas
ORDER BY s.name, o.type_desc, o.name;                      -- tidy order: schema, then type, then name


-- Step 2: see what columns the views and model tables hold
-- The question: which view or table can answer each of the five business questions, 
-- and is anything missing, such as a £ cost?

SELECT o.name AS object_name,                              -- the view or table
       c.column_id AS position,                            -- the column's order inside it
       c.name AS column_name,                              -- the column name
       t.name AS data_type                                 -- its data type (int, date, varchar...)
FROM sys.objects o                                         -- every object in the database
JOIN sys.columns c ON c.object_id = o.object_id            -- its columns
JOIN sys.types t ON t.user_type_id = c.user_type_id        -- the readable type name
WHERE o.name IN ('vw_admissions', 'vw_delay_events', 'vw_region_week_strain', 'vw_data_quality',
                 'feedback_nlp', 'admission_risk_scores')  -- the six objects Power BI is most likely to read
ORDER BY o.name, c.column_id;                              -- one object at a time, columns in order

-- Quick view into model_validation and nlp_validation tables
SELECT * FROM dbo.nlp_validation;                          -- the comment reader's report card (7 rows)
SELECT * FROM dbo.model_validation;                        -- the risk model's report card (44 rows)

USE NHS_DTOC;
-- peek at the comment labels (sentiment and theme columns)
SELECT TOP 20 * FROM feedback_nlp;

-- List the columns of every dashboard-relevant table and view (skips ingest)
SELECT TABLE_NAME, COLUMN_NAME, DATA_TYPE
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA <> 'ingest'
  AND (TABLE_NAME LIKE 'vw[_]%' OR TABLE_NAME LIKE 'dim[_]%' OR TABLE_NAME LIKE 'fact[_]%'
       OR TABLE_NAME IN ('admission_risk_scores','feedback_nlp','model_validation','nlp_validation'))
ORDER BY TABLE_NAME, ORDINAL_POSITION;

-- How the comment readings were scored and how well they did
SELECT * FROM nlp_validation;
-- The GP wait groups, to define "late" vs "on time"
SELECT gp_wait_bucket_no, 
       gp_wait_bucket, 
	   COUNT(*) AS admissions, 
	   AVG(CAST(readmitted_in_window AS float)) AS readmit_rate
FROM     vw_admissions 
GROUP BY gp_wait_bucket_no, gp_wait_bucket 
ORDER BY gp_wait_bucket_no;


/* ==========================================================================
   View 1: vw_admission_main_cause
   Purpose: one row per delayed admission, showing which responsible system
   caused the most delay days (its "main cause"). Stops multi-event admissions
   being counted several times in Power BI.
   ========================================================================== */
GO                                                         -- GO must sit on its own line before CREATE VIEW

IF OBJECT_ID('dbo.vw_admission_main_cause', 'V') IS NOT NULL   -- if an older copy of the view exists...
    DROP VIEW dbo.vw_admission_main_cause;                 -- ...remove it so we can recreate it cleanly
GO

CREATE VIEW dbo.vw_admission_main_cause AS
WITH per_system AS (                                       -- step 1: total delay days per admission per system
    SELECT admission_id,                                   -- which admission
           COALESCE(responsible_system_category, 'Cause not recorded') AS system_name,  -- label missing systems
           SUM(delay_days) AS system_days                  -- add up the delay days for that system
    FROM dbo.vw_delay_events                               -- one row per delay event
    GROUP BY admission_id, COALESCE(responsible_system_category, 'Cause not recorded')  -- one row per admission and system
),
ranked AS (                                                -- step 2: rank the systems inside each admission
    SELECT admission_id, system_name, system_days,
           SUM(system_days) OVER (PARTITION BY admission_id) AS total_event_days,  -- all delay days for the admission
           ROW_NUMBER() OVER (PARTITION BY admission_id
                              ORDER BY system_days DESC, system_name) AS rn          -- biggest first; name breaks ties
    FROM per_system
)
SELECT admission_id,                                       -- step 3: keep only the top-ranked system
       system_name      AS main_system,                    -- the main cause
       system_days      AS main_system_days,               -- delay days from that system
       total_event_days                                    -- delay days from all systems
FROM ranked
WHERE rn = 1;                                              -- rank 1 = the main cause
GO

-- Check 1: rows in the view should equal distinct admissions that have delay events
SELECT (SELECT COUNT(*) FROM dbo.vw_admission_main_cause) AS view_rows,                       -- rows in new view
       (SELECT COUNT(DISTINCT admission_id) FROM dbo.vw_delay_events) AS admissions_with_events; -- admissions with events

-- Check 2: how the main causes split
SELECT main_system, COUNT(*) AS admissions, SUM(main_system_days) AS days   -- count and days per main cause
FROM dbo.vw_admission_main_cause
GROUP BY main_system
ORDER BY admissions DESC;                                                    -- biggest first



/* ==========================================================================
   View 2: vw_flow_links
   Purpose: feeds the flow (Sankey) diagram. Each admission gives one row for
   Admissions -> (Delayed | Left on time), and delayed admissions give a
   second row Delayed -> main system. Counting admissions, not bed-days.
   ========================================================================== */
IF OBJECT_ID('dbo.vw_flow_links', 'V') IS NOT NULL         -- if an older copy exists...
    DROP VIEW dbo.vw_flow_links;                           -- ...remove it
GO

CREATE VIEW dbo.vw_flow_links AS
SELECT a.admission_id,                                     -- admission identifier
       a.admission_date,                                   -- date, so a year slicer works
       a.region_name,                                      -- region, so a region slicer works
       a.age_band,                                         -- age band, so an age slicer works
       a.condition_cluster,                                -- condition, for slicers
       CAST('Admissions' AS varchar(40)) AS source_node,   -- left side of the first link
       CAST(CASE WHEN a.is_delayed = 1 THEN 'Delayed' ELSE 'Left on time' END AS varchar(40)) AS target_node,  -- right side
       1 AS admissions,                                    -- each row counts as one admission
       0 AS bed_days                                       -- no bed-days on the first link (avoids double counting)
FROM dbo.vw_admissions a                                   -- every admission

UNION ALL                                                  -- add the second set of links

SELECT a.admission_id,                                     -- same admission identifier
       a.admission_date,                                   -- same date
       a.region_name,                                      -- same region
       a.age_band,                                         -- same age band
       a.condition_cluster,                                -- same condition
       CAST('Delayed' AS varchar(40)) AS source_node,      -- left side of the second link
       CAST(COALESCE(m.main_system, 'Cause not recorded') AS varchar(40)) AS target_node,  -- main cause
       1 AS admissions,                                    -- one admission
       a.delayed_days AS bed_days                          -- bed-days carried here, shown on hover
FROM dbo.vw_admissions a                                   -- every admission...
LEFT JOIN dbo.vw_admission_main_cause m                    -- ...matched to its main cause if it has one
       ON m.admission_id = a.admission_id
WHERE a.is_delayed = 1;                                    -- only delayed admissions flow to a cause
GO


-- Check 3: totals per link; first-level sums to all admissions, second-level to delayed ones
SELECT source_node, target_node, SUM(admissions) AS admissions, SUM(bed_days) AS bed_days  -- totals per link
FROM dbo.vw_flow_links
GROUP BY source_node, target_node                          -- one line per link
ORDER BY source_node, admissions DESC;                     -- grouped by left-hand node

-- Check 4: admissions in the main table, to compare with the first-level sum
SELECT COUNT(*) AS total_admissions, SUM(is_delayed) AS delayed_admissions FROM dbo.vw_admissions;

-- list the admission sources in the view, to see whether capital-letter variants remain
SELECT   admission_source, 
         COUNT(*) AS admissions 
FROM     dbo.vw_admissions 
GROUP BY admission_source 
ORDER BY admission_source;


--Drivers Panel for Page 4 powerBI
-- before re-scoring: average scores and row count, to compare afterwards
USE NHS_DTOC;
SELECT COUNT(*) AS rows_scored, 
       AVG(p_delay) AS avg_p_delay, 
	   AVG(p_readmit) AS avg_p_readmit, 
	   AVG(p_cat_social_care) AS avg_p_social_care 
FROM   dbo.admission_risk_scores;


-- Post-load checks: scores, validation figures and drivers reached SQL Server
-- Question: did the re-scored data land in the database intact?
-- Reads only; nothing is changed


-- the new scores: compare with the before snapshot
SELECT COUNT(*) AS rows_scored, 
       AVG(p_delay) AS avg_p_delay, 
	   AVG(p_readmit) AS avg_p_readmit, 
	   AVG(p_cat_social_care) AS avg_p_social_care, 
	   MIN(model_version) AS version 
FROM   dbo.admission_risk_scores;

-- validation rows 
SELECT COUNT(*) AS validation_rows 
FROM   dbo.model_validation;

-- drivers rows per piece
SELECT   driver_set, 
         COUNT(*) AS n 
FROM     dbo.model_drivers 
GROUP BY driver_set 
ORDER BY driver_set;

/*
Observation: post-load checks
The new scores reached SQL intact: 20,000 rows, labelled plain_oof_v2_tidy.
The three averages are almost identical to the snapshot taken before re-scoring
(0.6998, 0.0933, 0.3379), so tidying the admission-source spellings did not
change the big picture. dbo.model_validation holds 44 figures and dbo.model_drivers
holds 332 rows (5 + 260 + 55 + 1 + 11), exactly what the notebook printed.
All my predictions for this check were right (3 of 3).
*/


-- does the calendar (dim_date) cover every admission date?
SELECT MIN(full_date) AS calendar_first, 
       MAX(full_date) AS calendar_last, 
	   COUNT(*) AS calendar_days 
FROM dbo.dim_date;

-- does the calendar (dim_date) cover every admission date? (fixed version)
SELECT MIN(a.admission_date) AS first_admission,                    -- earliest admission in the data
       MAX(a.admission_date) AS last_admission,                     -- latest admission in the data
       SUM(CASE WHEN a.admission_date < d.cal_first                 -- count admissions before the calendar starts...
                  OR a.admission_date > d.cal_last THEN 1 ELSE 0 END) AS admissions_outside_calendar   -- ...or after it ends
FROM dbo.vw_admissions AS a
CROSS JOIN (SELECT MIN(full_date) AS cal_first, MAX(full_date) AS cal_last FROM dbo.dim_date) AS d;      -- the calendar's first and last dates, computed once

/*
Observation: calendar coverage check
The calendar (dim_date) runs from 2022-01-01 to 2024-12-31 (1,096 days, three
calendar years including the 2024 leap day). Admissions run from 2022-01-01 to
2024-11-15. No admission falls outside the calendar, so every admission links
to a date in Power BI. The calendar ends about six weeks after the last
admission, so time charts should be limited to the data range.
My predictions for the calendar range and the outside count were wrong (1 of 3 right).
*/


USE NHS_DTOC;
-- Quick checks against Measures in PowerBI
-- true totals to compare with Power BI: bed-days from admissions, bed-days from delay events, and estimated cost
SELECT SUM(delayed_days) AS bed_days_admissions, 
       SUM(est_cost_central_gbp) AS cost_central, 
	   SUM(est_cost_low_gbp) AS cost_low 
FROM   dbo.vw_admissions;

SELECT SUM(delay_days) AS bed_days_events 
FROM   dbo.vw_delay_events;

-- bed-days by delay cause, largest first: the top row is what the tile should show
SELECT responsible_system_category AS bottleneck, 
       SUM(delay_days) AS bed_days
FROM   dbo.vw_delay_events
GROUP BY responsible_system_category
ORDER BY bed_days DESC;

-- bed-days and admissions by region: the map should show the same figures
SELECT region_name, 
       COUNT(*) AS admissions, 
	   SUM(delayed_days) AS bed_days
FROM     dbo.vw_admissions
GROUP BY region_name
ORDER BY bed_days DESC;


-- the flow table grouped: each row becomes one band of the Sankey
SELECT source_node, 
       target_node, 
	   SUM(admissions) AS admissions, 
	   SUM(bed_days) AS bed_days
FROM     dbo.vw_flow_links
GROUP BY source_node, target_node
ORDER BY source_node, admissions DESC;


-- Insight panel: how many delayed patients waited past 28 days?
SELECT
    MAX(delayed_days) AS longest_delay,                                            -- the longest single delay in days
    SUM(CASE WHEN delayed_days > 28 THEN 1 ELSE 0 END)  AS over_28_days,           -- patients delayed MORE than 28 days
    SUM(CASE WHEN delayed_days >= 28 THEN 1 ELSE 0 END) AS from_28_days,           -- patients delayed 28 days or more
    COUNT(*) AS delayed_admissions                                                 -- all delayed patients (the base)
FROM dbo.vw_admissions                                                             -- the admissions view
WHERE is_delayed = 1;                                                              -- only delayed admissions


/* Page 3 check: what is in the region-by-week strain view? */
SELECT TOP 10 *                                   -- show the first 10 rows with every column
FROM dbo.vw_region_week_strain                    -- the region-by-week view
ORDER BY region_name;                             -- group the rows by region

/* How many regions and weeks does it cover? */
SELECT
    COUNT(*)                    AS total_rows,    -- all rows (we expect 1,100)
    COUNT(DISTINCT region_name) AS regions        -- how many regions appear
FROM dbo.vw_region_week_strain;                   -- the region-by-week view


/* Page 3 lag check: correlation between strain this week and delayed bed-days k weeks later */
WITH base AS (                                                            -- one row per region-week, with delays from later weeks attached
    SELECT
        region_id,                                                        -- the region
        week_start_date,                                                  -- the week
        comparable,                                                       -- 1 if all data exists
        CAST(social_strain AS float) AS x,                                -- strain this week
        CAST(delayed_days_total AS float) AS y0,                          -- delayed bed-days this week (lag 0)
        CAST(LEAD(delayed_days_total, 1) OVER (PARTITION BY region_id ORDER BY week_start_date) AS float) AS y1,  -- 1 week later
        CAST(LEAD(delayed_days_total, 2) OVER (PARTITION BY region_id ORDER BY week_start_date) AS float) AS y2,  -- 2 weeks later
        CAST(LEAD(delayed_days_total, 3) OVER (PARTITION BY region_id ORDER BY week_start_date) AS float) AS y3,  -- 3 weeks later
        CAST(LEAD(delayed_days_total, 4) OVER (PARTITION BY region_id ORDER BY week_start_date) AS float) AS y4,  -- 4 weeks later
        CAST(LEAD(delayed_days_total, 6) OVER (PARTITION BY region_id ORDER BY week_start_date) AS float) AS y6,  -- 6 weeks later
        CAST(LEAD(delayed_days_total, 8) OVER (PARTITION BY region_id ORDER BY week_start_date) AS float) AS y8   -- 8 weeks later
    FROM dbo.vw_region_week_strain                                        -- the region-by-week view
),
pairs AS (                                                                -- turn the columns into (lag, strain, delays) rows
    SELECT v.lag_weeks, b.x, v.y
    FROM base b                                                           -- from the base rows
    CROSS APPLY (VALUES (0,b.y0),(1,b.y1),(2,b.y2),(3,b.y3),(4,b.y4),(6,b.y6),(8,b.y8)) AS v(lag_weeks, y)  -- one row per lag
    WHERE b.comparable = 1                                                -- comparable weeks only
      AND b.week_start_date < '2024-11-18'                                -- drop the incomplete final weeks
      AND v.y IS NOT NULL                                                 -- skip rows where the later week doesn't exist
)
SELECT
    lag_weeks,                                                            -- weeks between strain and delays
    COUNT(*) AS n,                                                        -- number of region-weeks used
    ROUND(                                                                -- Pearson correlation, worked out by hand
        (COUNT(*)*SUM(x*y) - SUM(x)*SUM(y)) /
        SQRT((COUNT(*)*SUM(x*x) - SUM(x)*SUM(x)) * (COUNT(*)*SUM(y*y) - SUM(y)*SUM(y))),
    3) AS correlation
FROM pairs                                                                -- the prepared pairs
GROUP BY lag_weeks                                                        -- one result per lag
ORDER BY lag_weeks;                                                       -- 0, 1, 2 ... 8



/* Page 4 check: column names of the score table and the admissions view */
SELECT
    TABLE_NAME,                                       -- which table or view
    COLUMN_NAME,                                      -- the column's name
    DATA_TYPE                                         -- its type (number, text, date)
FROM INFORMATION_SCHEMA.COLUMNS                       -- SQL Server's list of every column
WHERE TABLE_NAME IN ('admission_risk_scores', 'vw_admissions', 'model_drivers')   -- the three we need
ORDER BY TABLE_NAME, ORDINAL_POSITION;                -- grouped by table, in column order


/* Page 4 check: share of admissions vs share of bed-days by pathway */
SELECT
    pathway_name,                                                          -- the discharge pathway
    COUNT(*) AS admissions,                                                -- admissions on this pathway
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 1) AS pct_admissions,  -- its share of all admissions
    SUM(delayed_days) AS bed_days,                                         -- bed-days lost on this pathway
    ROUND(100.0 * SUM(delayed_days) / SUM(SUM(delayed_days)) OVER (), 1) AS pct_bed_days,  -- its share of all lost bed-days
    ROUND(1.0 * SUM(delayed_days) / COUNT(*), 1) AS bed_days_per_admission -- average bed-days lost per admission
FROM dbo.vw_admissions                                                     -- the admissions view
GROUP BY pathway_name                                                      -- one row per pathway
ORDER BY bed_days DESC;                                                    -- biggest burden first


/* Page 4 check: actual vs expected delay rate, by hospital */
SELECT
    a.region_name,                                                                   -- region of the hospital
    a.hospital_name,                                                                 -- the hospital
    COUNT(*) AS admissions,                                                          -- admissions at this hospital
    ROUND(100.0 * AVG(CAST(a.is_delayed AS float)), 1) AS actual_pct_delayed,        -- share actually delayed
    ROUND(100.0 * AVG(r.p_delay), 1) AS expected_pct_delayed,                        -- share the model expected, given the patient mix
    ROUND(100.0 * (AVG(CAST(a.is_delayed AS float)) - AVG(r.p_delay)), 1) AS gap_points, -- actual minus expected, in percentage points
    ROUND(1.0 * SUM(a.delayed_days) / COUNT(*), 1) AS bed_days_per_admission         -- average bed-days lost per admission
FROM dbo.vw_admissions AS a                                                          -- the admissions view
JOIN dbo.admission_risk_scores AS r ON r.admission_id = a.admission_id               -- attach each admission's model score
GROUP BY a.region_name, a.hospital_name                                              -- one row per hospital
ORDER BY gap_points DESC;                                                            -- worst against expectation first


/* Page 4 check: what is in the cause-direction rows of model_drivers? */

-- Result 1: every fact and level the grid could use
SELECT DISTINCT
    feature,                                      -- the patient fact, for example pathway or lives alone
    level                                         -- the setting of that fact, for example Pathway 0 or Yes
FROM dbo.model_drivers                            -- the model's drivers table
WHERE driver_set = 'cause_direction'              -- only the "which cause does this push towards" rows
ORDER BY feature, level;                          -- tidy order

-- Result 2: how the five causes are written, and what the numbers look like
SELECT TOP 12                                     -- a small peek is enough
    cause, feature, level, value, spread          -- value = push strength, spread = how much it wobbles
FROM dbo.model_drivers
WHERE driver_set = 'cause_direction'
ORDER BY ABS(value) DESC;                         -- the strongest pushes first


/* Page 4: tidy view for the "which profiles lead to which delay" grid */
CREATE OR ALTER VIEW dbo.vw_cause_grid AS                          -- a ready-made table for Power BI
SELECT
    CASE                                                           -- the row label shown on the dashboard
        WHEN feature = 'pathway_name' AND level LIKE 'Complex%' THEN 'Complex discharge'
        WHEN feature = 'pathway_name' THEN level                   -- Pathway 0, 1, 2, 3 keep their own names
        WHEN feature = 'has_carer_n' THEN 'Has an informal carer'
        WHEN feature = 'lives_alone_n' THEN 'Lives alone'
        WHEN feature = 'age_band' THEN 'Aged 85 and over'
    END AS row_label,
    CASE                                                           -- the order the rows should appear in
        WHEN feature = 'pathway_name' AND level LIKE 'Complex%' THEN 5
        WHEN feature = 'pathway_name' THEN CAST(RIGHT(level, 1) AS int) + 1   -- Pathway 0 = 1, Pathway 1 = 2, and so on
        WHEN feature = 'has_carer_n' THEN 6
        WHEN feature = 'lives_alone_n' THEN 7
        WHEN feature = 'age_band' THEN 8
    END AS row_order,
    cause,                                                         -- which delay cause this push is towards
    CASE cause                                                     -- the order the causes should appear in
        WHEN 'Social Care' THEN 1 WHEN 'Community Health' THEN 2
        WHEN 'Hospital Internal' THEN 3 WHEN 'Patient-Family' THEN 4
        ELSE 5 END AS cause_order,
    value AS push                                                  -- + pushes towards the cause, - pushes away
FROM dbo.model_drivers
WHERE driver_set = 'cause_direction'                               -- only the cause-direction rows
  AND (   feature IN ('pathway_name', 'has_carer_n', 'lives_alone_n')   -- the facts we show
       OR (feature = 'age_band' AND level LIKE '85%'));             -- only the 85-and-over age band
GO
SELECT * FROM dbo.vw_cause_grid ORDER BY row_order, cause_order;   -- check what it contains


/* Page 5 check A: readmission rate by GP wait group */
SELECT
    gp_wait_bucket_no,                                                              -- order of the group
    gp_wait_bucket,                                                                 -- the group name, for example 0-2 days
    COUNT(*) AS admissions,                                                         -- patients in the group
    SUM(CAST(readmitted_in_window AS int)) AS readmitted,                           -- how many came back within the window
    ROUND(100.0 * AVG(CAST(readmitted_in_window AS float)), 1) AS readmit_pct       -- readmission rate in %
FROM dbo.vw_admissions                                                              -- the admissions view
GROUP BY gp_wait_bucket_no, gp_wait_bucket                                          -- one row per group
ORDER BY gp_wait_bucket_no;                                                         -- shortest wait first

/* Page 5 check B: sentiment columns available in Power BI */
SELECT TABLE_NAME, COLUMN_NAME, DATA_TYPE                                           -- what each column is called and its type
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_NAME IN ('feedback_nlp', 'fact_patient_feedback')                       -- the two feedback tables
ORDER BY TABLE_NAME, ORDINAL_POSITION;                                              -- in column order



/* Page 5 check: average comment sentiment by the admission's main delay cause */
SELECT
    COALESCE(m.main_system, 'No delay') AS bottleneck,                              -- the admission's main cause, or "No delay" if there wasn't one
    COUNT(*) AS comments,                                                           -- number of comments in this group
    ROUND(AVG(n.sentiment_score), 3) AS avg_sentiment,                              -- average score, -1 = very negative, +1 = very positive
    ROUND(100.0 * AVG(CASE WHEN n.sentiment_label LIKE 'neg%' THEN 1.0 ELSE 0 END), 1) AS pct_negative  -- share of comments labelled negative
FROM dbo.fact_patient_feedback AS f                                                 -- the feedback records
JOIN dbo.feedback_nlp AS n ON n.feedback_id = f.feedback_id                         -- attach each comment's sentiment
LEFT JOIN dbo.vw_admission_main_cause AS m ON m.admission_id = f.admission_id       -- attach the admission's main cause, if it had one
GROUP BY COALESCE(m.main_system, 'No delay')                                        -- one row per bottleneck
ORDER BY avg_sentiment;                                                             -- most negative first


USE NHS_DTOC;
/* Page 5 check: average comment sentiment by how many days the patient was delayed */
SELECT
    CASE                                                                       -- group the delay length into bands
        WHEN a.delayed_days = 0 THEN 'No delay'
        WHEN a.delayed_days BETWEEN 1 AND 3 THEN '1-3 days'
        WHEN a.delayed_days BETWEEN 4 AND 7 THEN '4-7 days'
        WHEN a.delayed_days BETWEEN 8 AND 14 THEN '8-14 days'
        ELSE '15+ days'
    END AS delay_band,
    COUNT(*) AS comments,                                                      -- comments in this band
    ROUND(AVG(n.sentiment_score), 3) AS avg_sentiment,                         -- average score, -1 very negative to +1 very positive
    ROUND(100.0 * AVG(CASE WHEN n.sentiment_label LIKE 'neg%' THEN 1.0 ELSE 0 END), 1) AS pct_negative   -- share labelled negative
FROM dbo.fact_patient_feedback AS f                                            -- the feedback records
JOIN dbo.feedback_nlp AS n ON n.feedback_id = f.feedback_id                    -- attach each comment's sentiment
JOIN dbo.vw_admissions AS a ON a.admission_id = f.admission_id                 -- attach the admission's delay length
GROUP BY
    CASE
        WHEN a.delayed_days = 0 THEN 'No delay'
        WHEN a.delayed_days BETWEEN 1 AND 3 THEN '1-3 days'
        WHEN a.delayed_days BETWEEN 4 AND 7 THEN '4-7 days'
        WHEN a.delayed_days BETWEEN 8 AND 14 THEN '8-14 days'
        ELSE '15+ days'
    END
ORDER BY MIN(a.delayed_days);                                                  -- shortest delay first


/* Page 5 check: readmission gap (15+ day wait vs 0-2 day wait) by age band and by condition */
WITH g AS (                                                                  -- readmission rate for each group and wait group
    SELECT 'Age band' AS group_type, age_band AS group_value, gp_wait_bucket_no,
           COUNT(*) AS n, AVG(CAST(readmitted_in_window AS float)) AS p
    FROM dbo.vw_admissions
    WHERE gp_wait_bucket_no IN (1, 4)                                        -- only the shortest and longest waits
    GROUP BY age_band, gp_wait_bucket_no
    UNION ALL
    SELECT 'Condition', condition_cluster, gp_wait_bucket_no,
           COUNT(*), AVG(CAST(readmitted_in_window AS float))
    FROM dbo.vw_admissions
    WHERE gp_wait_bucket_no IN (1, 4)
    GROUP BY condition_cluster, gp_wait_bucket_no
),
w AS (                                                                       -- put the two wait groups side by side
    SELECT group_type, group_value,
           MAX(CASE WHEN gp_wait_bucket_no = 4 THEN n END) AS n_late,        -- patients with a 15+ day wait
           MAX(CASE WHEN gp_wait_bucket_no = 4 THEN p END) AS p_late,        -- their readmission rate
           MAX(CASE WHEN gp_wait_bucket_no = 1 THEN n END) AS n_early,       -- patients with a 0-2 day wait
           MAX(CASE WHEN gp_wait_bucket_no = 1 THEN p END) AS p_early        -- their readmission rate
    FROM g GROUP BY group_type, group_value
)
SELECT
    group_type, group_value, n_late, n_early,
    ROUND(100 * p_late, 1) AS late_pct,                                      -- readmission rate after a late follow-up
    ROUND(100 * p_early, 1) AS early_pct,                                    -- readmission rate after an early follow-up
    ROUND(100 * (p_late - p_early), 1) AS gap_pts,                           -- the difference in percentage points
    ROUND(100 * (p_late - p_early - 1.96 * SQRT(p_late * (1 - p_late) / n_late + p_early * (1 - p_early) / n_early)), 1) AS low,   -- lower end of the range
    ROUND(100 * (p_late - p_early + 1.96 * SQRT(p_late * (1 - p_late) / n_late + p_early * (1 - p_early) / n_early)), 1) AS high   -- upper end of the range
FROM w
ORDER BY group_type, gap_pts DESC;                                           -- biggest gap first within each type


USE NHS_DTOC
-- Count the fact and dimension tables in the database
SELECT LEFT(TABLE_NAME, 4) AS table_prefix,      -- first four letters: 'fact' or 'dim_'
       COUNT(*)            AS table_count        -- how many tables start that way
FROM INFORMATION_SCHEMA.TABLES                   -- the database's list of tables
WHERE TABLE_TYPE = 'BASE TABLE'                  -- real tables only, not views
  AND (TABLE_NAME LIKE 'fact[_]%' OR TABLE_NAME LIKE 'dim[_]%')  -- fact and dim tables only
GROUP BY LEFT(TABLE_NAME, 4);                    -- one row per prefix

-- Count the rows in every table
SELECT t.name      AS table_name,                -- the table's name
       SUM(p.rows) AS row_count                  -- how many rows it holds
FROM sys.tables t                                -- the list of tables
JOIN sys.partitions p                            -- where SQL Server keeps row counts
  ON p.object_id = t.object_id                   -- match each partition to its table
 AND p.index_id IN (0, 1)                        -- count the table data only, not extra indexes
GROUP BY t.name                                  -- one row per table
ORDER BY t.name;                                 -- alphabetical

-- The pathway and delay-reason lists, exactly as stored
SELECT * FROM dbo.dim_discharge_pathway;         -- the pathway names
SELECT * FROM dbo.dim_delay_reason;              -- the delay reasons and responsible systems



-- Count rows per table, keeping each schema separate
SELECT s.name      AS schema_name,               -- which schema the table lives in
       t.name      AS table_name,                -- the table's name
       SUM(p.rows) AS row_count                  -- how many rows it holds
FROM sys.tables t                                -- the list of tables
JOIN sys.schemas s ON s.schema_id = t.schema_id  -- attach each table's schema name
JOIN sys.partitions p                            -- where SQL Server keeps row counts
  ON p.object_id = t.object_id                   -- match each partition to its table
 AND p.index_id IN (0, 1)                        -- count the table data only, not extra indexes
WHERE t.name LIKE 'fact[_]%'                     -- fact tables only
GROUP BY s.name, t.name                          -- one row per schema and table
ORDER BY t.name, s.name;                         -- keep the pairs together


-- Which patient facts did the delay model use as inputs?
SELECT DISTINCT                                  -- one row per input
       driver_set,                               -- which model the row belongs to
       feature                                   -- the name of the input
FROM dbo.model_drivers                           -- the table of model inputs and weights
WHERE driver_set IN ('delay_importance',         -- inputs ranked for the delay model
                     'delay_auc')                -- the delay model's score rows
ORDER BY driver_set, feature;                    -- tidy order


-- How much did each input matter to the delay model?
SELECT feature,                                  -- the name of the input
       value                                     -- how much the score drops when the input is scrambled
FROM dbo.model_drivers                           -- the table of model inputs and weights
WHERE driver_set = 'delay_importance'            -- the delay model's importance rows
ORDER BY value DESC;                             -- most important first


-- Question: what columns do the two capacity tables have?
SELECT TABLE_NAME,                       -- which table the column belongs to
       COLUMN_NAME                       -- the column's name
FROM INFORMATION_SCHEMA.COLUMNS          -- SQL Server's built-in list of all columns
WHERE TABLE_SCHEMA = 'dbo'               -- star schema tables only, not the ingest copies
  AND TABLE_NAME LIKE '%capacity%'       -- only tables with "capacity" in the name
ORDER BY TABLE_NAME, ORDINAL_POSITION;   -- group by table, keep column order


-- Question: how many rows are in each of the three logging tables?
SELECT 'dq_issue_log' AS table_name, COUNT(*) AS row_count FROM dbo.dq_issue_log               -- data problems found while loading
UNION ALL                                                                                       -- stack the results
SELECT 'dq_flagged_admissions', COUNT(*) FROM dbo.dq_flagged_admissions                        -- admissions flagged by the checks
UNION ALL                                                                                       -- stack the results
SELECT 'assumption_log', COUNT(*) FROM dbo.assumption_log;                                     -- choices made while preparing the data


-- Question: what date range does the data cover?
SELECT MIN(admission_date) AS first_admission,        -- earliest stay in the data
       MAX(admission_date) AS last_admission          -- latest stay in the data
FROM dbo.vw_admissions;                               -- the view with one row per stay

SELECT MIN(week_start_date) AS first_week,            -- earliest week in the strain view
       MAX(week_start_date) AS last_week              -- latest week in the strain view
FROM dbo.vw_region_week_strain;                       -- the view with one row per region and week


-- Question: how is community strain worked out inside the view?
EXEC sp_helptext 'dbo.vw_region_week_strain';         -- prints the view's code

-- Question: how many tables and views are in the database, and in which schema?
SELECT TABLE_SCHEMA,                          -- the schema (dbo = star schema, ingest = landing copy)
       TABLE_TYPE,                            -- BASE TABLE or VIEW
       COUNT(*) AS how_many                   -- number of objects of that kind
FROM INFORMATION_SCHEMA.TABLES                -- SQL Server's built-in list of tables and views
GROUP BY TABLE_SCHEMA, TABLE_TYPE             -- one line per schema and type
ORDER BY TABLE_SCHEMA, TABLE_TYPE;            -- tidy order


-- Question: what does the data quality summary view show?
SELECT *                          -- show every column in the view
FROM dbo.vw_data_quality;         -- the view that summarises the three log tables


-- Question: which data problems were found, how many rows each affected, and what happened to them?
SELECT issue_id,                       -- issue number
       table_affected,                 -- table where the problem sits
       column_affected,                -- column with the problem
       rows_affected,                  -- how many rows were affected
       bed_days_affected,              -- bed-days involved, if the issue touches them
       status                          -- Repaired or Documented
FROM dbo.vw_data_quality               -- the data quality summary view
ORDER BY issue_id;                     -- in issue order


-- Question: what is the full wording of the issue descriptions?
SELECT issue_id,                       -- issue number
       issue_description               -- full text of the problem found
FROM dbo.vw_data_quality               -- the data quality summary view
WHERE issue_id IN (1, 3, 8);           -- the 238 bed-day issue, the day-29 spike, and the source-spelling issue


-- Question: what views exist in the database, and which one decides each admission's main cause?
SELECT name AS view_name,                  -- the view's name
       create_date                         -- when it was created
FROM sys.views                             -- SQL Server's built-in list of views
WHERE SCHEMA_NAME(schema_id) = 'dbo'       -- star schema views only
ORDER BY create_date;                      -- oldest first

-- Question: what is the code inside the view that picks each admission's main cause?
EXEC sp_helptext 'dbo.vw_admission_main_cause';    -- prints the view's code, one line per row

-- Question: what checks of the sentiment tool are stored, and what did they find?
SELECT *                                   -- every column
FROM dbo.nlp_validation;                   -- the 7 stored validation results

-- Question: which sentiment columns does the stored comment table have?
SELECT COLUMN_NAME                         -- the column's name
FROM INFORMATION_SCHEMA.COLUMNS            -- SQL Server's built-in list of columns
WHERE TABLE_SCHEMA = 'dbo'                 -- star schema tables only
  AND TABLE_NAME = 'feedback_nlp'          -- the table with the scores
ORDER BY ORDINAL_POSITION;                 -- in column order

-- Question: what is the full note on the first sentiment validation row?
SELECT note                               -- the text that was cut off on screen
FROM dbo.nlp_validation                   -- the stored checks of the sentiment tool
WHERE validation_id = 1;                  -- default VADER against the reference labels


GO
-- List every column, in every table or view, whose name hints at what we need
SELECT TABLE_NAME, COLUMN_NAME, DATA_TYPE      -- show where the column lives and its type
FROM INFORMATION_SCHEMA.COLUMNS                -- SQL Server's built-in list of all columns
WHERE COLUMN_NAME LIKE '%bed%'                 -- bed-days columns
   OR COLUMN_NAME LIKE '%cost%'                -- any cost column
   OR COLUMN_NAME LIKE '%delay%'               -- delay columns
   OR COLUMN_NAME LIKE '%gp%'                  -- GP follow-up columns
   OR COLUMN_NAME LIKE '%follow%'              -- follow-up wait columns
   OR COLUMN_NAME LIKE '%readmi%'              -- readmission flags
ORDER BY TABLE_NAME, COLUMN_NAME;              -- group by table so it is easy to read





GO
-- Add up delayed days across all admissions and price them
SELECT SUM(delayed_days)         AS total_delayed_bed_days,   -- total bed-days lost to delay
       SUM(delayed_days) * 562   AS total_cost_flat_562_gbp,  -- the same days at a flat £562 per day
       SUM(est_cost_central_gbp)     AS total_cost_central_gbp    -- the view's own central cost, to compare
FROM dbo.vw_admissions;                                       -- the main admissions view (one row per admission)


-- Group admissions by GP follow-up wait band and work out the readmission rate in each
SELECT gp_wait_bucket                                              AS gp_wait_band,   -- the wait band label
       COUNT(*)                                                    AS admissions,     -- patients in the band
       CAST(100.0 * AVG(CAST(readmitted_any AS FLOAT)) AS DECIMAL(5,1)) AS readmission_pct  -- % who came back
FROM dbo.vw_admissions                                             -- main admissions view
WHERE gp_wait_bucket IS NOT NULL                                   -- leave out patients with no GP follow-up
GROUP BY gp_wait_bucket                                            -- one row per wait band
ORDER BY MIN(gp_wait_days);                                        -- shortest wait first

-- Show every column name of the admissions view in full
SELECT COLUMN_NAME                          -- the full column name
FROM INFORMATION_SCHEMA.COLUMNS             -- SQL Server's built-in column list
WHERE TABLE_NAME = 'vw_admissions'          -- only this view
ORDER BY ORDINAL_POSITION;                  -- in the order the view defines them


-- List the columns of one fact table and one dimension table
SELECT TABLE_SCHEMA, TABLE_NAME, ORDINAL_POSITION AS col_no, COLUMN_NAME, DATA_TYPE, IS_NULLABLE  -- where, which, order, type, allows blanks?
FROM INFORMATION_SCHEMA.COLUMNS                                      -- built-in column list
WHERE TABLE_SCHEMA = 'dbo'                                           -- star schema only, not the ingest copies
  AND TABLE_NAME IN ('fact_admission_episode', 'dim_delay_reason')   -- one fact, one dimension
ORDER BY TABLE_NAME, ORDINAL_POSITION;                               -- keep columns in table order


-- Group admissions by GP follow-up wait band and work out the 30-day readmission rate in each
SELECT gp_wait_bucket                                                   AS gp_wait_band,    -- the wait band label
       COUNT(*)                                                         AS admissions,      -- patients in the band
       CAST(100.0 * AVG(CAST(readmitted_in_window AS FLOAT)) AS DECIMAL(5,1)) AS readmission_pct  -- % back within the window
FROM dbo.vw_admissions                                                  -- main admissions view
WHERE gp_wait_bucket IS NOT NULL                                        -- leave out patients with no GP follow-up
GROUP BY gp_wait_bucket, gp_wait_bucket_no                              -- one row per band, keeping its sort number
ORDER BY gp_wait_bucket_no;                                             -- shortest wait first, using the view's own order

-- Overall 30-day readmission rate across all admissions (the dashboard's dashed line)
SELECT CAST(100.0 * AVG(CAST(readmitted_in_window AS FLOAT)) AS DECIMAL(5,1)) AS overall_pct  -- should be about 9.3
FROM dbo.vw_admissions;                                                 -- main admissions view


-- Show the stored importance table, biggest driver first
SELECT * FROM dbo.model_drivers;   -- all rows; it is a short table


-- Count the base tables in each schema
SELECT TABLE_SCHEMA, COUNT(*) AS tables        -- how many tables per schema
FROM INFORMATION_SCHEMA.TABLES                 -- SQL Server's built-in table list
WHERE TABLE_TYPE = 'BASE TABLE'                -- real tables only, not views
GROUP BY TABLE_SCHEMA;                         -- one row per schema

-- List the tables in dbo that are not dim_ or fact_ tables
SELECT TABLE_NAME                              -- the extra tables
FROM INFORMATION_SCHEMA.TABLES                 -- built-in table list
WHERE TABLE_SCHEMA = 'dbo'                     -- the main schema
  AND TABLE_TYPE = 'BASE TABLE'                -- real tables only
  AND TABLE_NAME NOT LIKE 'dim[_]%'            -- leave out dimension tables
  AND TABLE_NAME NOT LIKE 'fact[_]%'           -- leave out fact tables
ORDER BY TABLE_NAME;                           -- alphabetical


-- List every table in the ingest schema
SELECT TABLE_NAME                              -- the table name
FROM INFORMATION_SCHEMA.TABLES                 -- SQL Server's built-in table list
WHERE TABLE_SCHEMA = 'ingest'                  -- only the landing schema
ORDER BY TABLE_NAME;                           -- alphabetical