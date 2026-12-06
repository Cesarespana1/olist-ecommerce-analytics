/*
    State-level reporting table for the Power BI business question 2 page.
    Same logic as analyses/bq2_region_revenue_satisfaction.sql; findings live there.

    One row per customer state. GMV = sum(price), freight shown separately.
    Satisfaction is a Bayesian average at order grain. The ranks are computed over all states
    and do not recalculate under Power BI filters.

    Lateness check columns (same logic as analyses/bq2_region_lateness_check.sql): each state's
    Bayesian gap to the national mean, for all reviewed orders and for on-time orders only.
    Each version has its own prior (all orders: median weight + mean; on-time: same, on on-time orders),
    and each gap is measured against its own mean. If a gap shrinks to ~0 on on-time orders,
    lateness accounts for it.
*/

with state_totals as (
    select
        dim_c.customer_state
        , sum(foi.price) as gmv
        , count(distinct foi.order_id) as order_count
        , count(*) as item_count
        , sum(foi.freight_value) as total_freight_value
    from {{ ref('dim_orders') }} as dim_o
    inner join {{ ref('fact_order_items') }} as foi
    on dim_o.order_id = foi.order_id
    inner join {{ ref('dim_customers') }} as dim_c
    on dim_o.customer_key = dim_c.customer_key
    where dim_o.order_status not in ('canceled', 'unavailable')
    group by dim_c.customer_state
),
reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
),
order_states as (
    select distinct
        foi.order_id
        , dim_c.customer_state
        , dim_o.is_delayed
    from {{ ref('fact_order_items') }} as foi
    inner join {{ ref('dim_orders') }} as dim_o
    on foi.order_id = dim_o.order_id
    inner join {{ ref('dim_customers') }} as dim_c
    on dim_o.customer_key = dim_c.customer_key
    where dim_o.order_status not in ('canceled', 'unavailable')
),
state_satisfaction as (
    select
        os.customer_state
        , count(*) as reviewed_orders
        , sum(rpo.avg_review_score) as sum_of_scores
        , avg(rpo.avg_review_score) as plain_avg_score
        -- late rate among reviewed orders with a known delivery outcome (null is_delayed is ignored)
        , avg(os.is_delayed::int) * 100 as late_rate_pct
        , count(*) filter (where os.is_delayed is false) as on_time_reviewed_orders
        , sum(rpo.avg_review_score) filter (where os.is_delayed is false) as on_time_sum_of_scores
    from order_states as os
    inner join reviews_per_order as rpo
    on os.order_id = rpo.order_id
    group by os.customer_state
),
priors as (
    -- weight = median reviewed orders per state, mean = overall score at order grain
    -- on-time prior: the same, computed on on-time orders only
    select
        (percentile_cont(0.5) within group (order by reviewed_orders))::numeric as prior_weight
        , sum(sum_of_scores) / sum(reviewed_orders) as prior_mean
        , (percentile_cont(0.5) within group (order by on_time_reviewed_orders))::numeric as on_time_prior_weight
        , sum(on_time_sum_of_scores) / sum(on_time_reviewed_orders) as on_time_prior_mean
    from state_satisfaction
),
state_bayesian as (
    select
        ss.customer_state
        , ss.reviewed_orders
        , ss.plain_avg_score
        , ss.late_rate_pct
        , ss.on_time_reviewed_orders
        , (p.prior_weight * p.prior_mean + ss.sum_of_scores) / (p.prior_weight + ss.reviewed_orders) as bayesian_score
        , (p.on_time_prior_weight * p.on_time_prior_mean + ss.on_time_sum_of_scores)
            / (p.on_time_prior_weight + ss.on_time_reviewed_orders) as on_time_bayesian_score
        , p.prior_mean
        , p.on_time_prior_mean
    from state_satisfaction as ss
    cross join priors as p
)
select
    st.customer_state
    , rank() over (order by st.gmv desc) as gmv_rank
    , st.gmv
    , st.gmv * 100.0 / sum(st.gmv) over () as pct_of_total_gmv
    , st.order_count
    , st.item_count
    , st.total_freight_value
    , rank() over (order by sb.bayesian_score asc) as worst_satisfaction_rank
    , sb.bayesian_score
    , sb.plain_avg_score
    , sb.reviewed_orders
    -- lateness check
    , sb.late_rate_pct
    , sb.bayesian_score - sb.prior_mean as bayesian_gap
    , sb.on_time_reviewed_orders
    , sb.on_time_bayesian_score
    , sb.on_time_bayesian_score - sb.on_time_prior_mean as on_time_bayesian_gap
from state_totals as st
left join state_bayesian as sb
on st.customer_state = sb.customer_state
