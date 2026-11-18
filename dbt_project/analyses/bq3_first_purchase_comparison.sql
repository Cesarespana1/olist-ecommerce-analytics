-- Are there repeat customers (using customer_unique_id), and what differentiates them from one-time buyers?
/*
    Note: check bq3_repeat_distribution.sql for how many customers return,
    and bq3_repeat_rate_by_first_delivery.sql for the same comparison seen from the delivery side.

    This analysis compares repeat and one-time customers by their first purchase,
    the only purchase both groups have in common.

Definition
    - Customer = customer_unique_id, because customer_id is unique per order.
    - Repeat = purchases on 2 or more distinct days. 2,888 customers with 2+ orders,
    823 placed all of them on the same day (one checkout split across sellers), so counting orders would overstate repeat customers.
    - First session = every order placed on the customer's first purchase day.

Scope
    - Status filter: everything except canceled or unavailable, same filter as bq2.
    - Cutoff: first purchase on or before 2018-03-01. The data effectively ends 2018-08-29 (only 1 qualifying order
    in September and October), so every customer had at least 6 months to come back.
    Customers who bought later are excluded because their one-time status is not known yet.
    - The cutoff filters people, not orders: a customer in the cohort keeps all of their later orders.
    - Orders with no items are excluded by the join to item totals (the same 8 as in bq2).

Grain
    One row per customer, describing their first session.
    - Session value: sum(price) across the orders in the session.
    - Score: one score per order (averaged, as in bq1), then averaged across the orders in the session.
    - Late: true if any order in the session arrived after its estimated date; null when no order has a known outcome.
    - Distinct sellers and products are counted from item rows across the whole session.
    Summing per-order distinct counts would count the same seller twice when it appears in two orders.
    - Every percentage has its own n: customers_with_delivery_outcome for lateness, customers_reviewed for scores.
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
    ucf.is_repeat
    , count(*) as customers
    , round((count(*) * 100.0) / sum(count(*)) over (),2) as pct_customer_representation
    , count(ucf.any_first_order_late) as customers_with_delivery_outcome
    , count(ucf.avg_session_score) as customers_reviewed
    , round((percentile_cont(0.5) within group (order by ucf.total_session_price))::numeric ,2) as median_first_session_value
    , round(avg(ucf.total_session_price),2) as avg_first_session_value
    , round(avg(si.distinct_products),2) as avg_first_session_distinct_products
    , round(avg(si.distinct_sellers),2) as avg_first_session_distinct_sellers
    , round(avg(ucf.avg_session_score),2) as avg_first_score
    , round(avg(ucf.any_first_order_late::int) * 100.0,2) as pct_first_order_late
    , round(avg((ucf.avg_session_score <= 2)::int) * 100.0,2) as pct_first_score_1_2
    , round(avg(ucf.total_orders),2) as avg_first_session_orders
from unique_customers_fs as ucf
inner join session_items as si
on ucf.customer_unique_id = si.customer_unique_id
group by ucf.is_repeat
order by ucf.is_repeat

/*
Findings:

    Cohort: 56,885 customers, 1,629 repeat (2.86%).
    Without the cutoff the rate is 2.17% (2,064 of 94,982), which is understated because recent customers had no time to return.

                            one-time    repeat
    customers               55,256      1,629
    median first value      R$86.99     R$87.90
    mean first value        R$138.02    R$128.44
    avg first score         4.08        4.24     (n 54,801 / 1,620)
    % first score 1-2       14.48%      10.99%
    % first session late    6.82%       4.56%    (n 54,166 / 1,600)
    distinct sellers        1.02        1.03
    distinct products       1.05        1.08
    orders in session       1.01        1.03

    - Spend: no difference. Medians are within R$1 and switch order between cutoffs.
    The mean is about R$10 lower for repeat customers at every cutoff, so one-time buyers include more very expensive
    first purchases, but the typical first purchase is the same size.
    - Satisfaction: repeat customers' first purchase scored higher (4.24 vs 4.08)
    and had fewer 1-2 star scores (10.99% vs 14.48%, a gap of about 4 standard errors).
    - Lateness: fewer of their first sessions arrived late (4.56% vs 6.82%).
    Gap of 2.26 points, standard error about 0.53, 95% interval about 1.2 to 3.3 points.
    - Basket: sellers, products and orders per first session are almost the same for both groups.

    Conclusion:
        - Repeat customers didn't spend more on their first purchase, their first purchase went better.

    Cutoff sensitivity (one-time vs repeat):

    cutoff          repeat rate     % late              avg score
    none            2.17%           6.88 vs 5.08        4.11 vs 4.25
    2018-04-01      2.72%           8.10 vs 5.41        4.04 vs 4.23
    2018-03-01      2.86%           6.82 vs 4.56        4.08 vs 4.24

    Every difference keeps its direction at every cutoff. The late-rate level moves because each cutoff keeps
    different months, and delivery performance changed over time; both groups are measured over the same months.

    Observations:
        - Association, not cause. Satisfaction and lateness are linked (bq1), so they are not two independent differences.
        - Late deliveries are concentrated in some states (bq2_region_lateness_check.sql), so region may explain part of the gap.
        - less than 3% of customers come back at any cutoff, so retention is very low regardless of the first purchase.
*/