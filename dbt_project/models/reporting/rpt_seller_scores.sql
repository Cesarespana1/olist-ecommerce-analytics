/* 
    Seller ranking for the Power BI BQ5 page. 
    Same logic as analyses/bq5_best_sellers.sql; findings live there.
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
        rs.*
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
    rank() over (order by ss.score_b desc) as rank_b
    , rank() over (order by ss.score_a desc) as rank_a
    , rank() over (order by ss.score_c desc) as rank_c
    , ss.seller_key
    -- volume and raw counts
    , ss.orders
    , ss.reviewed_orders
    , ss.orders_with_handover
    , ss.late_handovers
    -- reviews: plain vs bayesian (1-5 scale)
    , ss.sum_of_scores / nullif(ss.reviewed_orders, 0) as plain_avg_score
    , ss.bayesian_score
    -- handovers: plain vs bayesian (0-100 scale)
    , ss.late_handovers * 100.0 / nullif(ss.orders_with_handover, 0) as plain_late_handover_pct
    , ss.bayesian_late_rate * 100 as bayesian_late_handover_pct
    -- percentiles (0-100, 100 = best)
    , ss.review_pct * 100 as review_pct
    , ss.handover_pct * 100 as handover_pct
    , ss.volume_pct * 100 as volume_pct
    -- composite scores (0-100, 100 = best)
    , (ss.score_a * 100)::numeric as score_a
    , (ss.score_b * 100)::numeric as score_b
    , (ss.score_c * 100)::numeric as score_c
    -- score b components
    , ss.review_pct * 45 as review_contribution
    , ss.handover_pct * 30 as handover_contribution
    , ss.volume_pct * 25 as volume_contribution
from seller_scores as ss