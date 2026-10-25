-- Which product categories and regions generate the most revenue, and which have the worst satisfaction?
/*
    Hypothesis from bq1: crossing the promised date cost about 2 stars, so states with more late orders should score lower.

    What it tests
    - Low-rated states score badly mainly because more of their orders arrive late.
    Note: to see low-rated states check /analyses/bq2_region_revenue_satisfaction.sql

    Method: compare each state's gap to the national mean for all orders 
    and for on-time orders only. If a gap disappears among on-time orders, lateness accounts for it.

    Observations:
        - Two separate priors, each with its own mean: all orders (weight 895, mean 4.117) and on-time (weight 828, mean 4.291).
        - Gaps are measured against each version's own mean.
        - Both plain and Bayesian gaps are shown. Plain is the raw difference, Bayesian accounts for sample size, 
        and the difference between them shows how much the adjustment changed (AL: −0.35 plain vs −0.11 Bayesian).
        - Late rate among reviewed orders with a known delivery outcome.
        - Late rate is slightly understated, because late orders are reviewed less often.
*/
with reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
),
order_states as (
    select
        distinct o_items.order_id
        , dim_c.customer_state
        , dim_o.is_delayed
    from {{ ref('fact_order_items') }} as o_items
    inner join {{ ref('dim_orders') }} as dim_o
    on o_items.order_id = dim_o.order_id
    inner join {{ ref('dim_customers') }} as dim_c
    on dim_o.customer_key = dim_c.customer_key
    where dim_o.order_status not in ('canceled','unavailable')
),
state_satisfaction as (
    select
        os.customer_state
        , count(*) as reviewed_orders
        , sum(rpo.avg_review_score) as sum_of_scores
        , avg(rpo.avg_review_score) as plain_avg
        , avg((os.is_delayed)::int) * 100 as late_rate_orders
        , count(*) filter (where os.is_delayed is false) as on_time_reviewed_orders
        , sum(rpo.avg_review_score) filter (where os.is_delayed is false) as on_time_sum_of_scores
        , avg(rpo.avg_review_score) filter (where os.is_delayed is false) as on_time_plain_avg
    from order_states as os
    inner join reviews_per_order as rpo
    on os.order_id = rpo.order_id
    group by os.customer_state
),
priors as (
    select
        (percentile_cont(0.5) within group (order by reviewed_orders))::numeric as prior_weight
        , sum(sum_of_scores) / sum(reviewed_orders) as prior_mean
        , (percentile_cont(0.5) within group (order by on_time_reviewed_orders))::numeric as on_time_prior_weight
        , sum(on_time_sum_of_scores) / sum(on_time_reviewed_orders) as on_time_prior_mean
    from state_satisfaction
),
states_bayesian as (
    select
        ss.customer_state
        , (priors.prior_weight * priors.prior_mean + ss.sum_of_scores) / (priors.prior_weight + ss.reviewed_orders) as bayesian_avg
        , ss.plain_avg
        , ss.reviewed_orders
        , (priors.on_time_prior_weight * priors.on_time_prior_mean + ss.on_time_sum_of_scores) / (priors.on_time_prior_weight + ss.on_time_reviewed_orders) as on_time_bayesian_avg
        , ss.on_time_plain_avg
        , ss.on_time_reviewed_orders
        , priors.prior_mean
        , priors.on_time_prior_mean
        , ss.late_rate_orders
    from state_satisfaction as ss
    cross join priors
)
select
    customer_state
    , round(late_rate_orders,2) as late_rate_reviewed_orders
    , reviewed_orders
    , round(plain_avg - prior_mean,2) as plain_gap
    , round(bayesian_avg,2) as bayesian_avg
    , round(bayesian_avg - prior_mean,2) as bayesian_gap
    , on_time_reviewed_orders
    , round(on_time_plain_avg - on_time_prior_mean,2) as on_time_plain_gap
    , round(on_time_bayesian_avg,2) as on_time_bayesian_avg
    , round(on_time_bayesian_avg - on_time_prior_mean,2) as on_time_bayesian_gap
from states_bayesian as sb
order by bayesian_gap asc

/*
Findings:

    - Lateness accounts for nearly all of the gap: AL (−0.11 to 0.00), 
    SE, PI, CE, RJ (−0.20 to −0.04), MA.
    - Lateness accounts for only part of it: BA (−0.18 to −0.11, 
    the largest on-time gap in the country, on 2845 orders) 
    and PA (−0.13 to −0.07). Other factors affect these states, and the data doesn't show which ones.
    - 8 states with the largest gaps all have late rates of 10.7–20.8%, 
    against about 6–7% nationally, while SP, MG and PR are around 4%.

    Conclusion:
        - Most of the satisfaction differences between states come from how often their orders arrive late.

    Observations:
        - Association, not cause. On-time orders in a state could also differ in other ways (product mix, sellers).
        - RR (n=45) and AC (n=81) mostly reflect the mean after the Bayesian adjustment, so don't draw conclusions from them.
*/