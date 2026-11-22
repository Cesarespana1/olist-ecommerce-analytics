-- Business Question: Which sellers perform best combining volume, delivery time, and review scores?
/*

    This analysis uses a combined rank shaped by orders as volume, handover to logistic partner and review score for customer satisfaction.
    Three weight sets are compared to check that the ranking doesn't depend on the chosen weights.
     
Definition
    - Volume as orders quantity, because volume as gmv would alter the rank for sellers with expensive products
    - Handover to logistic partner, because is the only delivery factor that sellers can control. 
    Delivery customer date would be affected by logistic partner performance and distance to customer.
    An order counts as late if any of the seller's items in it reached the carrier after shipping_limit_date. It's counted once per (seller, order).
    Bayesian average provides a more stable estimate of the late handover rate for sellers with few orders.
    - Review score, provides a measure of customer satisfaction, but is not always available for every order.
    Therefore, uses a bayesian average to account for the number of reviews per seller.
    - Uses percent_rank to provide a normalized score for each part of the rank, so that they can be combined into a single score.
    - Final score is shaped by three different weights, bayesian review score represents 45% of the final score,
    bayesian late handover rate represents 30% of the final score, and volume represents 25% of the final score.
    Considering customer satisfaction as the most important factor, followed by delivery time, and finally volume.
    - Despite the subjective nature of the weights, the analysis provides different final score shapes to evaluate the impact of each part of the rank on the final score.
    For this analysis 8 of the top 10 are the same under A, B and C.
    - Correlations between the parts:
        - reviews and late handover: 0.44, consistent with BQ1, sellers with better reviews tend to have better delivery times.
        - reviews and volume: 0.00, justifies giving volume the lowest weight, size says nothing about quality.

Scope
    - Status filter: everything except canceled or unavailable, same as BQ2, BQ3 and BQ4.
    - Minimum orders: 20, to avoid ranking sellers with very few orders.

Grain
    - One row per seller, with their total orders, reviewed orders, and late handovers.
    - Each seller has a bayesian average for review score and late handover rate.
    - Each seller has a percentile for review score, late handover rate, and volume.
    - Each seller has three scores based on different weights for the three percentiles.

Bayesian average
    - Why? sellers range from 20 to 1847 orders, so plain averages rank small sellers at the extremes by chance.
    - Formula, for review score, bayesian_avg = (prior_weight × prior_mean + sum_of_scores) / (prior_weight + reviewed_orders)
    prior_weight = median reviewed orders per seller, prior_mean = overall mean score at (seller, order) grain.
    - Formula, for late handover rate, bayesian_avg = (prior_weight × prior_mean + late_handovers) / (prior_weight + orders_with_handover)
    prior_weight = median orders with handover per seller, prior_mean = overall late handover rate at (seller, order) grain.
    - Priors, weight 52 for both parts, mean score 4.099, late handover rate 5.44%.

Limitations
    - In the 1.3% of orders that have more than one seller, the review counts for each of them, even though it can't be split between them.
    - Volume favors sellers who have been on the platform longer, and the data doesn't adjust for time on the platform.
*/

with params as (
    select 20 as min_orders
),
seller_orders as (
    select
        foi.seller_key
        , foi.order_id
        , bool_or(dim_o.delivered_carrier_date_key > foi.shipping_limit_date_key) as handed_over_late
    from {{ ref('fact_order_items') }} as foi
    inner join {{ ref('dim_orders') }} as dim_o
    on foi.order_id = dim_o.order_id
    where dim_o.order_status not in ('canceled', 'unavailable')
    group by foi.seller_key, foi.order_id
),
reviews_per_order as (
    select
        order_id
        , avg(review_score) as avg_review_score
    from {{ ref('fact_reviews') }}
    group by order_id
),
seller_base as (
    select
        so.seller_key
        , count(*) as orders
        , count(rpo.avg_review_score) as reviewed_orders
        , coalesce(sum(rpo.avg_review_score), 0) as sum_of_scores
        , count(so.handed_over_late) as orders_with_handover
        , count(*) filter (where so.handed_over_late) as late_handovers
    from seller_orders as so
    left join reviews_per_order as rpo
    on so.order_id = rpo.order_id
    group by so.seller_key
),
ranked_sellers as (
    select sb.*
    from seller_base as sb
    cross join params
    where sb.orders >= params.min_orders
),
priors as (
    -- priors come from the ranked sellers: weight = median n per seller, mean = overall rate at (seller, order) grain
    select
        (percentile_cont(0.5) within group (order by reviewed_orders))::numeric as review_prior_weight
        , sum(sum_of_scores) / sum(reviewed_orders) as review_prior_mean
        , (percentile_cont(0.5) within group (order by orders_with_handover))::numeric as handover_prior_weight
        , sum(late_handovers)::numeric / sum(orders_with_handover) as handover_prior_rate
    from ranked_sellers
),
seller_bayesian as (
    select
        rs.seller_key
        , rs.orders
        , rs.reviewed_orders
        , rs.orders_with_handover
        , (p.review_prior_weight * p.review_prior_mean + rs.sum_of_scores)
            / (p.review_prior_weight + rs.reviewed_orders) as bayesian_score
        , (p.handover_prior_weight * p.handover_prior_rate + rs.late_handovers)
            / (p.handover_prior_weight + rs.orders_with_handover) as bayesian_late_rate
    from ranked_sellers as rs
    cross join priors as p
),
seller_percentiles as (
    -- 0 = worst, 1 = best on each part
    select
        sb.*
        , percent_rank() over (order by sb.bayesian_score asc) as review_pct
        , percent_rank() over (order by sb.bayesian_late_rate desc) as handover_pct
        , percent_rank() over (order by sb.orders asc) as volume_pct
    from seller_bayesian as sb
),
seller_scores as (
    select
        sp.*
        , 0.30 * review_pct + 0.30 * handover_pct + 0.40 * volume_pct as score_a
        , 0.45 * review_pct + 0.30 * handover_pct + 0.25 * volume_pct as score_b
        , (review_pct + handover_pct + volume_pct) / 3 as score_c
    from seller_percentiles as sp
)
select
    rank() over (order by ss.score_a desc) as rank_a
    , rank() over (order by ss.score_b desc) as rank_b
    , rank() over (order by ss.score_c desc) as rank_c
    , dim_s.seller_id
    , dim_s.seller_state
    , ss.orders
    , ss.reviewed_orders
    , round(ss.bayesian_score, 2) as bayesian_score
    , round(ss.bayesian_late_rate * 100, 2) as bayesian_late_handover_pct
    , round((ss.review_pct * 100)::numeric, 1) as review_pct
    , round((ss.handover_pct * 100)::numeric, 1) as handover_pct
    , round((ss.volume_pct * 100)::numeric, 1) as volume_pct
    , round((ss.score_a * 100)::numeric, 1) as score_a
    , round((ss.score_b * 100)::numeric, 1) as score_b
    , round((ss.score_c * 100)::numeric, 1) as score_c
from seller_scores as ss
inner join {{ ref('dim_sellers') }} as dim_s
on ss.seller_key = dim_s.seller_key
order by rank_b asc;

/*
Findings:

    Cohort: 3053 sellers, 814 sellers 20+ orders that got 87.8% of seller orders.

    Top 10 by score B (0.45 review + 0.30 handover + 0.25 volume), 814 ranked sellers (20+ orders).
    Percentiles: 100 = best on that part.

    rank_b  rank_a  rank_c  seller_id                           state  orders  reviewed  bayes_score  bayes_late_%  review_pct  handover_pct  volume_pct  score_b
    1       2       1       c3cfdc648177fdbbbb35635a37472c53    PR     278     277       4.41         1.46          98.8        97.9          93.0        97.1
    2       1       2       7299e27ed73d2ad986de7f7c77d919fa    MG     337     337       4.39         1.76          98.3        96.6          94.7        96.9
    3       3       3       9f505651f4a6abe901a56cdc21508025    SP     397     394       4.31         0.63          92.1        99.6          96.1        95.4
    4       4       4       a3a38f4affed601eb87a97788c949667    SC     254     251       4.34         1.58          94.6        97.3          92.1        94.8
    5       5       5       c003204e1ab016dfa150abc119207b24    SP     197     196       4.38         1.94          97.8        94.7          88.8        94.6
    6       10      6       6cd68b3ed6d59aaa9fece558ad360c0a    MG     149     149       4.36         1.41          96.9        98.3          83.5        94.0
    7       9       7       edb1ef5e36e0c8cd84eb3c9b003e486d    RJ     166     166       4.34         1.76          95.4        96.4          86.5        93.5
    8       14      10      5cf13accae3222c70a9cac40818ae839    MG     149     148       4.36         1.90          96.7        95.0          83.5        92.9
    9       17      12      12b9676b00f60f3b700e83af21824c0e    RS     134     133       4.42         2.06          98.9        93.4          81.4        92.9
    10      7       8       6edacfd9f9074789dad6d62ba7950b9c    SP     207     207       4.31         1.86          91.8        95.6          89.9        92.4

    - Robust top 5, despite the different weight sets, the top 5 sellers are the same, with minor changes in the order.
    - The difference between top 1 and 2 is 0.2 points, swapping places between score A and B.
    - Bayesian average shrinks the numbers, for the #1 seller, the score moves from 4.47 to 4.41, and the late rate from 0.72% to 1.46%.
    The late rate moves more because 2 late handovers is very few, and the prior pulls it toward the 5.44% average.
    - None of the top 10 sellers is among the top 10 by volume, so the final score is not dominated by volume.
    The 10 largest sellers (1,076–1,847 orders) rank between 30th and 466th under B. The largest seller is 258th, with a 3.95 score.
    - With 30+ orders instead of 20+ (634 sellers), 9 of the top 10 under B stay the same.
*/