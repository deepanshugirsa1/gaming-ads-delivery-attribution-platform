with source as (
    select * from {{ game_intel_raw('game_intel_market_daily') }}
)

select
    cast(snapshot_id as string)             as snapshot_id,
    cast(snapshot_date as date)             as snapshot_date,
    cast(provider_game_key as string)       as provider_game_key,
    -- Lowercased to match stg_users, which lowercases the uppercase country in
    -- raw_users.csv. The provider publishes uppercase ISO codes, so this is the
    -- one place the two conventions meet, and getting it wrong does not fail --
    -- it silently produces an empty join. That is what happened on the first
    -- build: every market row landed as market_only and every session row as
    -- internal_only, with 568 tests green, because nothing asserted that the
    -- two sides overlap at all. assert_game_market_join_is_not_empty.sql does.
    lower(cast(country as string))          as country,
    lower(cast(platform as string))         as platform,

    cast(est_downloads as int)  as est_downloads,
    cast(est_dau as int)        as est_dau,

    -- Left nullable on purpose. The provider withholds revenue on rows it
    -- modelled rather than observed, and a null there means "not published",
    -- not zero. Coalescing it here would understate every revenue roll-up
    -- downstream by the modelled share -- roughly a fifth of the feed -- and
    -- nothing would ever flag it, because zero is a perfectly valid revenue.
    cast(est_revenue_usd as {{ decimal6() }})       as est_revenue_usd,

    -- The provider emits 0 for "present in the panel but unranked". Zero is not
    -- a rank, and leaving it would make min(category_rank) return 0 for any
    -- group containing one, which reads as the top of the chart -- the exact
    -- inversion of what the sentinel means. Converted to null here, and counted
    -- in mart_game_intel_feed_quality so the rate stays visible.
    case when cast(category_rank as int) = 0
         then null
         else cast(category_rank as int)
    end                                     as category_rank,
    cast(category_rank as int) = 0 as is_rank_unranked_sentinel,

    lower(cast(estimate_basis as string))   as estimate_basis,
    lower(cast(estimate_basis as string)) = 'modeled' as is_modeled_estimate,

    cast(revision as int)       as revision,
    cast(provider_ingest_ts as timestamp)   as provider_ingested_at,

    -- How long after the snapshot date this row actually arrived. Revision 0
    -- lands the next morning; restatements land days later. This is the number
    -- that decides how far back a downstream incremental has to rebuild, and it
    -- is measured rather than assumed.
    {{ dbt.datediff(
        'cast(snapshot_date as timestamp)',
        'cast(provider_ingest_ts as timestamp)',
        'hour'
    ) }}                                    as publish_lag_hours
from source
