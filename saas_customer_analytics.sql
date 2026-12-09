-- ============================================================================
-- SaaS Customer Analytics — Snowflake portfolio project (synthetic data)
-- ============================================================================
-- WHAT THIS IS
--   A customer-analytics data model for a fictional B2B SaaS company that
--   sells to small home-service businesses (plumbers, landscapers, cleaners,
--   painters, HVAC — the kind of small operators who run their whole business off a phone). It answers the
--   questions a Senior BI Engineer is actually asked:
--     MRR / ARR — how much recurring revenue, and how is it moving?
--     Logo churn & revenue churn — are we losing customers, or revenue?
--     Net revenue retention — do existing customers grow or shrink?
--     Cohort retention — do newer customer cohorts stick better?
--     LTV : CAC — is the business acquiring customers profitably?
--
-- WHY I BUILT THIS
--   I kept hitting SaaS BI job posts asking for MRR, churn, NRR, cohort
--   work, and my resume had none of it. Reading about churn is not the
--   same as defining it in SQL and being wrong once. My first NRR formula
--   was wrong, by the way: ending/starting, which quietly includes new
--   customers and is really MRR growth. The version below excludes new
--   logos. I left the correction visible in the guide because hiding it
--   would teach me nothing.
--
-- DATA — SYNTHETIC, AND LABELLED AS SUCH
--   Real companies do not publish customer-level subscription data, so this
--   dataset is SIMULATED deterministically in SQL (no download needed, same
--   result on every run). Every assumption is stated in the comments and in
--   SAAS_CUSTOMER_ANALYTICS_GUIDE.md. Never present this as real company
--   data. What is real: the model, the metric definitions, the SQL, and
--   the validation logic — those are the skills being demonstrated.
--   Scale: 500 customers, 3 plans, 24 months (Jan 2024 – Dec 2025).
--   Assumptions: plan prices Starter $49 / Growth $129 / Scale $249 per
--   month; ~70% of customers are long-lived (13–24 months), ~30% churn
--   early (1–12 months); ~30% of eligible customers upgrade once, 3–11
--   months after signup, to the next plan up; acquisition costs by
--   channel (Organic $0, Referral ~$40–79, Partner ~$100–149, Paid
--   Search ~$150–249). SMB SaaS churn of ~5–8%/month is realistic for
--   small-business customers.
--
-- GRAIN & CONVENTIONS
--   fact_subscription_monthly: 1 row per (customer, month) while the
--   customer is active. A subscription covers months [start_month,
--   end_month): the end month is the FIRST month with no MRR, i.e. the
--   churn month. So a customer who churns in Mar 2025 has fact rows
--   through Feb 2025, and Mar 2025 records their churned MRR.
--   MRR movement (standard SaaS definitions):
--     new_mrr        — MRR from customers in their first month
--     expansion_mrr  — MRR gained when an existing customer upgrades
--     contraction_mrr— MRR lost when an existing customer downgrades
--                      (does not occur in this simulation: no downgrades)
--     churned_mrr    — MRR lost when a customer leaves
--     ending_mrr = starting_mrr + new + expansion - contraction - churned
--   CHECK 4 verifies that identity exactly, every month. If it is not 0,
--   the model is wrong — investigate, do not delete the check.
--
-- HOW TO RUN IT
--   In Snowsight, open a new SQL Worksheet, paste this file, run top to
--   bottom. Reuses warehouse LEARNING_WH (X-Small) — a few credits at most.
--   Every CHECK block states what to look for. When done, send back:
--   CHECK 1 counts, CHECK 4 (must be all 0), CHECK 6 output, and the
--   METRICS.MONTHLY_MRR + METRICS.LTV_CAC tables.
--
-- COST: X-Small warehouse, auto-suspend 60s. The whole script costs a few
--   Snowflake credits at most.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- PART 0 — WAREHOUSE, DATABASE, SCHEMAS (reuses LEARNING_WH from Sessions 1-2)
-- ----------------------------------------------------------------------------
USE WAREHOUSE LEARNING_WH;

CREATE DATABASE IF NOT EXISTS SAAS_DB;
CREATE SCHEMA IF NOT EXISTS SAAS_DB.RAW;
CREATE SCHEMA IF NOT EXISTS SAAS_DB.MARTS;
CREATE SCHEMA IF NOT EXISTS SAAS_DB.METRICS;

-- ----------------------------------------------------------------------------
-- PART 1 — RAW PLANS (3 rows, explicit — these are the product's price list)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.RAW.PLANS (
  plan_id       INTEGER,
  plan_name     STRING,
  monthly_price NUMBER(10,2)
);

INSERT INTO SAAS_DB.RAW.PLANS (plan_id, plan_name, monthly_price) VALUES
  (1, 'Starter',  49.00),
  (2, 'Growth',  129.00),
  (3, 'Scale',    249.00);

-- ----------------------------------------------------------------------------
-- PART 2 — RAW CUSTOMERS (500 rows, generated deterministically)
--   Determinism: every attribute derives from MOD(ABS(HASH(...)), n) on the
--   customer key, so the same 500 customers are produced on every run.
--   No RANDOM() without a seed, no CURRENT_DATE — the dataset is frozen.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.RAW.CUSTOMERS AS
WITH seq AS (
  SELECT 1000 + SEQ4() AS customer_id
  FROM TABLE(GENERATOR(ROWCOUNT => 500))
)
SELECT
  customer_id,
  CASE MOD(ABS(HASH(customer_id)), 5)
    WHEN 0 THEN 'Plumbing'
    WHEN 1 THEN 'Landscaping'
    WHEN 2 THEN 'Cleaning'
    WHEN 3 THEN 'Painting'
    ELSE 'HVAC'
  END AS segment,
  CASE MOD(ABS(HASH(customer_id * 7)), 4)
    WHEN 0 THEN 'Organic'
    WHEN 1 THEN 'Paid Search'
    WHEN 2 THEN 'Referral'
    ELSE 'Partner'
  END AS acquisition_channel,
  CASE MOD(ABS(HASH(customer_id * 7)), 4)
    WHEN 0 THEN 0
    WHEN 1 THEN 150 + MOD(ABS(HASH(customer_id * 11)), 100)
    WHEN 2 THEN  40 + MOD(ABS(HASH(customer_id * 11)), 40)
    ELSE        100 + MOD(ABS(HASH(customer_id * 11)), 50)
  END AS acquisition_cost_usd,
  DATEADD('day',
          MOD(ABS(HASH(customer_id * 17)), 28),
          DATEADD('month', MOD(ABS(HASH(customer_id * 13)), 24), DATE '2024-01-01')
  ) AS signup_date,
  CASE MOD(ABS(HASH(customer_id * 19)), 10)
    WHEN 0 THEN 1 WHEN 1 THEN 1 WHEN 2 THEN 1 WHEN 3 THEN 1 WHEN 4 THEN 1
    WHEN 5 THEN 2 WHEN 6 THEN 2 WHEN 7 THEN 2
    ELSE 3
  END AS initial_plan_id,
  CASE
    WHEN MOD(ABS(HASH(customer_id * 29)), 10) < 7
      THEN 13 + MOD(ABS(HASH(customer_id * 31)), 12)
    ELSE  1 + MOD(ABS(HASH(customer_id * 37)), 12)
  END AS lifetime_months,
  MOD(ABS(HASH(customer_id * 41)), 10) < 3 AS will_upgrade_flag,
  3 + MOD(ABS(HASH(customer_id * 43)), 9) AS upgrade_offset_months
FROM seq;

-- Business name, derived from segment + id (readable in spot-checks).
ALTER TABLE SAAS_DB.RAW.CUSTOMERS ADD COLUMN business_name STRING;
UPDATE SAAS_DB.RAW.CUSTOMERS
SET business_name = segment || ' Business ' || customer_id;

-- ----------------------------------------------------------------------------
-- PART 3 — RAW SUBSCRIPTIONS (one row per customer-plan period)
--   Initial row: signup -> LEAST(churn, upgrade, horizon). Upgrade row:
--   upgrade date -> churn date, one plan up. A customer has at most 2 rows.
--   end_date NULL means still active at the horizon (2026-01-01).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.RAW.SUBSCRIPTIONS AS
WITH c AS (
  SELECT
    customer_id,
    initial_plan_id,
    signup_date,
    DATEADD('month', lifetime_months, signup_date) AS churn_date,
    CASE WHEN will_upgrade_flag AND initial_plan_id < 3
         THEN DATEADD('month', upgrade_offset_months, signup_date)
    END AS upgrade_date
  FROM SAAS_DB.RAW.CUSTOMERS
),
initial_rows AS (
  SELECT
    customer_id,
    initial_plan_id AS plan_id,
    signup_date AS start_date,
    CASE
      WHEN LEAST(churn_date, COALESCE(upgrade_date, churn_date)) >= DATE '2026-01-01' THEN NULL
      ELSE LEAST(churn_date, COALESCE(upgrade_date, churn_date))
    END AS end_date,
    CASE
      WHEN LEAST(churn_date, COALESCE(upgrade_date, churn_date)) >= DATE '2026-01-01' THEN NULL
      WHEN upgrade_date IS NOT NULL AND upgrade_date < churn_date THEN 'upgrade'
      ELSE 'churn'
    END AS end_reason,
    FALSE AS is_upgrade
  FROM c
),
upgrade_rows AS (
  SELECT
    customer_id,
    initial_plan_id + 1 AS plan_id,
    upgrade_date AS start_date,
    CASE WHEN churn_date >= DATE '2026-01-01' THEN NULL ELSE churn_date END AS end_date,
    CASE WHEN churn_date >= DATE '2026-01-01' THEN NULL ELSE 'churn' END AS end_reason,
    TRUE AS is_upgrade
  FROM c
  WHERE upgrade_date IS NOT NULL
    AND upgrade_date < churn_date
    AND upgrade_date < DATE '2026-01-01'
),
all_rows AS (
  SELECT customer_id, plan_id, start_date, end_date, end_reason, is_upgrade FROM initial_rows
  UNION ALL
  SELECT customer_id, plan_id, start_date, end_date, end_reason, is_upgrade FROM upgrade_rows
)
SELECT
  ROW_NUMBER() OVER (ORDER BY customer_id, start_date) AS subscription_id,
  customer_id, plan_id, start_date, end_date, end_reason, is_upgrade
FROM all_rows;

-- ----------------------------------------------------------------------------
-- PART 4 — MARTS: DIMENSIONS
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.MARTS.DIM_CUSTOMER AS
SELECT
  customer_id,
  business_name,
  segment,
  acquisition_channel,
  acquisition_cost_usd,
  signup_date,
  DATE_TRUNC('month', signup_date) AS cohort_month,
  initial_plan_id,
  lifetime_months
FROM SAAS_DB.RAW.CUSTOMERS;

CREATE OR REPLACE TABLE SAAS_DB.MARTS.DIM_PLAN AS
SELECT plan_id, plan_name, monthly_price FROM SAAS_DB.RAW.PLANS;

-- Month spine: 24 months, Jan 2024 – Dec 2025.
CREATE OR REPLACE TABLE SAAS_DB.MARTS.DIM_DATE AS
SELECT
  DATEADD('month', SEQ4(), DATE '2024-01-01') AS month_start,
  LAST_DAY(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS month_end,
  YEAR(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS year,
  MONTH(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS month,
  MONTHNAME(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS month_name,
  QUARTER(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS quarter
FROM TABLE(GENERATOR(ROWCOUNT => 24));

-- ----------------------------------------------------------------------------
-- PART 5 — MARTS: FACT_SUBSCRIPTION_MONTHLY
--   Grain: 1 row per (customer, month) while active. mrr = plan price.
--   prev_mrr / next flag via window functions — the raw material for every
--   MRR-movement and churn calculation in Part 6.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY AS
WITH monthly AS (
  SELECT
    s.customer_id,
    d.month_start AS month,
    s.plan_id,
    p.monthly_price AS mrr,
    s.is_upgrade,
    (d.month_start = DATE_TRUNC('month', s.start_date)) AS is_first_month
  FROM SAAS_DB.RAW.SUBSCRIPTIONS s
  JOIN SAAS_DB.MARTS.DIM_DATE d
    ON d.month_start >= DATE_TRUNC('month', s.start_date)
   AND d.month_start < COALESCE(DATE_TRUNC('month', s.end_date), DATE '2026-01-01')
  JOIN SAAS_DB.MARTS.DIM_PLAN p
    ON p.plan_id = s.plan_id
)
SELECT
  customer_id,
  month,
  plan_id,
  mrr,
  is_upgrade,
  is_first_month,
  LAG(mrr) OVER (PARTITION BY customer_id ORDER BY month) AS prev_mrr,
  LEAD(month) OVER (PARTITION BY customer_id ORDER BY month) IS NULL AS is_last_month
FROM monthly;

-- ----------------------------------------------------------------------------
-- PART 6 — METRICS: MONTHLY MRR MOVEMENT
--   ending_mrr = starting_mrr + new + expansion - contraction - churned.
--   churned_mrr for month M = MRR of customers whose LAST active month was
--   M-1 (their next month is M, and they have no row there).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.METRICS.MONTHLY_MRR AS
WITH ending AS (
  SELECT month, SUM(mrr) AS ending_mrr, COUNT(DISTINCT customer_id) AS active_customers
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  GROUP BY month
),
new_mrr AS (
  SELECT month, SUM(mrr) AS new_mrr
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  WHERE prev_mrr IS NULL
  GROUP BY month
),
expansion AS (
  SELECT month, SUM(mrr - prev_mrr) AS expansion_mrr
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  WHERE prev_mrr IS NOT NULL AND mrr > prev_mrr
  GROUP BY month
),
contraction AS (
  SELECT month, SUM(prev_mrr - mrr) AS contraction_mrr
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  WHERE prev_mrr IS NOT NULL AND mrr < prev_mrr
  GROUP BY month
),
churned AS (
  SELECT DATEADD('month', 1, month) AS month, SUM(mrr) AS churned_mrr
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  WHERE is_last_month AND month < DATE '2025-12-01'
  GROUP BY DATEADD('month', 1, month)
),
joined AS (
  SELECT
    e.month,
    e.ending_mrr,
    e.active_customers,
    COALESCE(n.new_mrr, 0) AS new_mrr,
    COALESCE(x.expansion_mrr, 0) AS expansion_mrr,
    COALESCE(ct.contraction_mrr, 0) AS contraction_mrr,
    COALESCE(ch.churned_mrr, 0) AS churned_mrr
  FROM ending e
  LEFT JOIN new_mrr n     ON n.month = e.month
  LEFT JOIN expansion x   ON x.month = e.month
  LEFT JOIN contraction ct ON ct.month = e.month
  LEFT JOIN churned ch    ON ch.month = e.month
)
SELECT
  month,
  ending_mrr,
  LAG(ending_mrr) OVER (ORDER BY month) AS starting_mrr,
  active_customers,
  new_mrr,
  expansion_mrr,
  contraction_mrr,
  churned_mrr,
  new_mrr + expansion_mrr - contraction_mrr - churned_mrr AS net_new_mrr,
  ending_mrr * 12 AS arr
FROM joined;

-- ----------------------------------------------------------------------------
-- PART 7 — METRICS: CHURN RATES
--   logo_churn_rate    = customers churned in month / customers active at
--                        the START of the month (prior month's actives).
--   revenue_churn_rate = churned_mrr / starting_mrr.
--   First month (Jan 2024) has no prior month, so both are NULL there.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.METRICS.CHURN_RATES AS
WITH churned_logos AS (
  SELECT DATEADD('month', 1, month) AS month, COUNT(*) AS churned_logos
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  WHERE is_last_month AND month < DATE '2025-12-01'
  GROUP BY DATEADD('month', 1, month)
)
SELECT
  m.month,
  LAG(m.active_customers) OVER (ORDER BY m.month) AS active_at_start,
  COALESCE(c.churned_logos, 0) AS churned_logos,
  CASE WHEN LAG(m.active_customers) OVER (ORDER BY m.month) > 0
       THEN COALESCE(c.churned_logos, 0) * 1.0 / LAG(m.active_customers) OVER (ORDER BY m.month)
  END AS logo_churn_rate,
  CASE WHEN m.starting_mrr > 0
       THEN m.churned_mrr * 1.0 / m.starting_mrr
  END AS revenue_churn_rate,
  CASE WHEN m.starting_mrr > 0
       THEN (m.ending_mrr * 1.0 / m.starting_mrr)
  END AS net_revenue_retention
FROM SAAS_DB.METRICS.MONTHLY_MRR m
LEFT JOIN churned_logos c ON c.month = m.month;

-- ----------------------------------------------------------------------------
-- PART 8 — METRICS: COHORT RETENTION
--   cohort = signup month. retention = customers from the cohort still
--   active in a later month / cohort size. Only months >= cohort month.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.METRICS.COHORT_RETENTION AS
WITH cohorts AS (
  SELECT cohort_month, COUNT(*) AS cohort_size
  FROM SAAS_DB.MARTS.DIM_CUSTOMER
  GROUP BY cohort_month
),
active AS (
  SELECT
    c.cohort_month,
    f.month,
    DATEDIFF('month', c.cohort_month, f.month) AS months_since_signup,
    COUNT(DISTINCT f.customer_id) AS customers_active
  FROM SAAS_DB.MARTS.DIM_CUSTOMER c
  JOIN SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY f
    ON f.customer_id = c.customer_id
   AND f.month >= c.cohort_month
  GROUP BY c.cohort_month, f.month
)
SELECT
  a.cohort_month,
  a.month,
  a.months_since_signup,
  co.cohort_size,
  a.customers_active,
  a.customers_active * 1.0 / co.cohort_size AS retention_pct
FROM active a
JOIN cohorts co ON co.cohort_month = a.cohort_month;

-- ----------------------------------------------------------------------------
-- PART 9 — METRICS: LTV : CAC (one row — the headline unit-economics number)
--   LTV uses REALISED lifetime (months actually observed in the fact table,
--   which is censored: many customers are still active at Dec 2025), so it
--   is a floor, not a forecast. Say so in interviews. Blended CAC averages
--   acquisition cost over ALL customers (organic $0 included); paid CAC
--   averages only customers with cost > 0. The classic benchmark is
--   LTV:CAC > 3.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE TABLE SAAS_DB.METRICS.LTV_CAC AS
WITH realised AS (
  SELECT
    customer_id,
    COUNT(*) AS months_active,
    AVG(mrr) AS avg_mrr
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  GROUP BY customer_id
),
agg AS (
  SELECT
    (SELECT COUNT(*) FROM SAAS_DB.MARTS.DIM_CUSTOMER) AS total_customers,
    AVG(months_active) AS avg_lifetime_months_realised,
    AVG(avg_mrr) AS avg_mrr_per_customer_month,
    AVG(months_active) * AVG(avg_mrr) AS ltv_usd,
    (SELECT AVG(acquisition_cost_usd) FROM SAAS_DB.MARTS.DIM_CUSTOMER) AS blended_cac_usd,
    (SELECT AVG(acquisition_cost_usd) FROM SAAS_DB.MARTS.DIM_CUSTOMER WHERE acquisition_cost_usd > 0) AS paid_cac_usd
  FROM realised
)
SELECT
  total_customers,
  ROUND(avg_lifetime_months_realised, 2) AS avg_lifetime_months_realised,
  ROUND(avg_mrr_per_customer_month, 2) AS avg_mrr_per_customer_month,
  ROUND(ltv_usd, 2) AS ltv_usd,
  ROUND(blended_cac_usd, 2) AS blended_cac_usd,
  ROUND(paid_cac_usd, 2) AS paid_cac_usd,
  ROUND(ltv_usd / NULLIF(blended_cac_usd, 0), 2) AS ltv_to_blended_cac,
  ROUND(ltv_usd / NULLIF(paid_cac_usd, 0), 2) AS ltv_to_paid_cac
FROM agg;

-- ----------------------------------------------------------------------------
-- CHECK 1 — Row counts (structural: everything populated, no surprises).
--   EXPECTED: customers 500, plans 3, months 24, subscriptions > 500
--   (upgrades add rows), fact rows > 0 (roughly 500 customers x ~12-15
--   active months each, so several thousand).
-- ----------------------------------------------------------------------------
SELECT 'customers'     AS table_name, COUNT(*) AS n FROM SAAS_DB.MARTS.DIM_CUSTOMER
UNION ALL SELECT 'plans', COUNT(*) FROM SAAS_DB.MARTS.DIM_PLAN
UNION ALL SELECT 'months', COUNT(*) FROM SAAS_DB.MARTS.DIM_DATE
UNION ALL SELECT 'subscriptions', COUNT(*) FROM SAAS_DB.RAW.SUBSCRIPTIONS
UNION ALL SELECT 'fact_monthly', COUNT(*) FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
UNION ALL SELECT 'monthly_mrr', COUNT(*) FROM SAAS_DB.METRICS.MONTHLY_MRR
UNION ALL SELECT 'cohort_rows', COUNT(*) FROM SAAS_DB.METRICS.COHORT_RETENTION;

-- ----------------------------------------------------------------------------
-- CHECK 2 — Grain: (customer, month) unique in the fact table.
--   EXPECTED: 0.
-- ----------------------------------------------------------------------------
SELECT COUNT(*) AS duplicate_grain_rows
FROM (
  SELECT customer_id, month, COUNT(*) AS c
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  GROUP BY customer_id, month
  HAVING c > 1
);

-- ----------------------------------------------------------------------------
-- CHECK 3 — No null keys, no negative MRR, no orphan plans/customers.
--   EXPECTED: every query returns 0.
-- ----------------------------------------------------------------------------
SELECT COUNT(*) AS null_or_negative_rows
FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
WHERE customer_id IS NULL OR month IS NULL OR plan_id IS NULL
   OR mrr IS NULL OR mrr <= 0;

SELECT COUNT(*) AS orphan_plan_rows
FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY f
WHERE f.plan_id NOT IN (SELECT plan_id FROM SAAS_DB.MARTS.DIM_PLAN);

SELECT COUNT(*) AS orphan_customer_rows
FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY f
WHERE f.customer_id NOT IN (SELECT customer_id FROM SAAS_DB.MARTS.DIM_CUSTOMER);

-- ----------------------------------------------------------------------------
-- CHECK 4 — MRR reconciliation identity, every month (THE strong check).
--   ending_mrr must equal starting_mrr + new + expansion - contraction
--   - churned. EXPECTED: every row returns 0.00. A non-zero row means the
--   movement logic is wrong — investigate, do not delete the check.
--   (First month has no starting_mrr; treat it as 0.)
-- ----------------------------------------------------------------------------
SELECT
  month,
  ROUND(ending_mrr - (COALESCE(starting_mrr, 0) + net_new_mrr), 2) AS reconciliation_diff
FROM SAAS_DB.METRICS.MONTHLY_MRR
WHERE ABS(ending_mrr - (COALESCE(starting_mrr, 0) + net_new_mrr)) > 0.01
ORDER BY month;
-- EXPECTED: no rows returned.

-- ----------------------------------------------------------------------------
-- CHECK 5 — Cohort retention is a percentage and never increases within a
--   cohort (customers only leave; the active set can only shrink).
--   EXPECTED: 0 violations.
-- ----------------------------------------------------------------------------
SELECT COUNT(*) AS retention_violations
FROM (
  SELECT
    cohort_month,
    months_since_signup,
    retention_pct,
    LAG(retention_pct) OVER (PARTITION BY cohort_month ORDER BY months_since_signup) AS prev_retention
  FROM SAAS_DB.METRICS.COHORT_RETENTION
)
WHERE retention_pct < 0 OR retention_pct > 1
   OR (prev_retention IS NOT NULL AND retention_pct > prev_retention + 0.0001);

-- ----------------------------------------------------------------------------
-- CHECK 6 — Read the business: churn rates in a sane band, NRR, LTV:CAC.
--   EXPECTED: logo churn roughly 0.03–0.10 per month (SMB SaaS); NRR
--   around 0.95–1.10; LTV:CAC above 3 is the classic healthy benchmark.
-- ----------------------------------------------------------------------------
SELECT
  month,
  ROUND(logo_churn_rate, 4) AS logo_churn_rate,
  ROUND(revenue_churn_rate, 4) AS revenue_churn_rate,
  ROUND(net_revenue_retention, 4) AS net_revenue_retention
FROM SAAS_DB.METRICS.CHURN_RATES
WHERE month >= DATE '2025-01-01'
ORDER BY month;

SELECT * FROM SAAS_DB.METRICS.LTV_CAC;

SELECT
  month, ending_mrr, starting_mrr, new_mrr, expansion_mrr,
  contraction_mrr, churned_mrr, net_new_mrr, arr
FROM SAAS_DB.METRICS.MONTHLY_MRR
ORDER BY month;

-- ----------------------------------------------------------------------------
-- DONE.
-- Send back: CHECK 1 counts, CHECK 4 (must return no rows), CHECK 5 (0),
-- CHECK 6 output, and the MONTHLY_MRR + LTV_CAC tables above.
-- Then see SAAS_CUSTOMER_ANALYTICS_GUIDE.md for the design write-up,
-- interview talking points, and the resume bullet (add it ONLY after the
-- run is verified — never before).
-- ============================================================================
