/*
    Category-level reporting table for the Power BI business question 2 page.
    Same logic as analyses/bq2_category_revenue_satisfaction.sql; findings live there.

    One row per product category. GMV = sum(price), freight shown separately.
    Satisfaction is a Bayesian average at (order, category) grain: an order with items in two categories
    counts once in each. The ranks are computed over all categories and do not recalculate under Power BI filters.
*/

with category_totals as (
    select
        dim_p.product_category_name_english
        , sum(foi.price) as gmv
        , count(distinct foi.order_id) as order_count
        , count(*) as item_count
        , sum(foi.freight_value) as total_freight_value
    from {{ ref('fact_order_items') }} as foi
    inner join {{ ref('dim_products') }} as dim_p
    on foi.product_key = dim_p.product_key
    inner join {{ ref('dim_orders') }} as dim_o
    on foi.order_id = dim_o.order_id
    where dim_o.order_status not in ('canceled', 'unavailable')
    group by dim_p.product_category_name_english
),
reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
),
order_category_pairs as (
    select distinct
        foi.order_id
        , dim_p.product_category_name_english
    from {{ ref('fact_order_items') }} as foi
    inner join {{ ref('dim_products') }} as dim_p
    on foi.product_key = dim_p.product_key
    inner join {{ ref('dim_orders') }} as dim_o
    on foi.order_id = dim_o.order_id
    where dim_o.order_status not in ('canceled', 'unavailable')
),
category_satisfaction as (
    select
        ocp.product_category_name_english
        , count(*) as reviewed_orders
        , sum(rpo.avg_review_score) as sum_of_scores
        , avg(rpo.avg_review_score) as plain_avg_score
    from order_category_pairs as ocp
    inner join reviews_per_order as rpo
    on ocp.order_id = rpo.order_id
    group by ocp.product_category_name_english
),
priors as (
    -- weight = median reviewed orders per category, mean = overall score at (order, category) grain
    select
        (percentile_cont(0.5) within group (order by reviewed_orders))::numeric as prior_weight
        , sum(sum_of_scores) / sum(reviewed_orders) as prior_mean
    from category_satisfaction
),
category_bayesian as (
    select
        cs.product_category_name_english
        , cs.reviewed_orders
        , cs.plain_avg_score
        , (p.prior_weight * p.prior_mean + cs.sum_of_scores) / (p.prior_weight + cs.reviewed_orders) as bayesian_score
    from category_satisfaction as cs
    cross join priors as p
)
select
    ct.product_category_name_english
    , rank() over (order by ct.gmv desc) as gmv_rank
    , ct.gmv
    , ct.gmv * 100.0 / sum(ct.gmv) over () as pct_of_total_gmv
    , ct.order_count
    , ct.item_count
    , ct.total_freight_value
    , rank() over (order by cb.bayesian_score asc) as worst_satisfaction_rank
    , cb.bayesian_score
    , cb.plain_avg_score
    , cb.reviewed_orders
from category_totals as ct
left join category_bayesian as cb
on ct.product_category_name_english = cb.product_category_name_english
