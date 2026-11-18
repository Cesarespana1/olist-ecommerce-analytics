-- Is payment method related to order value or customer satisfaction?
/*
    Note: check bq4_installments_value_correlation.sql for the relationship between installments and payment value.

    This analysis compares order value, satisfaction and lateness across payment methods, one row per method.

Payment method per order
    - Payments are 1:N per order, so each order needs a single method before grouping.
    - Main method = the payment with the largest payment_value in the order (row_number, rank 1).
    Tiebreaker: payment_sequential, so the earlier payment wins if two amounts are equal.
    Checked: no order has a tie at the top between two different payment types, so the tiebreaker never changes a result.
    - 2,920 orders have more than one payment row, but only 2,211 combine different types
    (2,210 credit_card + voucher, 1 credit_card + debit_card). Only those 2,211 (2.25%) depend on the main-method rule.
    The rest are several payments of the same type (several vouchers, or a card split in two).
    - pct_mixed_payment_types shows how much of each row the rule decided.

Order value
    - order_value = sum(payment_value) of all the order's payments, so it includes freight.
    It is calculated with a window over all payment rows before the payment_rank = 1 filter,
    so mixed orders keep their full value, not just the main payment.
    - Checked against items + freight: 97,897 of 98,198 orders match within R$0.01, net difference 0.02%,
    so payments and items + freight give practically the same order value.

Scope
    - Status filter: everything except canceled or unavailable, same as bq2 and bq3. 98,207 orders, 98,206 shown.
    - 1 order has no payment rows and drops out with the inner join.
    - not_defined doesn't appear: its 3 payments all belong to canceled orders.
    - 80 orders have payment_sequential starting above 1 (gaps only at the start). Their payments still add up
    to items + freight, so the missing sequences are most likely failed attempts that were never recorded.
    The main-method rule doesn't depend on payment_sequential = 1, so these orders are handled normally.

Grain
    - One row per order: the main payment row, with the order's total value.
    - Score: one score per order (averaged, as in bq1).
    - Late rate: among orders with a known delivery outcome (orders_with_delivery_outcome), as in bq2.
*/
with main_payment as (
    select
        fp.order_id
        , fp.payment_value
        , row_number() over (partition by fp.order_id order by fp.payment_value desc, fp.payment_sequential) as payment_rank
        , sum(fp.payment_value) over (partition by fp.order_id) as order_value
        , fp.payment_installments
        , fp.payment_sequential
        , fp.payment_type
        , dim_o.is_delayed
    from {{ ref('fact_payments') }} as fp
    inner join {{ ref('dim_orders') }} as dim_o
    on fp.order_id = dim_o.order_id
    where dim_o.order_status not in ('canceled', 'unavailable')
),
order_grain as (
    select
        order_id
        , case when count(distinct payment_type) > 1 then true else false end as mixed_payment_types
    from {{ ref('fact_payments') }}
    group by distinct order_id
),
reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
)
select
    mp.payment_type
    , count(*) as total_orders
    , round(count(*) * 100.0 / sum(count(*)) over (), 2) as pct_total_orders
    , round(avg(og.mixed_payment_types::int) * 100.0, 2) as pct_mixed_payment_types
    , count(mp.is_delayed) as orders_with_delivery_outcome
    , round(avg(mp.is_delayed::int) * 100.0, 2) as pct_orders_delayed
    , round(avg(mp.order_value),2) as avg_order_value
    , round((percentile_cont(0.5) within group (order by mp.order_value))::numeric, 2) as median_order_value
    , count(rpo.avg_review_score) as total_orders_reviewed
    , round(avg(rpo.avg_review_score),2) as avg_review_score
    , round(avg((rpo.avg_review_score <= 2)::int) * 100.0, 2) as pct_review_score_1_2
from main_payment as mp
inner join order_grain as og
on mp.order_id = og.order_id
left join reviews_per_order as rpo
on mp.order_id = rpo.order_id
where mp.payment_rank = 1
group by mp.payment_type
order by median_order_value desc

/*
Findings:

    method          orders      % orders    median value    avg value   avg score   % score 1-2     % late
    credit_card     74,116      75.47%      R$109.51        R$166.64    4.12        13.90%          6.69%
    boleto          19,539      19.90%      R$93.82         R$144.67    4.12        13.57%          7.32%
    voucher         3,037       3.09%       R$81.49         R$114.94    4.09        14.42%          6.05%
    debit_card      1,514       1.54%       R$89.44         R$140.27    4.19        12.33%          5.33%

    Order value:
    - Credit card orders are clearly larger: median R$109.51 against R$81-94 for the other methods.
    - Credit card is the only method that can be split into installments, which makes larger purchases easier to pay
    (see bq4_installments_value_correlation.sql).
    - Direction is not established: customers may choose a credit card because the purchase is expensive,
    rather than spending more because they use one.
    - Voucher is the smallest, and half of voucher orders (49.46%) also include a credit card payment.

    Satisfaction:
    - Practically no difference. Credit card and boleto both average 4.12.
    - Voucher (4.09) is within about 1 standard error of credit card, which is noise.
    - Debit card (4.19, 12.33% at 1-2 stars) is about 2 standard errors above credit card. Borderline, on only 1,508 reviewed orders,
    so don't read it as a real difference.

    Lateness:
    - Boleto is late slightly more often (7.32% vs 6.69%, about 3 standard errors), but its score is the same as credit card,
    so the extra lateness is too small to show up in satisfaction.

    Conclusion:
        - Payment method is related to order value (credit card orders are larger), but not to customer satisfaction.

    Observations:
        - Association, not cause.
        - The main-method rule only matters for 2,211 mixed orders, almost all credit card + voucher.
        - Percentages may not sum to exactly 100 because of rounding.
*/