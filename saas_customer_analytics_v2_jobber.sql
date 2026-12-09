-- SaaS Customer Analytics v2 — Jobber-style home-service SaaS (synthetic data)
-- Warehouse: LEARNING_WH | DB: SAAS_DB (RAW -> MARTS -> METRICS)
-- Deterministic HASH-based generation: reproducible across runs.
--
-- What makes this "Jobber-like" (vs v1):
--   Plans named Core / Connect / Grow with included seats + paid extra
--   seats ($29/user/mo) — expansion comes from seats AND plan upgrades.
--   14-day free trial funnel: CAC is spent per trial; paid CAC is derived
--   from trial->paid conversion by channel.
--   Seasonal businesses: Landscaping/Painting customers may PAUSE in winter
--   (Dec-Feb) and reactivate in March — the MRR bridge gains a
--   reactivation component. Snow Removal peaks in winter instead.
--   Downgrades exist (winter tier drops) so contraction is non-zero.
--   Jobs funnel: quotes -> won jobs -> GMV -> payments processed ->
--   payments revenue (take rate). Total revenue = subscription + payments.
--   "Active service provider" modelled under TWO definitions
--   (subscribed vs transacting) to show why the definition matters.
--   NRR/GRR use the standard definitions (exclude new-logo MRR).
--
-- Grain of FACT_SUBSCRIPTION_MONTHLY: 1 row per ACTIVE (customer_id, month).
-- Paused months have no row. Churn month M has no row; churned MRR is
-- attributed to M using the last active MRR from M-1.
-- MRR bridge identity (must hold every month):
--   ending = starting + new + expansion + reactivation - contraction - paused - churned

USE WAREHOUSE LEARNING_WH;

CREATE DATABASE IF NOT EXISTS SAAS_DB;
CREATE SCHEMA IF NOT EXISTS SAAS_DB.RAW;
CREATE SCHEMA IF NOT EXISTS SAAS_DB.MARTS;
CREATE SCHEMA IF NOT EXISTS SAAS_DB.METRICS;

-- Raw inputs: plans (Jobber-style tiers + seats), customers, trials,
-- subscriptions
CREATE OR REPLACE TABLE SAAS_DB.RAW.PLANS (
  plan_id          INTEGER,
  plan_name        STRING,
  monthly_price    NUMBER(10,2),   -- annual-billing monthly equivalent
  included_seats   INTEGER,
  extra_seat_price NUMBER(10,2)
);

INSERT INTO SAAS_DB.RAW.PLANS VALUES
  (1, 'Core',    49.00,  1, 29.00),
  (2, 'Connect', 129.00, 5, 29.00),
  (3, 'Grow',    249.00, 15, 29.00);

CREATE OR REPLACE TABLE SAAS_DB.RAW.CUSTOMERS AS
WITH seq AS (
  SELECT 1000 + SEQ4() AS customer_id
  FROM TABLE(GENERATOR(ROWCOUNT => 600))
),
base AS (
  SELECT
    customer_id,
    CASE
      WHEN MOD(ABS(HASH(customer_id || '_seg')), 100) < 22 THEN 'Landscaping'
      WHEN MOD(ABS(HASH(customer_id || '_seg')), 100) < 40 THEN 'Cleaning'
      WHEN MOD(ABS(HASH(customer_id || '_seg')), 100) < 58 THEN 'HVAC'
      WHEN MOD(ABS(HASH(customer_id || '_seg')), 100) < 74 THEN 'Plumbing'
      WHEN MOD(ABS(HASH(customer_id || '_seg')), 100) < 88 THEN 'Painting'
      ELSE 'Snow Removal'
    END AS segment,
    CASE
      WHEN MOD(ABS(HASH(customer_id || '_ch')), 100) < 35 THEN 'Organic'
      WHEN MOD(ABS(HASH(customer_id || '_ch')), 100) < 62 THEN 'Paid Search'
      WHEN MOD(ABS(HASH(customer_id || '_ch')), 100) < 82 THEN 'Referral'
      ELSE 'Partner'
    END AS acquisition_channel,
    DATEADD('day', MOD(ABS(HASH(customer_id || '_day')), 28),
      DATEADD('month', MOD(ABS(HASH(customer_id || '_mth')), 24), DATE '2024-01-01')) AS signup_date,
    CASE
      WHEN MOD(ABS(HASH(customer_id || '_plan')), 100) < 55 THEN 1
      WHEN MOD(ABS(HASH(customer_id || '_plan')), 100) < 88 THEN 2
      ELSE 3
    END AS initial_plan_id,
    -- crew size at signup (seats): solo operators to small crews
    1 + MOD(ABS(HASH(customer_id || '_crew')), 8) AS initial_seats,
    -- ~70% stick past 1 year, ~30% churn within the first 12 months
    CASE
      WHEN MOD(ABS(HASH(customer_id || '_life')), 10) < 7
        THEN 13 + MOD(ABS(HASH(customer_id || '_life_hi')), 12)
      ELSE 1 + MOD(ABS(HASH(customer_id || '_life_lo')), 12)
    END AS lifetime_months,
    MOD(ABS(HASH(customer_id || '_upg')), 100) < 28 AS will_upgrade_flag,
    3 + MOD(ABS(HASH(customer_id || '_upgm')), 9) AS upgrade_offset_months,
    -- ~8% downgrade one tier once (typically a winter cost cut)
    MOD(ABS(HASH(customer_id || '_down')), 100) < 8 AS will_downgrade_flag,
    10 + MOD(ABS(HASH(customer_id || '_downm')), 8) AS downgrade_offset_months,
    -- seasonal pause: outdoor trades may pause Dec-Feb
    MOD(ABS(HASH(customer_id || '_pause')), 100) < 30 AS seasonal_pause_flag
  FROM seq
)
SELECT
  customer_id,
  CASE MOD(ABS(HASH(customer_id || '_bn')), 6)
    WHEN 0 THEN 'Apex ' WHEN 1 THEN 'Northstar ' WHEN 2 THEN 'TrueNorth '
    WHEN 3 THEN 'Summit ' WHEN 4 THEN 'Reliable ' ELSE 'Premier '
  END || segment || ' #' || customer_id AS business_name,
  segment,
  acquisition_channel,
  -- marketing cost incurred per TRIAL (paid CAC is derived later)
  CASE acquisition_channel
    WHEN 'Organic'     THEN 0
    WHEN 'Referral'    THEN 20 + MOD(ABS(HASH(customer_id || '_cac')), 20)
    WHEN 'Partner'     THEN 45 + MOD(ABS(HASH(customer_id || '_cac')), 30)
    WHEN 'Paid Search' THEN 70 + MOD(ABS(HASH(customer_id || '_cac')), 50)
  END AS trial_acquisition_cost_usd,
  signup_date,
  initial_plan_id,
  initial_seats,
  lifetime_months,
  will_upgrade_flag,
  upgrade_offset_months,
  will_downgrade_flag,
  downgrade_offset_months,
  seasonal_pause_flag
FROM base;

-- Trial funnel: everyone starts a 14-day trial; conversion varies by channel.
CREATE OR REPLACE TABLE SAAS_DB.RAW.TRIALS AS
SELECT
  customer_id,
  signup_date AS trial_start_date,
  DATEADD('day', 14, signup_date) AS trial_end_date,
  CASE acquisition_channel
    WHEN 'Organic'     THEN MOD(ABS(HASH(customer_id || '_conv')), 100) < 45
    WHEN 'Referral'    THEN MOD(ABS(HASH(customer_id || '_conv')), 100) < 50
    WHEN 'Partner'     THEN MOD(ABS(HASH(customer_id || '_conv')), 100) < 40
    WHEN 'Paid Search' THEN MOD(ABS(HASH(customer_id || '_conv')), 100) < 35
  END AS converted_flag
FROM SAAS_DB.RAW.CUSTOMERS;

-- Subscriptions exist only for converted trials. Plan path per customer:
-- initial plan -> optional upgrade -> optional downgrade (one tier each),
-- all before churn and before the 2026-01-01 cutoff.
CREATE OR REPLACE TABLE SAAS_DB.RAW.SUBSCRIPTIONS AS
WITH c AS (
  SELECT
    cu.customer_id,
    cu.initial_plan_id,
    cu.signup_date,
    DATEADD('month', cu.lifetime_months, cu.signup_date) AS churn_date,
    CASE WHEN cu.will_upgrade_flag AND cu.initial_plan_id < 3
      THEN DATEADD('month', cu.upgrade_offset_months, cu.signup_date) END AS upgrade_date,
    CASE WHEN cu.will_downgrade_flag
      THEN DATEADD('month', cu.downgrade_offset_months, cu.signup_date) END AS downgrade_date
  FROM SAAS_DB.RAW.CUSTOMERS cu
  JOIN SAAS_DB.RAW.TRIALS t ON t.customer_id = cu.customer_id AND t.converted_flag
),
events AS (
  -- one row per plan-change event, then LEAD() builds the periods
  SELECT customer_id, signup_date AS event_date, initial_plan_id AS plan_id, 'start' AS event_type FROM c
  UNION ALL
  SELECT customer_id, upgrade_date, initial_plan_id + 1, 'upgrade' FROM c
   WHERE upgrade_date IS NOT NULL AND upgrade_date < churn_date AND upgrade_date < DATE '2026-01-01'
  UNION ALL
  -- Downgrade drops one tier from the plan held AT downgrade_date (an
  -- upgrade that already happened counts), not from the signup plan.
  -- A Core customer who upgraded to Connect downgrades back to Core.
  SELECT customer_id, downgrade_date,
    initial_plan_id
      + CASE WHEN upgrade_date IS NOT NULL AND upgrade_date < churn_date
               AND upgrade_date < DATE '2026-01-01' AND upgrade_date < downgrade_date
             THEN 1 ELSE 0 END
      - 1,
    'downgrade' FROM c
   WHERE downgrade_date IS NOT NULL AND downgrade_date < churn_date AND downgrade_date < DATE '2026-01-01'
     AND (upgrade_date IS NULL OR downgrade_date > upgrade_date)
     AND initial_plan_id
      + CASE WHEN upgrade_date IS NOT NULL AND upgrade_date < churn_date
               AND upgrade_date < DATE '2026-01-01' AND upgrade_date < downgrade_date
             THEN 1 ELSE 0 END > 1
),
periods AS (
  SELECT
    e.customer_id,
    e.plan_id,
    e.event_type,
    e.event_date AS start_date,
    LEAD(e.event_date) OVER (PARTITION BY e.customer_id ORDER BY e.event_date) AS next_event_date,
    c.churn_date
  FROM events e
  JOIN c ON c.customer_id = e.customer_id
)
SELECT
  ROW_NUMBER() OVER (ORDER BY customer_id, start_date) AS subscription_id,
  customer_id,
  plan_id,
  start_date,
  CASE
    WHEN LEAST(COALESCE(next_event_date, churn_date), churn_date) >= DATE '2026-01-01' THEN NULL
    ELSE LEAST(COALESCE(next_event_date, churn_date), churn_date)
  END AS end_date,
  CASE
    WHEN LEAST(COALESCE(next_event_date, churn_date), churn_date) >= DATE '2026-01-01' THEN NULL
    WHEN next_event_date IS NOT NULL AND next_event_date < churn_date THEN 'plan_change'
    ELSE 'churn'
  END AS end_reason,
  event_type
FROM periods;

-- Marts layer: dimensions, monthly subscription fact (with seats &
-- seasonal pauses), monthly jobs fact (quotes -> GMV -> payments)
CREATE OR REPLACE TABLE SAAS_DB.MARTS.DIM_CUSTOMER AS
SELECT
  cu.customer_id,
  cu.business_name,
  cu.segment,
  cu.acquisition_channel,
  cu.trial_acquisition_cost_usd,
  cu.signup_date,
  DATE_TRUNC('month', cu.signup_date) AS cohort_month,
  cu.initial_plan_id,
  cu.initial_seats,
  -- Generation attribute: drives pause construction in
  -- FACT_SUBSCRIPTION_MONTHLY. Metrics never read it directly —
  -- paused vs churned is classified from observed returns.
  -- (lifetime_months stays in RAW.CUSTOMERS only; nothing downstream
  -- of the dimension referenced it.)
  cu.seasonal_pause_flag,
  t.converted_flag
FROM SAAS_DB.RAW.CUSTOMERS cu
JOIN SAAS_DB.RAW.TRIALS t ON t.customer_id = cu.customer_id;

CREATE OR REPLACE TABLE SAAS_DB.MARTS.DIM_PLAN AS
SELECT plan_id, plan_name, monthly_price, included_seats, extra_seat_price
FROM SAAS_DB.RAW.PLANS;

CREATE OR REPLACE TABLE SAAS_DB.MARTS.DIM_DATE AS
SELECT
  DATEADD('month', SEQ4(), DATE '2024-01-01') AS month_start,
  LAST_DAY(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS month_end,
  YEAR(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS year,
  MONTH(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS month,
  MONTHNAME(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS month_name,
  QUARTER(DATEADD('month', SEQ4(), DATE '2024-01-01')) AS quarter
FROM TABLE(GENERATOR(ROWCOUNT => 24));

-- Subscription fact. Seats grow slowly with tenure (crew growth):
-- +1 seat every 6 months for customers with 3+ initial seats.
-- Seasonal pause: Landscaping/Painting pausers have NO row in Dec/Jan/Feb
-- (except their very first month if they signed up then).
CREATE OR REPLACE TABLE SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY AS
WITH active_months AS (
  SELECT
    s.customer_id,
    d.month_start AS month,
    s.plan_id,
    DATEDIFF('month', DATE_TRUNC('month', cu.signup_date), d.month_start) AS tenure_months,
    cu.initial_seats + CASE WHEN cu.initial_seats >= 3
      THEN FLOOR(DATEDIFF('month', DATE_TRUNC('month', cu.signup_date), d.month_start) / 6)
      ELSE 0 END AS seats
  FROM SAAS_DB.RAW.SUBSCRIPTIONS s
  JOIN SAAS_DB.MARTS.DIM_CUSTOMER cu ON cu.customer_id = s.customer_id
  JOIN SAAS_DB.MARTS.DIM_DATE d
    ON d.month_start >= DATE_TRUNC('month', s.start_date)
   AND d.month_start < COALESCE(DATE_TRUNC('month', s.end_date), DATE '2026-01-01')
  WHERE NOT (
    cu.seasonal_pause_flag
    AND cu.segment IN ('Landscaping', 'Painting')
    AND MONTH(d.month_start) IN (12, 1, 2)
    AND d.month_start > DATE_TRUNC('month', cu.signup_date)
  )
)
SELECT
  a.customer_id,
  a.month,
  a.plan_id,
  a.seats,
  p.monthly_price AS plan_mrr,
  GREATEST(a.seats - p.included_seats, 0) * p.extra_seat_price AS seat_mrr,
  p.monthly_price + GREATEST(a.seats - p.included_seats, 0) * p.extra_seat_price AS mrr,
  a.tenure_months
FROM active_months a
JOIN SAAS_DB.MARTS.DIM_PLAN p ON p.plan_id = a.plan_id;

-- Jobs fact: operational funnel per active customer-month.
-- Seasonality by segment; payments attach grows with tenure.
CREATE OR REPLACE TABLE SAAS_DB.MARTS.FACT_JOB_MONTHLY AS
WITH base AS (
  SELECT
    f.customer_id,
    f.month,
    cu.segment,
    f.tenure_months,
    CASE cu.segment
      WHEN 'HVAC' THEN 38 WHEN 'Plumbing' THEN 34 WHEN 'Landscaping' THEN 30
      WHEN 'Cleaning' THEN 55 WHEN 'Painting' THEN 16 ELSE 42
    END AS base_quotes,
    CASE cu.segment
      WHEN 'HVAC' THEN 0.55 WHEN 'Plumbing' THEN 0.60 WHEN 'Landscaping' THEN 0.45
      WHEN 'Cleaning' THEN 0.65 WHEN 'Painting' THEN 0.50 ELSE 0.70
    END AS quote_win_rate,
    CASE cu.segment
      WHEN 'HVAC' THEN 650 WHEN 'Plumbing' THEN 480 WHEN 'Landscaping' THEN 320
      WHEN 'Cleaning' THEN 180 WHEN 'Painting' THEN 900 ELSE 140
    END AS avg_job_value_usd,
    CASE
      WHEN cu.segment IN ('Landscaping', 'Painting') AND MONTH(f.month) IN (12, 1, 2) THEN 0.45
      WHEN cu.segment IN ('Landscaping', 'Painting') AND MONTH(f.month) IN (5, 6, 7, 8) THEN 1.35
      WHEN cu.segment = 'Snow Removal' AND MONTH(f.month) IN (12, 1, 2) THEN 1.60
      WHEN cu.segment = 'Snow Removal' AND MONTH(f.month) IN (6, 7, 8) THEN 0.25
      WHEN cu.segment = 'HVAC' AND MONTH(f.month) IN (6, 7, 12, 1) THEN 1.25
      ELSE 1.0
    END AS seasonal_factor
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY f
  JOIN SAAS_DB.MARTS.DIM_CUSTOMER cu ON cu.customer_id = f.customer_id
)
SELECT
  customer_id,
  month,
  segment,
  ROUND(base_quotes * seasonal_factor
        * (0.8 + MOD(ABS(HASH(customer_id || '_jobs_' || TO_VARCHAR(month, 'YYYY-MM'))), 40) / 100.0)) AS quotes_sent,
  ROUND(base_quotes * seasonal_factor
        * (0.8 + MOD(ABS(HASH(customer_id || '_jobs_' || TO_VARCHAR(month, 'YYYY-MM'))), 40) / 100.0)
        * quote_win_rate) AS jobs_won,
  ROUND(base_quotes * seasonal_factor
        * (0.8 + MOD(ABS(HASH(customer_id || '_jobs_' || TO_VARCHAR(month, 'YYYY-MM'))), 40) / 100.0)
        * quote_win_rate) * avg_job_value_usd AS gmv_usd,
  LEAST(0.20 + tenure_months * 0.02, 0.60) AS payments_attach_rate,
  ROUND(base_quotes * seasonal_factor
        * (0.8 + MOD(ABS(HASH(customer_id || '_jobs_' || TO_VARCHAR(month, 'YYYY-MM'))), 40) / 100.0)
        * quote_win_rate) * avg_job_value_usd
        * LEAST(0.20 + tenure_months * 0.02, 0.60) AS payments_processed_usd,
  ROUND(base_quotes * seasonal_factor
        * (0.8 + MOD(ABS(HASH(customer_id || '_jobs_' || TO_VARCHAR(month, 'YYYY-MM'))), 40) / 100.0)
        * quote_win_rate) * avg_job_value_usd
        * LEAST(0.20 + tenure_months * 0.02, 0.60) * 0.031 AS payments_revenue_usd
FROM base;

-- Metrics layer
-- Per-customer month classification via calendar self-join.
-- Every customer-month transition lands in exactly one bucket, which is what
-- makes the bridge identity hold by construction.
CREATE OR REPLACE TABLE SAAS_DB.METRICS.MONTHLY_MRR AS
WITH classified AS (
  SELECT
    f.customer_id,
    f.month,
    f.mrr,
    p.mrr AS prev_cal_mrr,
    EXISTS (SELECT 1 FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY e
            WHERE e.customer_id = f.customer_id AND e.month < f.month) AS ever_before
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY f
  LEFT JOIN SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY p
    ON p.customer_id = f.customer_id
   AND p.month = DATEADD('month', -1, f.month)
),
exits AS (
  -- Customers active in month M-1 but absent in M: paused vs churned.
  -- A gap counts as paused ONLY if a later subscription month exists
  -- (they actually returned). A Dec-Feb gap by a Landscaping/Painting
  -- customer with no return is churn, not a pause — otherwise every
  -- winter churn in those segments would be laundered into "paused"
  -- and March would flatter reactivation. Classification uses observed
  -- behaviour, never the generator's seasonal_pause_flag.
  SELECT
    DATEADD('month', 1, f.month) AS month,
    SUM(CASE WHEN returns_later THEN f.mrr ELSE 0 END) AS paused_mrr,
    SUM(CASE WHEN returns_later THEN 0 ELSE f.mrr END) AS churned_mrr,
    SUM(CASE WHEN returns_later THEN 0 ELSE 1 END) AS churned_logos
  FROM (
    SELECT
      f.*,
      EXISTS (SELECT 1 FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY l
              WHERE l.customer_id = f.customer_id AND l.month > f.month) AS returns_later
    FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY f
    WHERE NOT EXISTS (SELECT 1 FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY n
                      WHERE n.customer_id = f.customer_id
                        AND n.month = DATEADD('month', 1, f.month))
      AND f.month < DATE '2025-12-01'
  ) f
  GROUP BY DATEADD('month', 1, f.month)
),
bridge AS (
  SELECT
    c.month,
    SUM(c.mrr) AS ending_mrr,
    COUNT(*) AS active_customers,
    SUM(CASE WHEN NOT c.ever_before THEN c.mrr ELSE 0 END) AS new_mrr,
    SUM(CASE WHEN c.ever_before AND c.prev_cal_mrr IS NULL THEN c.mrr ELSE 0 END) AS reactivation_mrr,
    SUM(CASE WHEN c.prev_cal_mrr IS NOT NULL AND c.mrr > c.prev_cal_mrr THEN c.mrr - c.prev_cal_mrr ELSE 0 END) AS expansion_mrr,
    SUM(CASE WHEN c.prev_cal_mrr IS NOT NULL AND c.mrr < c.prev_cal_mrr THEN c.prev_cal_mrr - c.mrr ELSE 0 END) AS contraction_mrr
  FROM classified c
  GROUP BY c.month
)
SELECT
  b.month,
  b.ending_mrr,
  LAG(b.ending_mrr) OVER (ORDER BY b.month) AS starting_mrr,
  b.active_customers,
  b.new_mrr,
  b.expansion_mrr,
  b.reactivation_mrr,
  b.contraction_mrr,
  COALESCE(e.paused_mrr, 0) AS paused_mrr,
  COALESCE(e.churned_mrr, 0) AS churned_mrr,
  COALESCE(e.churned_logos, 0) AS churned_logos,
  b.new_mrr + b.expansion_mrr + b.reactivation_mrr
    - b.contraction_mrr - COALESCE(e.paused_mrr, 0) - COALESCE(e.churned_mrr, 0) AS net_new_mrr,
  b.ending_mrr * 12 AS arr
FROM bridge b
LEFT JOIN exits e ON e.month = b.month;

-- Standard definitions: NRR/GRR exclude new-logo MRR.
-- NRR includes expansion + reactivation; GRR caps at 100% (no expansion).
CREATE OR REPLACE TABLE SAAS_DB.METRICS.CHURN_RATES AS
SELECT
  month,
  LAG(active_customers) OVER (ORDER BY month) AS active_at_start,
  churned_logos,
  CASE WHEN LAG(active_customers) OVER (ORDER BY month) > 0
    THEN churned_logos * 1.0 / LAG(active_customers) OVER (ORDER BY month) END AS logo_churn_rate,
  CASE WHEN starting_mrr > 0 THEN churned_mrr * 1.0 / starting_mrr END AS revenue_churn_rate,
  CASE WHEN starting_mrr > 0
    THEN (starting_mrr - contraction_mrr - paused_mrr - churned_mrr) * 1.0 / starting_mrr END AS gross_revenue_retention,
  CASE WHEN starting_mrr > 0
    THEN (starting_mrr + expansion_mrr + reactivation_mrr - contraction_mrr - paused_mrr - churned_mrr) * 1.0 / starting_mrr END AS net_revenue_retention
FROM SAAS_DB.METRICS.MONTHLY_MRR;

-- "Active service provider" under two definitions.
CREATE OR REPLACE TABLE SAAS_DB.METRICS.ACTIVE_PROVIDERS AS
SELECT
  m.month,
  m.active_customers AS subscribed_active,
  COUNT(DISTINCT CASE WHEN j.jobs_won > 0 THEN j.customer_id END) AS transacting_active,
  COUNT(DISTINCT CASE WHEN j.jobs_won > 0 THEN j.customer_id END) * 1.0 / m.active_customers AS transacting_share
FROM SAAS_DB.METRICS.MONTHLY_MRR m
LEFT JOIN SAAS_DB.MARTS.FACT_JOB_MONTHLY j ON j.month = m.month
GROUP BY m.month, m.active_customers;

CREATE OR REPLACE TABLE SAAS_DB.METRICS.MONTHLY_GMV AS
SELECT
  j.month,
  SUM(j.quotes_sent) AS quotes_sent,
  SUM(j.jobs_won) AS jobs_won,
  SUM(j.jobs_won) * 1.0 / NULLIF(SUM(j.quotes_sent), 0) AS quote_win_rate,
  SUM(j.gmv_usd) AS gmv_usd,
  SUM(j.payments_processed_usd) AS payments_processed_usd,
  SUM(j.payments_revenue_usd) AS payments_revenue_usd,
  m.ending_mrr AS subscription_mrr,
  m.ending_mrr + SUM(j.payments_revenue_usd) AS total_revenue_usd
FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY j
JOIN SAAS_DB.METRICS.MONTHLY_MRR m ON m.month = j.month
GROUP BY j.month, m.ending_mrr;

CREATE OR REPLACE TABLE SAAS_DB.METRICS.TRIAL_CONVERSION AS
SELECT
  cu.acquisition_channel,
  COUNT(*) AS trials,
  SUM(CASE WHEN cu.converted_flag THEN 1 ELSE 0 END) AS converted,
  SUM(CASE WHEN cu.converted_flag THEN 1 ELSE 0 END) * 1.0 / COUNT(*) AS conversion_rate,
  SUM(cu.trial_acquisition_cost_usd) AS total_spend_usd,
  SUM(cu.trial_acquisition_cost_usd) * 1.0
    / NULLIF(SUM(CASE WHEN cu.converted_flag THEN 1 ELSE 0 END), 0) AS paid_cac_usd
FROM SAAS_DB.MARTS.DIM_CUSTOMER cu
GROUP BY cu.acquisition_channel;

-- Converted (paid) customers only; unconverted trials never enter a cohort.
CREATE OR REPLACE TABLE SAAS_DB.METRICS.COHORT_RETENTION AS
WITH cohorts AS (
  SELECT cohort_month, COUNT(*) AS cohort_size
  FROM SAAS_DB.MARTS.DIM_CUSTOMER
  WHERE converted_flag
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
    ON f.customer_id = c.customer_id AND f.month >= c.cohort_month
  WHERE c.converted_flag
  GROUP BY c.cohort_month, f.month
)
SELECT
  a.cohort_month, a.month, a.months_since_signup, co.cohort_size,
  a.customers_active,
  a.customers_active * 1.0 / co.cohort_size AS retention_pct
FROM active a
JOIN cohorts co ON co.cohort_month = a.cohort_month;

-- Realised LTV (right-censored for still-active accounts) per segment.
-- LTV = realised subscription revenue per paid customer; a payments-inclusive
-- variant adds payments revenue, which is how a Jobber-style business
-- actually monetises. CAC = trial spend / converted customers.
CREATE OR REPLACE TABLE SAAS_DB.METRICS.SEGMENT_LTV_CAC AS
WITH rev AS (
  SELECT
    cu.segment,
    COUNT(DISTINCT f.customer_id) AS paid_customers,
    SUM(f.mrr) AS subscription_revenue,
    SUM(f.mrr) * 1.0 / COUNT(DISTINCT f.customer_id) AS ltv_subscription_usd
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY f
  JOIN SAAS_DB.MARTS.DIM_CUSTOMER cu ON cu.customer_id = f.customer_id
  GROUP BY cu.segment
),
pay AS (
  SELECT cu.segment, SUM(j.payments_revenue_usd) AS payments_revenue
  FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY j
  JOIN SAAS_DB.MARTS.DIM_CUSTOMER cu ON cu.customer_id = j.customer_id
  GROUP BY cu.segment
),
cac AS (
  SELECT
    segment,
    SUM(trial_acquisition_cost_usd) * 1.0
      / NULLIF(SUM(CASE WHEN converted_flag THEN 1 ELSE 0 END), 0) AS paid_cac_usd
  FROM SAAS_DB.MARTS.DIM_CUSTOMER
  GROUP BY segment
)
SELECT
  r.segment,
  r.paid_customers,
  ROUND(r.ltv_subscription_usd, 2) AS ltv_subscription_usd,
  ROUND((r.subscription_revenue + COALESCE(p.payments_revenue, 0)) / r.paid_customers, 2) AS ltv_incl_payments_usd,
  ROUND(c.paid_cac_usd, 2) AS paid_cac_usd,
  ROUND(r.ltv_subscription_usd / NULLIF(c.paid_cac_usd, 0), 2) AS ltv_to_cac_subscription,
  ROUND(((r.subscription_revenue + COALESCE(p.payments_revenue, 0)) / r.paid_customers)
        / NULLIF(c.paid_cac_usd, 0), 2) AS ltv_to_cac_incl_payments
FROM rev r
LEFT JOIN pay p ON p.segment = r.segment
JOIN cac c ON c.segment = r.segment;

CREATE OR REPLACE TABLE SAAS_DB.METRICS.LTV_CAC AS
WITH rev AS (
  SELECT
    COUNT(DISTINCT customer_id) AS paid_customers,
    SUM(mrr) AS subscription_revenue,
    AVG(months_active) AS avg_lifetime_months_realised
  FROM (
    SELECT customer_id, SUM(mrr) AS mrr, COUNT(*) AS months_active
    FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
    GROUP BY customer_id
  )
),
pay AS (SELECT SUM(payments_revenue_usd) AS payments_revenue FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY),
spend AS (
  SELECT
    SUM(trial_acquisition_cost_usd) AS total_spend,
    SUM(CASE WHEN converted_flag THEN 1 ELSE 0 END) AS converted
  FROM SAAS_DB.MARTS.DIM_CUSTOMER
)
SELECT
  r.paid_customers,
  ROUND(r.avg_lifetime_months_realised, 2) AS avg_lifetime_months_realised,
  ROUND(r.subscription_revenue / r.paid_customers, 2) AS ltv_subscription_usd,
  ROUND((r.subscription_revenue + p.payments_revenue) / r.paid_customers, 2) AS ltv_incl_payments_usd,
  ROUND(s.total_spend / NULLIF(s.converted, 0), 2) AS paid_cac_usd,
  ROUND((r.subscription_revenue / r.paid_customers) / NULLIF(s.total_spend / NULLIF(s.converted, 0), 0), 2) AS ltv_to_cac_subscription,
  ROUND(((r.subscription_revenue + p.payments_revenue) / r.paid_customers) / NULLIF(s.total_spend / NULLIF(s.converted, 0), 0), 2) AS ltv_to_cac_incl_payments
FROM rev r, pay p, spend s;

-- Sanity & reconciliation checks
-- CHECK 1: row counts (expect customers 600, plans 3, months 24,
-- subscriptions > converted customers, fact rows > 0, monthly_mrr 24)
SELECT 'customers'     AS table_name, COUNT(*) AS n FROM SAAS_DB.MARTS.DIM_CUSTOMER
UNION ALL SELECT 'converted',     COUNT(*) FROM SAAS_DB.MARTS.DIM_CUSTOMER WHERE converted_flag
UNION ALL SELECT 'plans',         COUNT(*) FROM SAAS_DB.MARTS.DIM_PLAN
UNION ALL SELECT 'months',        COUNT(*) FROM SAAS_DB.MARTS.DIM_DATE
UNION ALL SELECT 'subscriptions', COUNT(*) FROM SAAS_DB.RAW.SUBSCRIPTIONS
UNION ALL SELECT 'fact_monthly',  COUNT(*) FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
UNION ALL SELECT 'fact_jobs',     COUNT(*) FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY
UNION ALL SELECT 'monthly_mrr',   COUNT(*) FROM SAAS_DB.METRICS.MONTHLY_MRR
UNION ALL SELECT 'cohort_rows',   COUNT(*) FROM SAAS_DB.METRICS.COHORT_RETENTION;

-- CHECK 2: grain uniqueness on (customer_id, month) -> expect 0
SELECT COUNT(*) AS duplicate_grain_rows
FROM (
  SELECT customer_id, month, COUNT(*) AS c
  FROM SAAS_DB.MARTS.FACT_SUBSCRIPTION_MONTHLY
  GROUP BY customer_id, month
  HAVING c > 1
);

-- CHECK 3: null / non-positive MRR / orphan FKs -> expect 0 on all three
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

-- CHECK 4 (strongest): MRR bridge identity with pauses & reactivations
-- ending - (starting + net_new) -> expect NO rows
SELECT
  month,
  ROUND(ending_mrr - (COALESCE(starting_mrr, 0) + net_new_mrr), 2) AS reconciliation_diff
FROM SAAS_DB.METRICS.MONTHLY_MRR
WHERE ABS(ending_mrr - (COALESCE(starting_mrr, 0) + net_new_mrr)) > 0.01
ORDER BY month;

-- CHECK 5: cohort retention bounds -> expect 0 rows outside [0,1]
SELECT COUNT(*) AS retention_violations
FROM SAAS_DB.METRICS.COHORT_RETENTION
WHERE retention_pct < 0 OR retention_pct > 1;

-- CHECK 5b: retention monotonicity (informational, not a gate).
-- Pausers returning in March legitimately raise a cohort's retention,
-- so increases are expected — but they should concentrate in March.
-- An increase in any other month would mean the cohort math is wrong.
SELECT
  COUNT(*) AS retention_increases,
  SUM(CASE WHEN MONTH(month) = 3 THEN 1 ELSE 0 END) AS increases_in_march
FROM (
  SELECT
    cohort_month, month, months_since_signup, retention_pct,
    LAG(retention_pct) OVER (PARTITION BY cohort_month ORDER BY months_since_signup) AS prev_retention
  FROM SAAS_DB.METRICS.COHORT_RETENTION
)
WHERE prev_retention IS NOT NULL AND retention_pct > prev_retention;

-- CHECK 6: payments reconciliation -> expect 0
SELECT COUNT(*) AS payments_mismatch_rows
FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY
WHERE ABS(payments_revenue_usd - payments_processed_usd * 0.031) > 0.02;

-- CHECK 7: seasonality sanity -> expect landscaping_gmv_jul_gt_jan = TRUE,
-- snow_gmv_jan_gt_jul = TRUE
SELECT
  (SELECT SUM(gmv_usd) FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY
    WHERE segment = 'Landscaping' AND month = DATE '2025-07-01')
  >
  (SELECT SUM(gmv_usd) FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY
    WHERE segment = 'Landscaping' AND month = DATE '2025-01-01') AS landscaping_gmv_jul_gt_jan,
  (SELECT SUM(gmv_usd) FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY
    WHERE segment = 'Snow Removal' AND month = DATE '2025-01-01')
  >
  (SELECT SUM(gmv_usd) FROM SAAS_DB.MARTS.FACT_JOB_MONTHLY
    WHERE segment = 'Snow Removal' AND month = DATE '2025-07-01') AS snow_gmv_jan_gt_jul;

-- CHECK 8: trial conversion bounds -> expect all rates in (0,1),
-- paid CAC highest for Paid Search
SELECT * FROM SAAS_DB.METRICS.TRIAL_CONVERSION ORDER BY conversion_rate DESC;

-- Readouts
SELECT
  month, ROUND(logo_churn_rate, 4) AS logo_churn_rate,
  ROUND(revenue_churn_rate, 4) AS revenue_churn_rate,
  ROUND(gross_revenue_retention, 4) AS grr,
  ROUND(net_revenue_retention, 4) AS nrr
FROM SAAS_DB.METRICS.CHURN_RATES
WHERE month >= DATE '2025-01-01'
ORDER BY month;

SELECT * FROM SAAS_DB.METRICS.LTV_CAC;
SELECT * FROM SAAS_DB.METRICS.SEGMENT_LTV_CAC ORDER BY ltv_to_cac_incl_payments DESC;

SELECT month, subscribed_active, transacting_active, ROUND(transacting_share, 3) AS transacting_share
FROM SAAS_DB.METRICS.ACTIVE_PROVIDERS ORDER BY month;

SELECT
  month, ending_mrr, starting_mrr, new_mrr, expansion_mrr, reactivation_mrr,
  contraction_mrr, paused_mrr, churned_mrr, net_new_mrr, arr
FROM SAAS_DB.METRICS.MONTHLY_MRR
ORDER BY month;

SELECT month, quotes_sent, jobs_won, ROUND(quote_win_rate, 3) AS quote_win_rate,
  gmv_usd, payments_revenue_usd, total_revenue_usd
FROM SAAS_DB.METRICS.MONTHLY_GMV
ORDER BY month;
