-- Are there repeat customers (using customer_unique_id), and what differentiates them from one-time buyers?
/*
    Note: check bq3_first_purchase_comparison.sql for what differentiates repeat customers,
    and bq3_repeat_rate_by_first_delivery.sql for the repeat rate by first delivery outcome.

    This analysis counts how many times each customer bought, measured two ways: by orders and by sessions.

Definition
    - Customer = customer_unique_id, because customer_id is unique per order.
    - Session = one purchase day. dense_rank over purchase_date_key gives every order on the same day the same rank,
    so max(rank) is the number of distinct days the customer bought on.
    - Repeat customer = 2 or more sessions.

Why sessions instead of orders
    A single checkout with items from several sellers can be recorded as several orders on the same day.
    Counting orders would call those customers repeat, even though they only bought once.
    Both distributions are shown side by side so the difference is visible.

Scope
    - Status filter: everything except canceled or unavailable, same as bq2.
    - No date cutoff: this is the full population, including customers who bought shortly before the data ends.
    The cohort-based rate (2.86%) is in bq3_first_purchase_comparison.sql.
    - Starts from dim_orders, not fact_order_items, so the 8 orders with no items are included.
    This is why the total here is 94,990 while bq3_first_purchase_comparison.sql has 94,982 without a cutoff.

Output
    - One row per number of sessions / orders; full outer join because some values exist in only one distribution
    (no customer has 9 sessions, but one has 9 orders), coalesce fills the missing side with 0.
*/
with ranked_orders as (
    select
        dim_c.customer_unique_id
        , dim_o.order_id
        , dense_rank() over (partition by dim_c.customer_unique_id 
        order by dim_o.purchase_date_key ASC) as purchase_date_rank
    from {{ ref('dim_orders') }} as dim_o
    inner join {{ ref('dim_customers') }} as dim_c
    on dim_o.customer_key = dim_c.customer_key
    where dim_o.order_status not in ('canceled', 'unavailable')
),
orders_per_user as (
    select
        customer_unique_id
        , count(order_id) as total_orders_per_user
        , max(purchase_date_rank) as total_sessions_per_user
    from ranked_orders
    group by customer_unique_id
),
sessions_distribution as (
    select
        total_sessions_per_user
        , count(*) as customers_count
        , sum(count(*)) over () as total_users
    from orders_per_user
    group by total_sessions_per_user
),
orders_distribution as (
    select
        total_orders_per_user
        , count(*) as customers_count
        , sum(count(*)) over () as total_users
    from orders_per_user
    group by total_orders_per_user
)
select
    coalesce(round(sd.customers_count * 100.0 / sd.total_users, 2), 0) as sessions_pct_representation
    , coalesce(sd.customers_count, 0) as session_customers_count
    , coalesce(sd.total_sessions_per_user, od.total_orders_per_user) as total_sessions_or_orders
    , coalesce(od.customers_count, 0) as order_customers_count
    , coalesce(round(od.customers_count * 100.0 / od.total_users, 2), 0) as orders_pct_representation
from sessions_distribution as sd
full outer join orders_distribution as od
on sd.total_sessions_per_user = od.total_orders_per_user
order by total_sessions_or_orders asc

/*
Findings:

    Total customers: 94,990.

    n       by sessions     by orders
    1       92,925          92,102
    2       1,909           2,652
    3       124             188
    4       18              29
    5       6               9
    6       5               5
    7       2               3
    9       0               1
    16      1               1

    - Repeat customers by sessions: 2,065 (2.17%). By orders it would be 2,888 (3.04%).
    The difference is 823 customers who placed 2+ orders, all on the same day: one purchase split into several orders.
    Counting orders would overstate repeat customers by about 40%.
    - Most repeat customers only came back once: 1,909 of 2,065 (92%) have exactly 2 sessions.
    Only 156 customers (0.16%) bought on 3 or more days.
    - The 16-session customer is a genuine frequent buyer, not a data error: 16 orders from May 2017 to August 2018,
    one state, 8 sellers, 4 categories, average item price R$45.60.

    Conclusion:
        - Yes, there are repeat customers, but very few: about 2 in 100 bought on more than one day.

    Observations:
        - 2.17% is understated, because customers who bought near the end of the data had no time to come back.
        With at least 6 months to return the rate is 2.86% (bq3_first_purchase_comparison.sql).
        - Percentages may not sum to exactly 100 because of rounding.
*/