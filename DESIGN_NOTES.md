# Design Notes

This document records the definitions and modelling decisions behind `saas_customer_analytics_v2_jobber.sql`. The business modelled is a subscription platform for home-service companies, with two revenue lines: subscription fees and a payments take rate. That structure drives most of the decisions below.

## Pricing and expansion

Three tiers (Core $49, Connect $129, Grow $249) include 1, 5, and 15 seats; extra seats cost $29 per user per month. Expansion therefore has two sources — plan upgrades and seat growth as a customer's crew expands. Modelling upgrades only would understate expansion for this business type.

## Trial funnel and CAC

All 600 customers enter a 14-day trial. Conversion rates differ by channel: Organic 45%, Referral 50%, Partner 40%, Paid Search 35%. Acquisition spend is incurred per trial, and paid CAC is total spend divided by conversions. Keeping conversion and channel cost separate prevents a single blended CAC from hiding which of the two is driving acquisition efficiency.

## Pauses versus churn

Landscaping and painting are seasonal: 30% of those customers pause from December to February and return in March. The MRR bridge therefore carries separate `paused` and `reactivation` components:

ending = starting + new + expansion + reactivation − contraction − paused − churned

Classification is behavioural, not label-based: a gap is a pause only when subscription months resume after it. A December–February gap with no return is churn. Without this separation, winter churn is overstated and March reactivations look like new growth.

## Downgrades

8% of customers downgrade one tier, so contraction is non-zero. The downgrade target is one tier below the plan held at the time of downgrade — a customer who upgraded from Core to Connect downgrades back to Core, not below their signup plan.

## Jobs funnel and payments

Quotes convert to won jobs, won jobs generate GMV, and payments processed through the platform earn a 3.1% take rate. Quote win rate and average job value differ by segment (HVAC has high job values; Cleaning has high volume), and GMV seasonality runs in opposite directions for Landscaping (summer peak) and Snow Removal (winter peak). Because payments are a material revenue line, LTV is reported both subscription-only and payments-inclusive; the subscription-only figure understates customer value and would distort channel CAC decisions.

## Active provider definitions

Two definitions are modelled: subscribed (an active subscription in the month) and transacting (at least one won job in the month). The gap between them measures paid-but-inactive accounts, and reporting only one definition would conceal that.

## Retention definitions

NRR excludes new-logo MRR:

(starting + expansion + reactivation − contraction − paused − churned) / starting

Ending MRR divided by starting MRR is MRR growth, not retention, because it includes acquisition. GRR removes expansion as well and is capped at 100%. The bridge components make both definitions computable without acquisition flattering retention.

## LTV

LTV is realised revenue per paid customer over the observed window. It is a floor, not a forecast: customers still active at Dec 2025 will contribute more. No predictive lifetime model is applied.

## Validation

Checks at the end of the script verify row counts (600 customers, 247 conversions, 24 months), grain uniqueness, absence of null or orphan keys, the bridge identity for every month, cohort-retention bounds, payments reconciliation, and segment seasonality direction. Verified on Snowflake on 2026-12-22; all checks pass.
