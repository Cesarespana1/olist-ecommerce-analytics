/*
    Order-level reporting table for the Power BI business question 1 and 4 pages.
    Same logic as analyses/bq1_delivery_delay_review_score.sql and analyses/bq4_payment_method_value_satisfaction.sql;
    findings live there.

    One row per order, ALL orders (no status filter): BQ1 and BQ4 use different filters,
    so each page filters with its own flag (in_bq1_scope / in_bq4_scope) instead.
*/

with reviews_per_order as (
    -- one score per order: review_id is not unique and one review can cover several orders
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
),
ranked_payments as (
    select
        order_id
        , payment_type
        , payment_installments
        , row_number() over (partition by order_id order by payment_value desc, payment_sequential) as payment_rank
    from {{ ref('fact_payments') }}
),
order_payments as (
    select
        order_id
        , sum(payment_value) as order_value
        , count(*) as payment_count
        , count(distinct payment_type) > 1 as mixed_payment_types
    from {{ ref('fact_payments') }}
    group by order_id
)
select
    dim_o.order_id
    , dim_o.customer_key
    , dim_o.order_status
    , dim_o.purchase_date_key
    -- delivery (BQ1)
    , dim_o.is_delayed
    , dim_o.days_from_estimate
    , case
        when dim_o.days_from_estimate <= -15 then 'very early'
        when dim_o.days_from_estimate between -14 and -6 then 'early'
        when dim_o.days_from_estimate between -5 and -1 then 'slightly early'
        when dim_o.days_from_estimate = 0 then 'on time'
        when dim_o.days_from_estimate between 1 and 5 then 'slightly late'
        when dim_o.days_from_estimate between 6 and 14 then 'late'
        when dim_o.days_from_estimate >= 15 then 'very late'
    end as delay_bucket
    -- Power BI sorts text alphabetically: use "Sort by column" on delay_bucket with this column
    , case
        when dim_o.days_from_estimate <= -15 then 1
        when dim_o.days_from_estimate between -14 and -6 then 2
        when dim_o.days_from_estimate between -5 and -1 then 3
        when dim_o.days_from_estimate = 0 then 4
        when dim_o.days_from_estimate between 1 and 5 then 5
        when dim_o.days_from_estimate between 6 and 14 then 6
        when dim_o.days_from_estimate >= 15 then 7
    end as delay_bucket_order
    -- reviews
    , rpo.avg_review_score
    , rpo.avg_review_score is not null as has_review
    -- payments (BQ4): main method = largest payment, payment_sequential as tiebreaker
    , rp.payment_type as main_payment_type
    , rp.payment_installments as main_payment_installments
    , op.order_value
    , op.payment_count
    , op.mixed_payment_types
    -- page scopes, same filters as the analysis files
    , (dim_o.order_status = 'delivered' and dim_o.days_from_estimate is not null) as in_bq1_scope
    , dim_o.order_status not in ('canceled', 'unavailable') as in_bq4_scope
from {{ ref('dim_orders') }} as dim_o
left join reviews_per_order as rpo
on dim_o.order_id = rpo.order_id
left join ranked_payments as rp
on dim_o.order_id = rp.order_id
and rp.payment_rank = 1
left join order_payments as op
on dim_o.order_id = op.order_id
