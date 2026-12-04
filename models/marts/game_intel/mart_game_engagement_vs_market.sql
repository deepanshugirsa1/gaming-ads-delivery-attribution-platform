-- Our own engagement with a game beside the provider's estimate of that game's
-- market, per game, country and day.
--
-- Two modelling decisions here are worth stating, because both are places where
-- a more precise-looking answer would be a less honest one.
--
-- First, the join is at (date, internal_game_id, country) and the market side
-- is summed across platforms. The provider publishes per platform; our session
-- events do not carry the platform the session was played on -- dim_users has a
-- *signup* platform, which is not the same thing and would be wrong more often
-- than it was right. Joining at platform grain would therefore attach real
-- provider precision to an invented internal dimension. The platform split
-- stays available in mart_game_market_daily for anyone who needs it.
--
-- Second, the spine is a full outer join of the two sides. A game-country-day
-- with sessions and no estimate is a coverage gap, and a game-country-day with
-- an estimate and no sessions is a market we have no presence in. Both are rows
-- someone would act on, and an inner join would delete both silently while
-- making every remaining ratio look better than it is.

with sessions as (
    select
        s.started_date          as activity_date,
        s.game_id               as internal_game_id,
        u.country,
        count(*)                        as sessions,
        count(distinct s.user_id)       as players,
        sum(coalesce(s.duration_minutes, 0)) as playtime_minutes,
        sum(case when s.is_completed then 0 else 1 end) as unterminated_sessions
    from {{ ref('int_game_sessions') }} s
    left join {{ ref('dim_users') }} u on s.user_id = u.user_id
    group by 1, 2, 3
),

market as (
    select
        snapshot_date           as activity_date,
        internal_game_id,
        country,
        sum(est_dau)            as market_est_dau,
        sum(est_downloads)      as market_est_downloads,
        -- Summed only over rows the provider actually published revenue for,
        -- with the count carried so a consumer can see how complete the sum is.
        sum(est_revenue_usd)    as market_est_revenue_usd,
        sum(has_published_revenue) as revenue_rows_published,
        count(*)                as market_rows,
        sum(case when is_modeled_estimate then 1 else 0 end) as modeled_rows,
        min(category_rank)      as best_category_rank,
        max(case when was_restated then 1 else 0 end) = 1 as any_estimate_restated
    from {{ ref('mart_game_market_daily') }}
    where internal_game_id is not null
    group by 1, 2, 3
)

select
    coalesce(s.activity_date, m.activity_date)         as activity_date,
    coalesce(s.internal_game_id, m.internal_game_id)   as internal_game_id,
    coalesce(s.country, m.country)                     as country,

    coalesce(s.sessions, 0)                            as sessions,
    coalesce(s.players, 0)                             as players,
    coalesce(s.playtime_minutes, 0)                    as playtime_minutes,
    coalesce(s.unterminated_sessions, 0)               as unterminated_sessions,

    m.market_est_dau,
    m.market_est_downloads,
    m.market_est_revenue_usd,
    m.revenue_rows_published,
    m.modeled_rows,
    m.best_category_rank,
    coalesce(m.any_estimate_restated, false)           as any_estimate_restated,

    -- Our players as a share of the provider's estimated daily audience. This is
    -- the number the whole model exists to produce: it is the closest available
    -- answer to "how much of this game's player base is reachable here".
    -- Deliberately left null rather than zero when there is no estimate, so a
    -- coverage gap never reads as zero penetration.
    case
        when m.market_est_dau is null or m.market_est_dau = 0 then null
        else {{ safe_div('cast(coalesce(s.players, 0) as ' ~ decimal6() ~ ')',
                         'cast(m.market_est_dau as ' ~ decimal6() ~ ')') }} * 100
    end                                                as platform_share_of_market_pct,

    case
        when s.activity_date is not null and m.activity_date is not null then 'both'
        when s.activity_date is not null then 'internal_only_no_market_estimate'
        else 'market_only_no_internal_activity'
    end                                                as coverage_status
from sessions s
full outer join market m
    on  s.activity_date     = m.activity_date
    and s.internal_game_id  = m.internal_game_id
    and s.country           = m.country
