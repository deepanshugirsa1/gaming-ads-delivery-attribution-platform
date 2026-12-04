-- Published market estimates, current revision only, joined to our internal
-- game_id where one resolves. One row per (snapshot_date, provider_game_key,
-- country, platform).
--
-- Left join from the market side, not an inner join to the match: a game the
-- provider tracks and we do not carry still belongs in the market table. Its
-- internal_game_id is simply null, and that null is information.

with market as (
    select * from {{ ref('int_game_intel_current') }}
),

match as (
    select
        provider_game_key,
        internal_game_id,
        provider_game_name,
        publisher_name,
        genre,
        match_method
    from {{ ref('int_game_provider_match') }}
    where provider_game_key is not null
)

select
    m.snapshot_id,
    m.snapshot_date,
    m.provider_game_key,
    g.provider_game_name,
    g.publisher_name,
    g.genre,
    g.internal_game_id,
    g.internal_game_id is not null as is_mapped_to_internal_game,
    coalesce(g.match_method, 'unmatched') as match_method,

    m.country,
    m.platform,

    m.est_dau,
    m.est_downloads,
    m.est_revenue_usd,
    m.is_modeled_estimate,
    -- Revenue is only summable across rows where the provider published it.
    -- Carrying the publishable row count beside the sum means a consumer can
    -- tell a genuine zero from a partially-withheld total, which a bare sum
    -- cannot express.
    case when m.est_revenue_usd is not null then 1 else 0 end as has_published_revenue,

    m.category_rank,
    m.is_rank_unranked_sentinel,

    m.current_revision,
    m.publication_count,
    m.was_restated,
    m.first_published_est_dau,
    m.restatement_pct,
    m.publish_lag_hours
from market m
left join match g
    on m.provider_game_key = g.provider_game_key
