-- One row per snapshot date: whether the market feed is fit to report on.
--
-- Everything here is a defect that is invisible in a chart but changes what the
-- chart means. Restatement rate says how much the day has already moved after
-- first publication. Modelled share says how much of it is the provider's model
-- rather than its panel. Withheld-revenue share says how incomplete a revenue
-- sum is. The rank sentinel count says how often the provider meant "unranked"
-- and emitted a zero that would otherwise read as first place.
--
-- Freshness is measured against the latest publication the pipeline has seen,
-- not against wall-clock time, for the same reason as the ads half: the dataset
-- is static and historical, so a clock-based check would mark every row
-- permanently stale and the signal would be ignored within a week.

with current_rows as (
    select * from {{ ref('int_game_intel_current') }}
),

history as (
    select * from {{ ref('stg_game_intel_market_daily') }}
),

pipeline_latest as (
    select max(provider_ingested_at) as latest_publication_at
    from history
),

per_day as (
    select
        snapshot_date,
        count(*)                                            as grain_rows,
        sum(case when was_restated then 1 else 0 end)        as restated_rows,
        sum(case when is_modeled_estimate then 1 else 0 end) as modeled_rows,
        sum(case when est_revenue_usd is null then 1 else 0 end) as withheld_revenue_rows,
        sum(case when is_rank_unranked_sentinel then 1 else 0 end) as rank_sentinel_rows,
        count(distinct provider_game_key)                   as games_covered,
        count(distinct country)                             as countries_covered,
        max(provider_ingested_at)                           as last_published_at,
        max(current_revision)                               as max_revision
    from current_rows
    group by 1
)

select
    d.snapshot_date,
    d.grain_rows,
    d.games_covered,
    d.countries_covered,
    d.max_revision,

    d.restated_rows,
    {{ safe_div('cast(d.restated_rows as ' ~ decimal6() ~ ')',
                'cast(d.grain_rows as ' ~ decimal6() ~ ')') }} * 100 as restated_pct,
    d.modeled_rows,
    {{ safe_div('cast(d.modeled_rows as ' ~ decimal6() ~ ')',
                'cast(d.grain_rows as ' ~ decimal6() ~ ')') }} * 100 as modeled_pct,
    d.withheld_revenue_rows,
    {{ safe_div('cast(d.withheld_revenue_rows as ' ~ decimal6() ~ ')',
                'cast(d.grain_rows as ' ~ decimal6() ~ ')') }} * 100 as withheld_revenue_pct,
    d.rank_sentinel_rows,

    d.last_published_at,
    p.latest_publication_at,
    {{ dbt.datediff('d.last_published_at', 'p.latest_publication_at', 'hour') }}
                                                            as hours_behind_pipeline,
    {{ dbt.datediff('d.last_published_at', 'p.latest_publication_at', 'hour') }}
        <= {{ var('game_intel_freshness_sla_hours') }}       as is_within_freshness_sla,

    -- A day is reportable when its revenue completeness and modelled share are
    -- both inside the thresholds in dbt_project.yml. The thresholds are a
    -- judgement and they live in version control where that judgement is
    -- visible, rather than in whoever is reading the dashboard's head.
    (
        {{ safe_div('cast(d.modeled_rows as ' ~ decimal6() ~ ')',
                    'cast(d.grain_rows as ' ~ decimal6() ~ ')') }} * 100
            <= {{ var('game_intel_max_modeled_pct') }}
        and {{ safe_div('cast(d.withheld_revenue_rows as ' ~ decimal6() ~ ')',
                        'cast(d.grain_rows as ' ~ decimal6() ~ ')') }} * 100
            <= {{ var('game_intel_max_withheld_revenue_pct') }}
    )                                                       as is_reportable
from per_day d
cross join pipeline_latest p
