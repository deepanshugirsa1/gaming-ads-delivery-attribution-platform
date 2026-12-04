-- How much of each side the entity resolution actually reaches, by method.
--
-- This exists because a match rate quoted as a single percentage is close to
-- meaningless. "94% matched" could be 94% of titles with the long tail missing,
-- or 94% of volume with half the titles missing, and those two situations call
-- for different work. So this model reports titles and the activity behind them
-- side by side, split by how each match was earned -- deterministic rule,
-- curated alias, or not at all.
--
-- The unmatched rows are the deliverable here, not a footnote. A provider_only
-- row is inventory we have no demand signal for; an internal_only row is
-- activity we cannot benchmark. Both are things a person would want to go fix.

with match as (
    select * from {{ ref('int_game_provider_match') }}
),

internal_activity as (
    select
        game_id as internal_game_id,
        count(*)                         as session_events,
        count(distinct user_id)          as distinct_users
    from {{ ref('stg_game_session_events') }}
    group by 1
),

provider_activity as (
    select
        provider_game_key,
        count(*)                         as market_rows,
        sum(est_dau)                     as est_dau_total
    from {{ ref('int_game_intel_current') }}
    group by 1
),

joined as (
    select
        m.match_side,
        m.match_method,
        m.internal_game_id,
        m.provider_game_key,
        coalesce(ia.session_events, 0)   as session_events,
        coalesce(ia.distinct_users, 0)   as distinct_users,
        coalesce(pa.market_rows, 0)      as market_rows,
        coalesce(pa.est_dau_total, 0)    as est_dau_total
    from match m
    left join internal_activity ia on m.internal_game_id = ia.internal_game_id
    left join provider_activity pa on m.provider_game_key = pa.provider_game_key
),

totals as (
    select
        sum(session_events) as all_session_events,
        sum(est_dau_total)  as all_est_dau
    from joined
)

select
    j.match_side,
    j.match_method,
    count(*)                                as game_entities,
    sum(j.session_events)                   as session_events,
    sum(j.distinct_users)                   as distinct_users,
    sum(j.market_rows)                      as market_rows,
    sum(j.est_dau_total)                    as est_dau_total,
    -- Share of our own activity, and share of the provider's estimated
    -- audience, that this bucket accounts for. The two will not agree, and the
    -- gap between them is the useful part.
    {{ safe_div('cast(sum(j.session_events) as ' ~ decimal6() ~ ')',
                'cast(t.all_session_events as ' ~ decimal6() ~ ')') }} * 100
                                            as pct_of_internal_session_events,
    {{ safe_div('cast(sum(j.est_dau_total) as ' ~ decimal6() ~ ')',
                'cast(t.all_est_dau as ' ~ decimal6() ~ ')') }} * 100
                                            as pct_of_provider_est_dau
from joined j
cross join totals t
group by j.match_side, j.match_method, t.all_session_events, t.all_est_dau
