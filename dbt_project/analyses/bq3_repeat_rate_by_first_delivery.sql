-- Are there repeat customers (using customer_unique_id), and what differentiates them from one-time buyers?
/*
    Note: check bq3_first_purchase_comparison.sql for the same customers grouped by repeat / one-time,
    and bq3_repeat_distribution.sql for how many times customers bought.

    bq3_first_purchase_comparison.sql asks how many repeat customers had a late first delivery.
    This analysis asks the business question the other way round: of customers whose first delivery was late,
    how many came back, compared with customers whose first delivery was on time?

Definition
    - Same as bq3_first_purchase_comparison.sql: customer = customer_unique_id, repeat = purchases on 2+ distinct days,
    first session = every order placed on the customer's first purchase day.

Scope
    - Same cohort as bq3_first_purchase_comparison.sql: status filter (everything except canceled or unavailable)
    and first purchase on or before 2018-03-01, so every customer had at least 6 months to come back.
    The cutoff matters most here: without it, a late first delivery in July 2018 would count as
    "didn't come back" when the customer simply had no time to.
    - Orders with no items are excluded by the join to item totals.

Grain
    One row per customer, describing their first session (same columns as bq3_first_purchase_comparison.sql).
    - Late (any_first_order_late): true if any order in the first session arrived after its estimated date.
    - NULL: no order in the first session has a delivery outcome. Kept as its own row, so the three rows add up to the
    full cohort (56,885). It is not "unknown, ignore it": see the findings.
*/
with ranked_orders as (
    select
        dim_c.customer_unique_id
        , dim_o.order_id
        , dim_o.purchase_date_key
        , dim_o.is_delayed
        , dense_rank() over (partition by dim_c.customer_unique_id
        order by dim_o.purchase_date_key ASC) as purchase_date_rank
        , min(dim_o.purchase_date_key) over (partition by dim_c.customer_unique_id) as first_purchase_date
    from {{ ref('dim_orders') }} as dim_o
    inner join {{ ref('dim_customers') }} as dim_c
    on dim_o.customer_key = dim_c.customer_key
    where dim_o.order_status not in ('canceled', 'unavailable')
),
cohort_orders as (
    select
        customer_unique_id
        , order_id
        , is_delayed
        , purchase_date_key
        , purchase_date_rank
        , case when max(purchase_date_rank) over (partition by customer_unique_id) > 1
        then TRUE else FALSE end as is_repeat
    from ranked_orders
    where first_purchase_date <= 20180301
),
session_items as (
    select
        cor.customer_unique_id
        , count(distinct foi.seller_key) as distinct_sellers
        , count(distinct foi.product_key) as distinct_products
    from {{ ref('fact_order_items') }} as foi
    inner join cohort_orders as cor
    on foi.order_id = cor.order_id
    where cor.purchase_date_rank = 1
    group by cor.customer_unique_id
),
reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }} as fr
    group by order_id
),
fact_order_item_row as (
    select
        foi.order_id
        , sum(price) as total_order_price
    from {{ ref('fact_order_items') }} as foi
    inner join {{ ref('dim_orders') }} as dim_o
    on foi.order_id = dim_o.order_id
    where dim_o.order_status not in ('canceled', 'unavailable')
    group by foi.order_id
),
unique_customers_fs as (
    select
        cor.customer_unique_id
        , bool_or(cor.is_repeat) as is_repeat
        , count(foir.order_id) as total_orders
        , sum(foir.total_order_price) as total_session_price
        , bool_or(cor.is_delayed) as any_first_order_late
        , avg(rpo.avg_review_score) as avg_session_score
    from fact_order_item_row as foir
    inner join cohort_orders as cor
    on foir.order_id = cor.order_id
    left join reviews_per_order as rpo
    on foir.order_id = rpo.order_id
    where cor.purchase_date_rank = 1
    group by cor.customer_unique_id
)
select
    ucf.any_first_order_late
    , count(*) as customers
    , round((count(*) * 100.0) / sum(count(*)) over (),2) as pct_customer_representation
    , count(ucf.avg_session_score) as customers_reviewed
    , round(avg(ucf.is_repeat::int) * 100.0,2) as repeat_customers_rate
    , count(*) filter (where ucf.is_repeat) as repeat_customers_count
    , round((percentile_cont(0.5) within group (order by ucf.total_session_price))::numeric ,2) as median_first_session_value
    , round(avg(ucf.total_session_price),2) as avg_first_session_value
    , round(avg(si.distinct_products),2) as avg_first_session_distinct_products
    , round(avg(si.distinct_sellers),2) as avg_first_session_distinct_sellers
    , round(avg(ucf.avg_session_score),2) as avg_first_score
    , round(avg((ucf.avg_session_score <= 2)::int) * 100.0,2) as pct_first_score_1_2
    , round(avg(ucf.total_orders),2) as avg_first_session_orders
from unique_customers_fs as ucf
inner join session_items as si
on ucf.customer_unique_id = si.customer_unique_id
group by ucf.any_first_order_late
order by ucf.any_first_order_late

/*
Findings:

    first delivery      customers   came back   repeat rate     avg first score     % first score 1-2
    on time             52,000      1,527       2.94%           4.27                9.46%
    late                3,766       73          1.94%           2.18                65.38%
    no outcome          1,119       29          2.59%           1.78                76.92%

    - Customers whose first delivery was late came back about a third less often (1.94% vs 2.94%).
    Gap of 1.00 point, standard error about 0.24, 95% interval about 0.5 to 1.5 points.
    - The late group is small in absolute terms: only 73 customers came back after a late first delivery.
    - Late first sessions were more expensive (median R$98.32 vs R$85.00), so late and on-time customers
    differ in more than lateness.
    - No outcome: 1,123 first-session orders across these 1,119 customers are stuck in shipped (647), processing (269),
    invoiced (203) or approved (2), plus 2 of the 8 delivered orders with no date.
    Since the data runs at least 6 months past their purchase, these orders most likely never arrived.
    Their average score (1.78) is the lowest of all three groups. Their repeat rate (2.59%, 29 customers)
    is too small to tell apart from either other group.

    Region check (SP customers only, same cohort, filter added temporarily and not kept in this file):
    on time 3.19% (677 of 21,203) vs late 2.13% (20 of 938). The gap is about the same size inside a single state,
    so region alone doesn't explain it, but with only 20 late customers who came back this check is noisy.

    Conclusion:
        - A late first delivery goes with a lower chance of coming back: about 2 in 100 instead of 3 in 100.

    Observations:
        - Association, not cause. Late first purchases were more expensive, and other differences
        (product, seller, distance) could affect both lateness and coming back.
        - Even after an on-time first delivery, fewer than 3 in 100 customers came back,
        so lateness explains only a small part of the low retention.
*/
