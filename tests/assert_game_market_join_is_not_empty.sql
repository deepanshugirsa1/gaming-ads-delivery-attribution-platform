-- The engagement-to-market join must actually match something.
--
-- This test exists because its absence cost a whole build. mart_game_engagement_vs_market
-- full outer joins our sessions to the provider's estimates on (date, game, country).
-- The provider publishes uppercase ISO country codes; stg_users lowercases them. With
-- the market side left uppercase, the join matched nothing: every market row came
-- through as market_only, every session row as internal_only, and 568 tests passed,
-- because `accepted_values` on coverage_status is perfectly happy when 'both' never
-- appears, and every not_null and non_negative test still held on the rows that did.
--
-- The general lesson is that a full outer join cannot be verified by testing the
-- columns it produces. It has to be verified by asserting the overlap, because the
-- failure mode of a join is an empty intersection and an empty intersection is not a
-- null, a duplicate or a negative. So:
--
--   1. there must be at least one matched row at all, and
--   2. among game-country-days where the provider covers that country, the matched
--      share must clear a floor -- the feed plants a ~6% coverage gap, so a correct
--      join lands near 94% and anything under game_intel_min_join_match_pct means a
--      key has drifted again rather than that coverage got slightly worse.

with joined as (
    select * from {{ ref('mart_game_engagement_vs_market') }}
),

covered_countries as (
    select distinct country from {{ ref('mart_game_market_daily') }}
),

-- Rows with our own activity, restricted to countries the provider covers at all.
-- Outside those countries a non-match is correct, not a defect, so including them
-- would make the floor meaningless.
internal_in_covered as (
    select j.*
    from joined j
    join covered_countries c on j.country = c.country
    where j.sessions > 0
),

shares as (
    select
        count(*) as internal_rows,
        sum(case when coverage_status = 'both' then 1 else 0 end) as matched_rows
    from internal_in_covered
),

total_matched as (
    select sum(case when coverage_status = 'both' then 1 else 0 end) as matched_rows
    from joined
)

select
    'engagement-to-market join matched nothing at all' as failure,
    0 as matched_pct,
    t.matched_rows
from total_matched t
where t.matched_rows = 0

union all

select
    'matched share below the floor; a join key has probably drifted' as failure,
    cast({{ safe_div('cast(s.matched_rows as ' ~ decimal6() ~ ')',
                     'cast(s.internal_rows as ' ~ decimal6() ~ ')') }} * 100 as int)
        as matched_pct,
    s.matched_rows
from shares s
where s.internal_rows > 0
  and {{ safe_div('cast(s.matched_rows as ' ~ decimal6() ~ ')',
                  'cast(s.internal_rows as ' ~ decimal6() ~ ')') }} * 100
      < {{ var('game_intel_min_join_match_pct') }}
