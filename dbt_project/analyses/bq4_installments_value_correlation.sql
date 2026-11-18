
-- Is payment method related to order value or customer satisfaction?
/*
    Note: check bq4_payment_method_value_satisfaction.sql for order value and satisfaction by payment method.

    That file found credit card orders are the largest (median R$109.51 vs R$81-94).
    Credit card is the only method that can be split into installments, so this analysis tests
    whether larger payments go with more installments.

Grain
    - One row per credit card payment, not per order. Installments belong to a payment:
    an order paid with two cards has two installment plans (e.g. 3 installments on R$56.40 and 2 on R$29.64).
    bq4_payment_method_value_satisfaction.sql works at order level because it groups orders by method,
    this file works at payment level because it measures a property of each payment.
    - Other methods are excluded: they are always paid in one installment,
    so including them would mostly measure credit card vs everything else.

Scope
    - Same status filter as bq4_payment_method_value_satisfaction.sql: everything except canceled or unavailable.
    - 75,905 credit card payments from 75,618 orders.
    - payment_installments ranges from 0 to 24. 2 payments have 0 installments, which can't happen for a card payment;
    they are kept because 2 rows can't move the result.

Method
    - Pearson r between payment_installments and payment_value, and r² (share of the variation explained).
*/
select
    round(corr(payment_installments, payment_value)::numeric, 2) as corr_installments_payment_value
    , round(power(corr(payment_installments, payment_value), 2)::numeric, 3) as r_squared
    , count(*) as total_rows
from {{ ref('fact_payments') }} as fact_payments
inner join {{ ref('dim_orders') }} as dim_o
on fact_payments.order_id = dim_o.order_id
where dim_o.order_status not in ('canceled', 'unavailable') and payment_type = 'credit_card'

/*
Findings:

    r = 0.377, r² = 0.142, n = 75,905 credit card payments.

    - Moderate positive relationship: larger payments are split into more installments.
    - Payment value accounts for about 14% of the variation in installments. The rest depends on other things
    (customer preference, credit limit, interest-free offers), which the data doesn't show.

    Breakdown (median payment value by installments, checked with a separate query):

    installments    payments    % payments  median value
    0-1             25,148      33.13%      R$67.86
    2-3             22,631      29.81%      R$109.77
    4-6             16,074      21.18%      R$127.30
    7-10            11,716      15.44%      R$205.47
    11+             336         0.44%       R$216.22

    - The median rises at every step, so r describes a steady pattern, not a few extreme payments.
    - Two thirds of credit card payments use more than 1 installment.

    Robustness checks:
    - Order level (max installments, sum of credit card payments per order): r = 0.377 on 75,618 orders,
    the same as payment level, so the grain choice doesn't affect the result.
    - Spearman (Pearson r on ranks instead of values): 0.473, higher than Pearson.
    Payment values are very skewed (median R$67.86 at 1 installment, but a few payments in the thousands),
    which weakens Pearson r. Ranked, the relationship is stronger: more installments consistently go with larger payments.

    Conclusion:
        - Part of why credit card orders are larger: larger payments go with more installments.

    Observations:
        - Association, not cause. The purchase amount most likely drives the number of installments,
        not the other way round.
        - 8 and 10 installments are much more common than 7 and 9 (4,229 and 5,246 vs 1,611 and 630).
        This may reflect common store offers, but the data doesn't say.
*/
