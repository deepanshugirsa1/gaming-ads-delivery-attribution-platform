-- The current published estimate for each market grain: one row per
-- (snapshot_date, provider_game_key, country, platform), highest revision wins.
--
-- This is the single most consequential model in the game-intel half of the
-- project, and the reason is unglamorous. The provider restates roughly a fifth
-- of its grain rows, and a restatement arrives as a *new row with the same
-- grain*, not as an update. Any downstream sum over the raw feed therefore
-- counts those days twice -- once at the original estimate and once at the
-- revision -- and the error is invisible: the totals are plausible, they are
-- merely wrong by the restatement rate, and they drift as more revisions land.
--
-- The dedupe is a row_number() filtered in an outer select rather than QUALIFY,
-- because QUALIFY support differs between the two warehouses this project has
-- to run on.
--
-- Ties are impossible by construction (revision is unique within the grain, and
-- a unique test on the grain in the yml proves it), so there is no tiebreaker
-- here on purpose: adding one would hide a feed defect rather than surface it.

with published as (
    select * from {{ ref('stg_game_intel_market_daily') }}
),

ranked as (
    select
        *,
        row_number() over (
            partition by snapshot_date, provider_game_key, country, platform
            order by revision desc
        ) as revision_rank,
        count(*) over (
            partition by snapshot_date, provider_game_key, country, platform
        ) as publication_count,
        max(revision) over (
            partition by snapshot_date, provider_game_key, country, platform
        ) as current_revision,
        -- The first value the provider published for this grain, kept beside the
        -- current one so "how much did this day move after we first reported it"
        -- is answerable without re-reading the history. Restatement size is the
        -- honest measure of how much weight an estimate can bear.
        first_value(est_dau) over (
            partition by snapshot_date, provider_game_key, country, platform
            order by revision asc
        ) as first_published_est_dau
    from published
)

select
    snapshot_id,
    snapshot_date,
    provider_game_key,
    country,
    platform,
    est_downloads,
    est_dau,
    est_revenue_usd,
    category_rank,
    is_rank_unranked_sentinel,
    estimate_basis,
    is_modeled_estimate,
    revision                as current_revision,
    publication_count,
    publication_count > 1   as was_restated,
    first_published_est_dau,
    {{ safe_div('cast(est_dau - first_published_est_dau as ' ~ decimal6() ~ ')',
                'cast(first_published_est_dau as ' ~ decimal6() ~ ')') }} * 100
                            as restatement_pct,
    provider_ingested_at,
    publish_lag_hours
from ranked
where revision_rank = 1
