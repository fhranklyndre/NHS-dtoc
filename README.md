# NHS Discharge Bottleneck Intelligence

**Which hand-off holds patients back in hospital, for whom, and what does it cost?**

A cross-system analytics project on Delayed Transfers of Care (DTOC). It joins data from four separate organisations (hospital, adult social care, community health and the GP) into one SQL Server star schema, adds Python sentiment and prediction models, and shows the results in a five-page Power BI dashboard.

| | |
|---|---|
| **Tools** | SQL Server, Jupyter Notebook, Power BI, GitHub |
| **Tech stack** | T-SQL, Python, data visualisation |
| **Full report** | [Project report (PDF)](docs/NHS_DTOC_Project_Report.pdf) |
| **Author** | Nwafor Franklin |

![Impact Overview page of the Power BI dashboard](powerbi/dashboard_screenshots/01_impact_overview.png)

---

## Table of contents

1. [Business problem](#business-problem)
2. [Purpose of the project](#purpose-of-the-project)
3. [Expected business outcome](#expected-business-outcome)
4. [Key objectives](#key-objectives)
5. [Dataset overview](#dataset-overview)
6. [SQL workflow](#sql-workflow)
7. [Python scripts and pipeline](#python-scripts-and-pipeline)
8. [ML results](#ml-results)
9. [Power BI dashboards](#power-bi-dashboards)
10. [Project structure](#project-structure)
11. [Key business insights](#key-business-insights)
12. [Business recommendations](#business-recommendations)
13. [Limitations](#limitations)
14. [Future improvements](#future-improvements)
15. [Final summary](#final-summary)

---

## Business problem

A delayed transfer of care happens when a patient is medically fit to leave hospital but cannot, because the next step is not ready. That step may be a care home bed, a home care package, a community health service, or the family. Each extra day uses a bed someone else could have, and it costs money.

The reason for the delay sits in different organisations that do not share systems. Most analysis stays inside the hospital's own data. That shows that patients wait, but not which hand-off is holding them.

Nobody can easily say which bottleneck costs the most, for which patients, and in which region.

## Purpose of the project

To build one cross-system model that moves from "the hospital is slow" to a statement such as:

> Social Care capacity strain in one region costs a given number of bed-days for frail, elderly patients.

It is also a portfolio project that shows the full path from messy source files to a finished dashboard: data modelling, SQL, Python, machine learning and Power BI.

## Expected business outcome

- A clear ranking of the five bottlenecks by bed-days and by pounds, so effort goes where the loss is largest.
- Early warning of regions where social care or community strain is climbing.
- A way to flag, at admission, the patients most likely to wait and for which reason.
- Evidence on whether a late GP follow-up goes with more readmissions within 30 days.

## Key objectives

The project answers five questions:

1. Which delay reason costs the most bed-days overall, and for which patient groups?
2. Does strained social and community care capacity go with worse hospital delays?
3. Which patient profiles are most at risk of which type of delay?
4. Does a delayed GP follow-up after discharge go with more readmissions within 30 days?
5. What is the cost in pounds of each type of bottleneck?

---

## Dataset overview

### About the data

**The data in this project was generated for this project. It is not real patient or NHS data.** No real, fragmented, patient-level NHS and council data is available publicly in one place, so the data was built to follow the structure of returns from NHS trusts and local authorities. It was made deliberately messy, the way real cross-organisation data is.

How it was built, so the results can be read honestly:

- Files arrive in different formats, with different column names for the same thing, missing values, duplicates, outliers and typing errors.
- After a first check, the data was reshaped on purpose in two steps so the questions about strain and patient risk have something to find:
  - **B1:** delay reasons were reassigned using the patient's profile and the regional capacity.
  - **B2:** the capacity tables were rescaled so that strain moves with delay, and the patient comments were rewritten to match.
- The original values are kept in `*_original`, `b1_*` and `b2_*` tables for audit.

This means the patterns in the data show that the pipeline and dashboard can find them. They are **not findings about real NHS performance**. Section [Limitations](#limitations) says more.

### Scope

| Area | Included |
|---|---|
| Admissions | 20,000 hospital admissions across 12 hospitals, January 2022 to mid-November 2024 |
| Regions | Six English regions with hospitals (the South West has no hospital in the data) |
| Delay reasons | 16 reasons, grouped into five bottlenecks: Social Care, Community Health, Hospital Internal, Patient-Family, Primary Care |
| Capacity | Weekly social care and community health capacity |
| Patient voice | 11,071 patient comments |
| Cost basis | A flat £562 per bed-day (central estimate) and £512 (low estimate) |

### Source files (four systems, five formats)

| File | System | Format |
|---|---|---|
| `hospital_admissions` | Hospital | JSON |
| `hospital_discharge_delay_events` | Hospital | JSON |
| `patient_feedback` | Hospital | JSON |
| `readmissions_inserts` | Hospital | SQL insert statements |
| `adult_social_care_capacity` | Adult social care | Excel (.xlsx) |
| `community_health_capacity` | Community health | CSV |
| `gp_followup_supplierA` | GP and primary care | JSON |
| `gp_followup_supplierB` | GP and primary care | XML |

### Data model

A star schema in SQL Server (`NHS_DTOC` database, `dbo` schema): six fact tables and eleven dimension tables.

| Fact table | Rows | One row is |
|---|---|---|
| `fact_admission_episode` | 20,000 | one hospital admission |
| `fact_discharge_delay_event` | 29,896 | one delay reason logged against an admission |
| `fact_social_care_capacity` | 7,512 | one snapshot of a local authority's capacity in a week |
| `fact_community_capacity` | 8,792 | one community service area in one region in one week |
| `fact_readmission` | 2,728 | one readmission within 30 days |
| `fact_patient_feedback` | 11,071 | one patient comment |

Dimensions: date, patient, GP practice, hospital, local authority, region, condition cluster, delay reason, discharge pathway, bed type and community service type.

No patient is shared across the four systems, as in real life. So the sources are joined **by region and week** through a shared region table. Hospital records are analysed patient by patient. GP follow-up is held as an attribute of the patient (days to the first GP contact after discharge).

![Tables and views in the NHS_DTOC database](docs/images/database_objects.png)

---

## SQL workflow

Everything is built in **SQL Server Express**, run from SQL Server Management Studio.

1. **Landing.** Each incoming file is stored as it arrives in the `ingest` schema (eight tables: a landing copy of each fact table, a file log and the GP follow-up events).
2. **Checking.** Each load checks for duplicates, missing values, mismatched column names and inconsistent text. What was found goes to three log tables:
   - `dq_issue_log` (10 problems found, each marked repaired or documented)
   - `dq_flagged_admissions` (574 admissions flagged for review)
   - `assumption_log` (choices made while preparing the data)
3. **Promotion.** Checked data is promoted into the star schema in `dbo`.
4. **Views.** Power BI reads views, not raw tables. This keeps the logic in one place.

| View | What it gives |
|---|---|
| `vw_admissions` | One row per admission, with patient, hospital, region, pathway, delay, cost and readmission flags |
| `vw_delay_events` | One row per delay event |
| `vw_admission_main_cause` | The main cause of each delayed admission: the bottleneck with the most delay days |
| `vw_region_week_strain` | One row per region and week, with the social care and community strain measures |
| `vw_cause_grid` | The model's driver table reshaped for the Patient Risk page |
| `vw_flow_links` | Bed-days for each link in the flow diagram |
| `vw_data_quality` | A summary of the data problems found while loading |

**Strain** is demand divided by capacity. For social care it is home-care hours requested divided by hours available. For community health it is people on the caseload divided by caseload capacity.

Example: the main-cause view gives each delayed admission one of the five bottlenecks.

![SQL view that gives each admission its main cause](docs/images/sql_main_cause_view.png)

Example: a check of the headline figures straight from SQL.

![SQL result: total delayed bed-days and cost](docs/images/sql_total_bed_days_and_cost.png)

---

## Python scripts and pipeline

Everything runs in one Jupyter notebook, `NHS_DTOC_Phase2`, using Python 3.12 with `pandas` and `pyodbc`.

```mermaid
flowchart LR
    A["Raw files from four systems<br/>JSON, Excel, CSV, XML, SQL"] --> B["Python loader<br/>checks and logging"]
    W["Folder watcher<br/>inbox / processed / rejected"] --> B
    B --> C[("SQL Server<br/>ingest schema")]
    C --> D[("Star schema<br/>dbo")]
    D --> E["SQL views"]
    D --> F["Python<br/>sentiment and models"]
    F -->|"scores written back"| D
    E --> G["Power BI dashboard"]
```

### What the notebook does

1. **Loads and checks the raw files.** It handles each format, maps the mismatched column names, and converts Python missing values (NaN) to database NULLs column by column, because a NaN cannot be stored in a numeric database column.
2. **Watches a folder.** A folder-watcher script runs the same checks on any new file dropped into the inbox. Good files are landed and moved to `processed`. Bad files are moved to `rejected` with the reason logged. The GP follow-up files land in their own staging area only.
3. **Scores patient comments.** Tone is scored from -1 to +1 with the VADER tool, after six hospital words that carry no feeling here (such as "care" and "ready") are set to zero.
4. **Builds the models.** Delay, cause and readmission models, each judged against the simplest guess, on patients and on a later period they had not seen.
5. **Writes the results back to SQL Server:** `feedback_nlp`, `admission_risk_scores`, `model_drivers`, `model_validation` and `nlp_validation`.

![Folder watcher test: six files landed and one rejected](docs/images/folder_watcher_test_output.png)

### How to run it

Run these in order.

1. In SQL Server, create an empty database called `NHS_DTOC`.
2. In SSMS, run the SQL script in `sql/` to create the dimension and fact tables.
3. Open the notebook in `notebooks/`, set the folder path and the server name, and run the loading section. The save cell has a `REPLACE_EXISTING` setting. Leave it `False` so an existing table is not overwritten.
4. In SSMS, run the view scripts.
5. In the same notebook, run the sentiment section, then the model section.
6. Open `powerbi/NHS_DTOC.pbix`, point it at your server and `NHS_DTOC`, and refresh.

Tools needed: SQL Server Express, SQL Server Management Studio, Python 3.12 with Jupyter Notebook, pandas and pyodbc, and Power BI Desktop. See `requirements.txt` for the Python libraries.

---

## ML results

Three models and one sentiment tool were built in Python and checked on data they had not seen. Each is compared with the simplest guess.

![Model results: accuracy against guessing](docs/images/ml_model_results.png)

| Model | What it predicts | Result | Compared with guessing |
|---|---|---|---|
| Delay | Whether an admission is delayed | Right 81% of the time (score 0.807 using the pathway only, 0.808 with the full profile) | 70% by always saying "delayed" |
| Cause | The main cause, if delayed | Right 46% of the time | 39% by always saying "Social Care" |
| Readmission | Whether the patient returns within 30 days | Score about 0.60 to 0.66 | 0.50 is a coin toss. Accuracy is no better than always saying "not readmitted" |
| Sentiment | Whether a comment is positive or negative | Labels match the reference labels about 60% of the time (an optimistic figure) | A trained model reaches 68% on unseen sentences, default VADER 54% |

In the table, a "score" is the AUC, where 0.5 is guessing and 1.0 is perfect.

**What mattered most.** The discharge pathway explains almost all of who is delayed. Scrambling the pathway lowers the delay model's score by about 0.31. Scrambling the hospital or the region lowers it by less than 0.0003. For the cause of a delay, having an informal carer pushes towards Patient-Family, while living alone and being aged 85 or over push towards Social Care.

**How much to trust them.** The delay model is good enough to point at who is likely to wait. The cause and readmission models are weak. They should prompt a conversation, not make a decision. The Primary Care cause cannot be told apart from the rest (score 0.484).

---

## Power BI dashboards

Five pages, each answering one question. Dark navy background, five shades of blue for the five bottlenecks (the same on every page), and red only for poor results. A sidebar on every page holds the page buttons and a link to the documentation.

| Page | Question | What it shows |
|---|---|---|
| 1. Impact Overview | How big is the problem? | Five headline figures, a flow from admission to bottleneck, bed-days by region |
| 2. Bottleneck Cost Analysis | Which bottleneck costs the most? | Causes ranked by bed-days or pounds, average wait, a breakdown by region and age |
| 3. Capacity Strain vs Delays | Does strain go with delay? | Strain against delayed bed-days, the same over time, strain by region and quarter |
| 4. Patient Risk Profiles | Who is at risk of what? | Pick a patient profile to see the chance of delay, expected cost and most likely cause |
| 5. GP Follow-up and Patient Experience | Does a late GP follow-up matter? | Readmission by days to follow-up, the gap by age or condition, tone of comments |

### Page 1: Impact Overview
![Page 1](powerbi/dashboard_screenshots/01_impact_overview.png)

### Page 2: Bottleneck Cost Analysis
![Page 2](powerbi/dashboard_screenshots/02_bottleneck_cost_analysis.png)

### Page 3: Capacity Strain vs Delays
![Page 3](powerbi/dashboard_screenshots/03_capacity_strain_vs_delays.png)

### Page 4: Patient Risk Profiles
![Page 4](powerbi/dashboard_screenshots/04_patient_risk_profiles.png)

### Page 5: GP Follow-up and Patient Experience
![Page 5](powerbi/dashboard_screenshots/05_gp_followup_and_patient_experience.png)

---

## Project structure

```text
nhs-discharge-bottleneck-intelligence/
│
├── README.md
├── requirements.txt
│
├── data/
│   ├── 01_raw_system_exports/
│   │   └── watch/
│   │       ├── inbox/
│   │       ├── processed/
│   │       └── rejected/
│   └── 02_dimension_tables_and_clean_facts/
│
├── generation_scripts/
│
├── notebooks/
│   └── NHS_DTOC_Phase2.ipynb
│
├── sql/
│   └── NHS_DTOC.sql
│
├── powerbi/
│   ├── NHS_DTOC.pbix
│   └── dashboard_screenshots/
│       ├── 01_impact_overview.png
│       ├── 02_bottleneck_cost_analysis.png
│       ├── 03_capacity_strain_vs_delays.png
│       ├── 04_patient_risk_profiles.png
│       └── 05_gp_followup_and_patient_experience.png
│
└── docs/
    ├── NHS_DTOC_Project_Report.pdf
    └── images/
```

---

## Key business insights

| Bottleneck | Bed-days lost | Share | Estimated cost |
|---|---|---|---|
| Social Care | 63,379 | 40% | £35.6 million |
| Community Health | 43,824 | 28% | £24.6 million |
| Hospital Internal | 25,729 | 16% | £14.5 million |
| Patient-Family | 18,270 | 12% | £10.3 million |
| Primary Care | 6,252 | 4% | £3.5 million |

- **Cost.** About 157,000 bed-days were lost to delay, worth **£88.4 million** at £562 a bed-day. About 70% of admissions (13,998 of 20,000) were delayed, and a delayed patient waited about 11 days on average.
- **Cause.** Social Care is the largest bottleneck at about 40% of lost bed-days. The wait is similar for every cause, so the ranking comes from how many patients each cause affects, not from how long each makes them wait.
- **Capacity.** Weeks with more social care strain also have more delayed bed-days (correlation 0.62), but only in the same week. One week later the link is close to zero.
- **Who is at risk.** The discharge pathway explains almost all of who is delayed, from about 21% on Pathway 0 to about 92% on Pathway 3. Hospital and region add almost nothing once the pathway is known.
- **GP follow-up.** Readmission within 30 days rises from **5.0%** when the GP follow-up happens within 2 days to **16.5%** when it takes 15 days or more (overall 9.3%). The gap is about 15 points for patients aged 75 and over and 5 to 6 points for those under 65.
- **Patient experience.** Delayed patients write far less positive comments (average -0.14 for Social Care delays) than patients who were not delayed (+0.52). A longer delay does not make the comments any less positive.

![SQL result: readmission rate by GP follow-up wait](docs/images/sql_readmission_by_gp_wait.png)

## Business recommendations

1. **Put social care capacity first.** It causes the most bed-days and its strain moves with delays in the same week.
2. **Treat community health as the second target.**
3. **Plan around the discharge pathway.** The pathway alone predicts delay as well as the full patient profile.
4. **Start the discharge plan on admission for older patients.**
5. **Book the GP follow-up early for the patients who gain most:** those aged 85 and over, and those with sepsis, cancer or COPD.
6. **Read patient comments alongside the numbers.**

To give a sense of scale, each 1% cut in social care delays frees about 634 bed-days, worth about £356,000 over the period. A 10% cut frees about 6,338 bed-days, worth about £3.56 million. These are examples of scale, not forecasts. A freed bed-day only turns into money if another patient uses the bed or the cost is not spent.

## Limitations

- **The data was generated and partly shaped on purpose.** The same-week link between strain and delay, the link between a patient's profile and the cause of their delay, and the tone of the comments were shaped on purpose (see [About the data](#about-the-data)). The results show that the method works, not how the real NHS performs.
- **Association, not cause.** Higher strain goes with more delay, and a later GP follow-up goes with more readmissions. The data does not show that one causes the other.
- **Flat cost.** Every bed-day is priced at £562. Real costs differ by ward, hospital and patient. Use the cost to compare causes, not as a budget.
- **The delayed share is high.** About 70% of admissions are delayed, which is higher than most real services would see.
- **Weak models.** The cause and readmission models give a hint, not a decision.
- **Sentiment tool.** Its labels match the reference labels about 60% of the time, and that figure is optimistic. It finds only 27% of negative comments with default settings, so negative comments may be under-counted.
- **Small data gaps.** Two views differ by 238 bed-days out of 157,216 (about 0.15%). Day 29 after discharge holds an unusual number of readmissions because longer return times were capped at 29 days. Admissions run only to mid-November 2024.
- **Regions.** The South West has no hospital in the data, so it says nothing about regional performance.

## Future improvements

- Run the same pipeline on real returns from a trust and its local authority, and compare the answers with this project.
- Test the time link over longer lags, and test whether strain in one week predicts delays in later weeks.
- Replace the flat cost with a cost for each pathway or ward.
- Replace the sentiment tool with a model checked against more labelled comments.

## Final summary

This project joins four systems that do not share data into one model and answers the five questions behind delayed discharges. In the data built for it, Social Care is the biggest bottleneck, the discharge pathway decides who waits, and a later GP follow-up goes with more readmissions. The SQL layer, Python pipeline (including a folder watcher), models and five-page Power BI dashboard work together from raw files to a finished report.

The full write-up, with the method, the data dictionary and the design choices, is in the [project report](docs/NHS_DTOC_Project_Report.pdf).

---

**Author:** Nwafor Franklin | [GitHub](https://github.com/fhranklyndre) | [LinkedIn](https://linkedin.com/in/nwaforfranklin100)
