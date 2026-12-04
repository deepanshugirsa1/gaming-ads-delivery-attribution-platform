-- The reach table fans out by game, and that fan-out must be explainable.
--
-- mart_ads_game_audience_reach attributes each impression to every game its
-- viewer played that day, so impressions summed across games legitimately exceed
-- total impressions. That is correct for "impressions reaching players of game X"
-- and wrong for "impressions served", and the distinction only stays safe if the
-- direction of the inequality is asserted rather than described.
--
-- Two failures are caught here. If the sum is *below* distinct impressions the
-- join is dropping delivery -- a user with impressions and no session rows, or a
-- date mismatch. If the sum exceeds a hard ceiling the fan-out has stopped being
-- a fan-out and become a duplication bug: nobody plays more than every game in
-- the catalogue in one day, so the sum cannot exceed impressions times the number
-- of distinct games.

with reach as (
    select
        sum(impressions)            as reach_impressions,
        count(distinct internal_game_id) as games
    from {{ ref('mart_ads_game_audience_reach') }}
),

delivered as (
    -- Only impressions served to a user who played something that day can appear
    -- in the reach table at all; impressions to users with no session that day
    -- have no game to attribute to and are correctly absent.
    select count(distinct i.impression_id) as impressions
    from {{ ref('fct_ad_impressions') }} i
    join (
        select distinct user_id, started_date
        from {{ ref('int_game_sessions') }}
    ) s
        on  i.user_id        = s.user_id
        and i.impressed_date = s.started_date
)

select
    'reach impressions below attributable delivery' as failure,
    r.reach_impressions,
    d.impressions as attributable_impressions
from reach r
cross join delivered d
where r.reach_impressions < d.impressions

union all

select
    'reach impressions exceed the fan-out ceiling' as failure,
    r.reach_impressions,
    d.impressions as attributable_impressions
from reach r
cross join delivered d
where r.reach_impressions > d.impressions * r.games
