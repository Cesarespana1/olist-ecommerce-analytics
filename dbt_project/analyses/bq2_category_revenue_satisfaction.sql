-- Which product categories and regions generate the most revenue, and which have the worst satisfaction?
/* 
    Note: check bq2_region_revenue_satisfaction.sql for the same analysis by region.

- Revenue = GMV (sum(price)), Olist dataset doesn't provide their fees and how they split the payment with sellers.
- Freight_value is excluded from gmv and it's shown separately, because it means shipping cost and distance, not product demand.
- Revenue comes from fact_order_items because payments are per order and can't be split by category.

Scope
    - Status filter: everything except canceled or unavailable, applied same filter in both branches
    so both rankings have the same orders.
    - Unknown category: products whose category is not assigned in the source
    Note: filled in by a coalesce fallback in dim_products, you can check marts/schema.yml for more documentation.

Grain
    - Revenue: items rows grouped by category.
    - Satisfaction: one score per order (averaged, as in bq1), joined to distinct order, category pairs,
    so buying several units doesn't add extra weight. An order spanning several categories counts once in each.
    - Row counts: 99002 pairs after the filter, 738 have no review, equals 98264 reviewed pairs.

Bayesian average
    - Why? categories range from 2 to 9295 reviewed orders, so plain averages rank small categories at the extremes by chance.
    - Formula, bayesian_avg = (prior_weight × prior_mean + sum_of_scores) / (prior_weight + reviewed_orders)
    prior_weight = median reviewed orders per category (242), prior_mean = 4.108 (overall mean score at (order, category) grain)
    Note: prior_mean is at pair grain, which is why it differs from the 4.16 delivered-orders baseline.

Ranks
    gmv_rank 1 = highest revenue; worst_satisfaction_rank 1 = worst.
*/

with category_totals as (
    select
        d_products.product_category_name_english
        , sum(o_items.price) as gmv
        , count(distinct o_items.order_id) as order_count
        , count(*) as item_count
        , sum(o_items.freight_value) as total_freight_value
    from {{ ref('fact_order_items') }} as o_items
    inner join {{ ref('dim_products') }} as d_products
    on o_items.product_key = d_products.product_key
    inner join {{ ref('dim_orders') }} as dim_o
    on o_items.order_id = dim_o.order_id 
    where dim_o.order_status not in ('canceled','unavailable') 
    group by d_products.product_category_name_english
),
reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
),
order_category_pairs as (
    select
        distinct o_items.order_id
        , d_products.product_category_name_english
    from {{ ref('fact_order_items') }} as o_items
    inner join {{ ref('dim_products') }} as d_products
    on o_items.product_key = d_products.product_key
    inner join {{ ref('dim_orders') }} as dim_o
    on o_items.order_id = dim_o.order_id 
    where dim_o.order_status not in ('canceled','unavailable')
),
category_satisfaction as (
    select
        ocp.product_category_name_english
        , count(*) as reviewed_orders
        , sum(rpo.avg_review_score) as sum_of_scores
        , avg(rpo.avg_review_score) as plain_avg
    from order_category_pairs as ocp
    inner join reviews_per_order as rpo
    on ocp.order_id = rpo.order_id
    group by ocp.product_category_name_english
),
priors as (
    select
        (percentile_cont(0.5) within group (order by reviewed_orders))::numeric as prior_weight -- weight: median reviewed orders per category (242)
        , sum(sum_of_scores) / sum(reviewed_orders) as prior_mean -- overall mean score at (order, category) grain (4.108)
    from category_satisfaction
),
category_bayesian as (
    select
        cs.product_category_name_english
        , (priors.prior_weight * priors.prior_mean + cs.sum_of_scores) / (priors.prior_weight + cs.reviewed_orders) as bayesian_avg
        , cs.plain_avg
        , cs.reviewed_orders
    from category_satisfaction as cs
    cross join priors
)
select
    ct.product_category_name_english
    , rank() over (order by ct.gmv desc) as gmv_rank
    , ct.gmv
    , round(ct.gmv * 100.0 / sum(ct.gmv) over (),2) as pct_of_total
    , ct.order_count
    , ct.item_count
    , round(ct.total_freight_value,2) as total_freight_value
    , rank() over (order by cb.bayesian_avg asc) as worst_satisfaction_rank
    , round(cb.bayesian_avg,2) as bayesian_avg
    , round(cb.plain_avg,2) as plain_avg
    , cb.reviewed_orders
from category_totals as ct
left join category_bayesian as cb
on ct.product_category_name_english = cb.product_category_name_english
order by worst_satisfaction_rank asc

/*
Findings:

    Revenue: Top 5 categories by GMV
    1. Health beauty, 9.31%
    2. Watches gifts, 8.88%
    3. Bed bath table, 7.68%
    4. Sports leisure, 7.26%
    5. Computer accessories, 6.70%

    Satisfaction: Top 5 worst categories by bayesian average
    1. Office furniture, 3.70
    2. Audio, 3.95
    3. Home confort, 3.96
    4. Unknown category, 3.96
    5. Bed bath table, 3.98
    
    Satisfaction rank was tested with prior_weight = 121 and 484, office_furniture, audio, home_confort and unknown category are 
    in the worst 5 at every tested prior_weight; the 5th position depends on it. fashion_male_clothing has a lower plain average (3.73) 
    than bed_bath_table (3.97) but ranks better, because it has only 110 reviewed orders. This case explains why bayesian average is used instead of plain average.

    books_general_interest and luggage_accessories hold positions 1 and 2 at every prior_weight, and books_technical and stationery stay in the top 5 at every prior_weight.

    Small categories drop out as prior_weight grows (fashion_male_clothing, costruction_tools_tools) and large ones move up (bed_bath_table).

    Overlap: bed_bath_table ranks between 3rd and 7th worst depending on prior_weight, 
    and stays in the bottom 10% of 74 categories at every value. As the 3rd-largest category by revenue (7.68%), it's the clearest high-revenue, low-satisfaction case.

    Observations:
        - Association, not cause. As in question 1, delivery delay may explain part of it, since bulky categories like furniture are probably also late more often.
        - unknown category's poor score is an observation; why it scores poorly isn't established.
        - Percentages may not sum to exactly 100 because of rounding (unrounded sum = 100).
        - costruction_tools_tools and home_confort are spelled that way in the source data.


 */