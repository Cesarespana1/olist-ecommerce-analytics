-- Which product categories and regions generate the most revenue, and which have the worst satisfaction?
/* 
    Note: check bq2_category_revenue_satisfaction.sql for the same analysis by category.

    This analysis will be based on customer state, where the demand is.

    - Revenue = GMV (sum(price)), Olist dataset doesn't provide their fees and how they split the payment with sellers.
    - Freight_value is excluded from gmv and it's shown separately, because it means shipping cost and distance, not product demand.
    - Revenue comes from fact_order_items because payments are per order.

Scope
    - Status filter: everything except canceled or unavailable, applied same filter in both branches
    so both rankings have the same orders.
    - Both branches start from fact_order_items, so the 8 orders with no items are excluded from both.

Grain
    - Revenue: 112,101 item rows from 98,199 orders (price is recorded per item). 
    - Satisfaction: 97,467 of those orders have a review (732 don't). Both branches use the same filtered orders,
    so the difference is only grain and review coverage.

Bayesian average
    - Formula, bayesian_avg = (prior_weight × prior_mean + sum_of_scores) / (prior_weight + reviewed_orders)
    prior_weight = median reviewed orders per state (895), prior_mean = 4.117 (overall mean score at (order, state) grain)
    - Why it's much larger than the category value? there are only 27 states, and their median is larger, so the adjustment is stronger.

Ranks 
    gmv_rank 1 = highest revenue; worst_satisfaction_rank 1 = worst.
*/

with state_totals as (
    select
        dim_c.customer_state
        , sum(o_items.price) as gmv
        , count(distinct o_items.order_id) as order_count
        , count(*) as item_count
        , sum(o_items.freight_value) as total_freight_value
    from {{ ref('dim_orders') }} as dim_o
    inner join {{ ref('fact_order_items') }} as o_items
    on dim_o.order_id = o_items.order_id
    inner join {{ ref('dim_customers') }} as dim_c
    on dim_o.customer_key = dim_c.customer_key
    where dim_o.order_status not in ('canceled','unavailable') 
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
    select
        distinct o_items.order_id
        , dim_c.customer_state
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
    from order_states as os
    inner join reviews_per_order as rpo
    on os.order_id = rpo.order_id
    group by os.customer_state
),
priors as (
    select
        (percentile_cont(0.5) within group (order by reviewed_orders))::numeric as prior_weight
        , sum(sum_of_scores) / sum(reviewed_orders) as prior_mean
    from state_satisfaction
),
states_bayesian as (
    select
        ss.customer_state
        , (priors.prior_weight * priors.prior_mean + ss.sum_of_scores) / (priors.prior_weight + ss.reviewed_orders) as bayesian_avg
        , ss.plain_avg
        , ss.reviewed_orders
    from state_satisfaction as ss
    cross join priors
)
select
    st.customer_state
    , rank() over (order by st.gmv desc) as gmv_rank
    , st.gmv
    , round(st.gmv * 100.0 / sum(st.gmv) over (),2) as pct_of_total
    , st.order_count
    , st.item_count
    , round(st.total_freight_value,2) as total_freight_value
    , rank() over (order by sb.bayesian_avg asc) as worst_satisfaction_rank
    , round(sb.bayesian_avg,2) as bayesian_avg
    , round(sb.plain_avg,2) as plain_avg
    , sb.reviewed_orders
from state_totals as st
left join states_bayesian as sb
on st.customer_state = sb.customer_state
order by gmv_rank asc

/* 
Findings:

    Revenue: Top 5 states by GMV
    1. Sao Paulo, 38.27%
    2. Rio de Janeiro, 13.43%
    3. Minas Gerais, 11.66%
    4. Rio Grande do Sul, 5.50%
    5. Parana, 5.02%

    Satisfaction: Top 5 worst states by Bayesian average
    1. Rio de Janeiro, 3.92
    2. Bahia, 3.93
    3. Maranhão, 3.97
    4. Ceará, 3.98
    5. Pará, 3.98

    Overlap: RJ is 2nd with 13.43% in revenue and worst in satisfaction. BA is 7th in revenue and 2nd worst.
    These are the high-revenue, low-satisfaction cases, as bed_bath_table was for categories.
    To enrich the analysis lateness was tested to see the relationship with region bayesian rating.
    You could check that out on analyses/bq2_region_lateness_check.sql

    Observations: 
    - Association, not cause. 
    - Percentages may not sum to 100 because of rounding.
*/