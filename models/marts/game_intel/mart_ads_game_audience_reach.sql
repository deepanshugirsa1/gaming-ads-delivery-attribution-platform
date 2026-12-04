-- Ad delivery and quest outcomes, attributed to the games the exposed users
-- actually play, beside the provider's market estimate for those games.
--
-- This is the table the Tableau dashboard reads, and it answers the question a
-- gaming or ads partnerships team asks that neither half of this project can
-- answer alone: *are we reaching the players of games that are growing?*
--
-- The fan-out is deliberate and has to be understood before the numbers are
-- used. A user who played three games on a given day appears against all three,
-- so one impression contributes to three rows. That is correct for the question
-- "how many impressions reached players of game X" -- the same impression
-- genuinely did reach a player of all three games -- and it is wrong for the
-- question "how many impressions did we serve in total". Summing impressions
-- across every game in this table therefore exceeds total impressions, by
-- design, and a singular test asserts exactly that relationship rather than
-- leaving it as a comment nobody checks.
--
-- Where a total is needed, use agg_ad_delivery_daily. Where reach by game is
-- needed, use this.

with player_game_day as (
    -- Which games each user played on each day. The link between the ads half
    -- and the gaming half of the project, and it is a real link: both sides are
    -- keyed on our own user_id, with no probabilistic step involved.
    select distinct
        user_id,
        game_id      as internal_game_id,
        started_date as activity_date
    from {{ ref('int_game_sessions') }}
),

impressions as (
    select
        i.impression_id,
        i.user_id,
        i.impressed_date,
        i.campaign_id,
        i.total_spend_usd,
        i.is_clicked
    from {{ ref('fct_ad_impressions') }} i
),

quests as (
    select
        impression_id,
        quest_format,
        was_rewarded,
        completed_view,
        met_playtime_threshold,
        orbs_granted
    from {{ ref('fct_quest_completions') }}
),

conversions as (
    select
        user_id,
        converted_date,
        count(*)                        as conversions,
        sum(conversion_value_usd)       as conversion_value_usd
    from {{ ref('fct_attributed_conversions') }}
    where is_attributed
    group by 1, 2
),

delivery as (
    select
        p.activity_date,
        p.internal_game_id,
        u.country,
        count(distinct i.impression_id)                     as impressions,
        count(distinct i.user_id)                           as reached_players,
        sum(i.total_spend_usd)                              as spend_usd,
        sum(case when i.is_clicked then 1 else 0 end)       as clicks,
        sum(case when q.was_rewarded then 1 else 0 end)     as rewarded_quests,
        sum(case when q.completed_view then 1 else 0 end)   as completed_views,
        sum(case when q.met_playtime_threshold then 1 else 0 end) as playtime_thresholds_met,
        sum(coalesce(q.orbs_granted, 0))                    as orbs_granted
    from player_game_day p
    join impressions i
        on  p.user_id       = i.user_id
        and p.activity_date = i.impressed_date
    left join quests q on i.impression_id = q.impression_id
    left join {{ ref('dim_users') }} u on p.user_id = u.user_id
    group by 1, 2, 3
),

converted as (
    select
        p.activity_date,
        p.internal_game_id,
        u.country,
        sum(c.conversions)              as conversions,
        sum(c.conversion_value_usd)     as conversion_value_usd
    from player_game_day p
    join conversions c
        on  p.user_id       = c.user_id
        and p.activity_date = c.converted_date
    left join {{ ref('dim_users') }} u on p.user_id = u.user_id
    group by 1, 2, 3
),

market as (
    select
        activity_date,
        internal_game_id,
        country,
        market_est_dau,
        market_est_downloads,
        best_category_rank,
        players                 as internal_players,
        platform_share_of_market_pct,
        coverage_status
    from {{ ref('mart_game_engagement_vs_market') }}
)

select
    d.activity_date,
    d.internal_game_id,
    d.country,

    d.impressions,
    d.reached_players,
    d.spend_usd,
    d.clicks,
    d.rewarded_quests,
    d.completed_views,
    d.playtime_thresholds_met,
    d.orbs_granted,
    coalesce(c.conversions, 0)           as conversions,
    coalesce(c.conversion_value_usd, 0)  as conversion_value_usd,

    {{ safe_div('cast(d.clicks as ' ~ decimal6() ~ ')',
                'cast(d.impressions as ' ~ decimal6() ~ ')') }} * 100 as ctr_pct,
    {{ safe_div('cast(d.rewarded_quests as ' ~ decimal6() ~ ')',
                'cast(d.impressions as ' ~ decimal6() ~ ')') }} * 100 as reward_rate_pct,
    {{ safe_div('cast(coalesce(c.conversion_value_usd, 0) as ' ~ decimal6() ~ ')',
                'cast(d.spend_usd as ' ~ decimal6() ~ ')') }}         as roas,

    m.market_est_dau,
    m.market_est_downloads,
    m.best_category_rank,
    m.internal_players,
    m.platform_share_of_market_pct,
    coalesce(m.coverage_status, 'market_estimate_missing') as coverage_status,

    -- Reach against the provider's estimate of the audience. The operational
    -- question in one column: a growing game where this is low is an
    -- opportunity, and a declining game where it is high is budget to move.
    case
        when m.market_est_dau is null or m.market_est_dau = 0 then null
        else {{ safe_div('cast(d.reached_players as ' ~ decimal6() ~ ')',
                         'cast(m.market_est_dau as ' ~ decimal6() ~ ')') }} * 100
    end as reach_vs_market_dau_pct
from delivery d
left join converted c
    on  d.activity_date    = c.activity_date
    and d.internal_game_id = c.internal_game_id
    and d.country          = c.country
left join market m
    on  d.activity_date    = m.activity_date
    and d.internal_game_id = m.internal_game_id
    and d.country          = m.country
