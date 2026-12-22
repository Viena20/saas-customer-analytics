# SaaS Customer Analytics

A subscription-analytics model for a fictional B2B SaaS company selling to home-service businesses (plumbers, landscapers, HVAC, cleaning, painting, snow removal). All data is synthetic and generated inside the SQL: 600 customers over 24 months (Jan 2024 – Dec 2025), no external files.

## Model

`saas_customer_analytics_v2_jobber.sql` builds three layers in Snowflake (`SAAS_DB.RAW → MARTS → METRICS`):

- **Plans and pricing** — Core / Connect / Grow at $49 / $129 / $249 per month, with included seats (1 / 5 / 15) and $29 per extra seat, so expansion comes from seat growth as well as plan upgrades.
- **Trial funnel** — every customer starts with a 14-day trial; conversion varies by acquisition channel (Organic, Referral, Partner, Paid Search). Acquisition cost is spent per trial, so paid CAC is derived from trial-to-paid conversion.
- **Seasonal pauses** — landscaping and painting customers may pause over winter (Dec–Feb) and reactivate in March. A gap counts as a pause only if subscription months resume afterwards; a winter gap with no return is churn.
- **Downgrades** — contraction is modelled as a one-tier drop from the plan held at downgrade time.
- **Jobs funnel** — quotes → won jobs → GMV → payments processed → payments revenue at a 3.1% take rate. Total revenue is subscription plus payments.
- **Active providers** — modelled under two definitions, subscribed and transacting (at least one won job in the month), because the choice changes the conclusion.

`saas_customer_analytics.sql` is the earlier v1 model, kept for reference. `DESIGN_NOTES.md` documents the definitions and design decisions.

## Metrics

- Monthly MRR bridge: ending = starting + new + expansion + reactivation − contraction − paused − churned, reconciled every month.
- Logo churn and revenue churn.
- Net and gross revenue retention. NRR excludes new-logo MRR; GRR additionally excludes expansion and is capped at 100%.
- Cohort retention by signup month.
- LTV:CAC, subscription-only and payments-inclusive, overall and by segment. LTV is realised revenue per paid customer, not a forecast.

## Results (Snowflake run, 2026-12-22)

- 600 customers, 247 paid conversions, 24 months.
- Subscription LTV $1,679; payments-inclusive LTV $2,444; paid CAC $96; payments-inclusive LTV:CAC 25.45.
- Segment LTV:CAC (payments-inclusive) ranges from 33.03 (HVAC) to 17.39 (Painting).

## Validation

The script ends with CHECK queries that act as the acceptance test: row counts, grain uniqueness on (customer, month), null and orphan-key checks, the MRR bridge identity (zero differing months), cohort-retention bounds, payments reconciliation (revenue = processed × 3.1%), and seasonality direction by segment. All checks pass on Snowflake.

## Run

Paste `saas_customer_analytics_v2_jobber.sql` into a Snowflake worksheet and run all statements. It creates its own database, schemas, tables, and synthetic data.

— Yuchen Zhang, Richmond BC · [viena20.github.io](https://viena20.github.io)
