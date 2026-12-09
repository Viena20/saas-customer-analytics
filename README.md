# SaaS Customer Analytics Model

A subscription-analytics model for a fictional B2B SaaS selling to home-service businesses (plumbers, landscapers, painters). All data is synthetic, generated inside the SQL itself — 600 customers over 24 months, no external files.

## What's in here

- `saas_customer_analytics_v2_jobber.sql` — the current model. Three plans (Core/Connect/Grow at $49/$129/$249, seats 1/5/15 plus $29 per extra seat), a 14-day trial funnel with channel-level conversion, winter pauses for seasonal trades, downgrades, and a quotes → won → GMV → payments funnel at a 3.1% take rate.
- `SAAS_V2_JOBBER_GUIDE.md` — design notes and the run sheet (Chinese, my working notes).
- `saas_customer_analytics.sql` — v1, kept for the record. My first NRR formula in v1 was wrong: ending MRR over starting MRR, which smuggles new-logo revenue in and measures growth, not retention. v2 computes standard NRR (new logos excluded) and GRR alongside it.

## Metrics

MRR movement bridge (ending = starting + new + expansion + reactivation − contraction − paused − churned, reconciled monthly), logo and revenue churn, NRR/GRR, cohort retention, payments-inclusive LTV:CAC. LTV is realised, not predicted — a floor, not a fantasy.

## Verification status, honestly

The metric logic is validated in a local Python replica (the MRR bridge balances all 24 months) and the SQL parses cleanly. Running it end-to-end on Snowflake is the remaining verification step — the script ends with CHECK queries (bridge identity, grain uniqueness, payments reconciliation, seasonality) that have to come back clean before I call it verified. A 2026-12-08 review also fixed three defects in v2: downgrades could drop two tiers after an upgrade, the seasonal-pause guard hid genuine winter churn, and CHECK 5 didn't implement the monotonicity count its comment promised.

## Run it

Paste `saas_customer_analytics_v2_jobber.sql` into a Snowflake worksheet and Run All. It creates its own database objects and synthetic data; the CHECK section at the end is the acceptance test.

— Yuchen Zhang, Richmond BC · [viena20.github.io](https://viena20.github.io)
