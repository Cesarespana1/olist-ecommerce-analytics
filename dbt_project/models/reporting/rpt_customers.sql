/*
    Customer-level reporting table for the Power BI business question 3 page.
    Same logic as analyses/bq3_repeat_distribution.sql, bq3_first_purchase_comparison.sql
    and bq3_repeat_rate_by_first_delivery.sql; findings live there.

    One row per person (customer_unique_id) with at least one order that is not canceled or unavailable.
    A session = one purchase day. Repeat = purchases on 2+ distinct days.
    in_cohort = first purchase on or before 2018-03-01, so every customer had 6+ months to come back:
    the comparison pages filter on it, the distribution page does not.
    First-session columns come from orders that have items (as in the analyses), so they are null
    for the few customers whose first session has no item rows.
*/

with ranked_orders as (
    select
        dim_c.customer_unique_id
        , dim_o.order_id
        , dim_o.purchase_date_key
        , dim_o.is_delayed
        , dense_rank() over (partition by dim_c.customer_unique_id order by dim_o.purchase_date_key) as purchase_date_rank
    from {{ ref('dim_orders') }} as dim_o
    inner join {{ ref('dim_customers') }} as dim_c
    on dim_o.customer_key = dim_c.customer_key
    where dim_o.order_status not in ('canceled', 'unavailable')
),
reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
),
order_value as (
    -- item value per order; inner join later drops orders with no items, as in the analyses
    select
        order_id
        , sum(price) as order_price
    from {{ ref('fact_order_items') }}
    group by order_id
),
customer_totals as (
    select
        customer_unique_id
        , min(purchase_date_key) as first_purchase_date_key
        , max(purchase_date_rank) as purchase_days
        , count(*) as total_orders
    from ranked_orders
    group by customer_unique_id
),
first_session as (
    select
        ro.customer_unique_id
        , count(*) as first_session_orders
        , sum(ov.order_price) as first_session_value
        , avg(rpo.avg_review_score) as first_session_avg_score
        , bool_or(ro.is_delayed) as first_session_any_late
    from ranked_orders as ro
    inner join order_value as ov
    on ro.order_id = ov.order_id
    left join reviews_per_order as rpo
    on ro.order_id = rpo.order_id
    where ro.purchase_date_rank = 1
    group by ro.customer_unique_id
),
first_session_items as (
    -- distinct counts from item rows across the whole session, never summed per order
    select
        ro.customer_unique_id
        , count(distinct foi.seller_key) as first_session_distinct_sellers
        , count(distinct foi.product_key) as first_session_distinct_products
    from ranked_orders as ro
    inner join {{ ref('fact_order_items') }} as foi
    on ro.order_id = foi.order_id
    where ro.purchase_date_rank = 1
    group by ro.customer_unique_id
)
select
    ct.customer_unique_id
    , ct.first_purchase_date_key
    , ct.purchase_days
    , ct.total_orders
    , ct.purchase_days > 1 as is_repeat
    , ct.first_purchase_date_key <= 20180301 as in_cohort
    -- comparison pages: cohort AND a first session with item rows (56,885 customers, as in the analyses)
    , (ct.first_purchase_date_key <= 20180301 and fs.customer_unique_id is not null) as in_comparison_scope
    , fs.first_session_orders
    , fs.first_session_value
    , fsi.first_session_distinct_sellers
    , fsi.first_session_distinct_products
    , fs.first_session_avg_score
    , fs.first_session_any_late
from customer_totals as ct
left join first_session as fs
on ct.customer_unique_id = fs.customer_unique_id
left join first_session_items as fsi
on ct.customer_unique_id = fsi.customer_unique_id
