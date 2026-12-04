-- A withheld revenue estimate must stay null all the way to the mart.
--
-- The provider publishes engagement for modelled rows but withholds revenue, so
-- roughly a fifth of the feed has a null est_revenue_usd. Null means "not
-- published". Zero means "published, and it was zero". Coalescing the first into
-- the second understates every revenue roll-up by the modelled share, and the
-- resulting number is wrong in a way no range check would ever flag, because a
-- slightly-too-low revenue total looks exactly like a slightly worse month.
--
-- Fails if any row that was withheld upstream arrives at the mart as a zero.

with withheld as (
    select snapshot_id
    from {{ ref('int_game_intel_current') }}
    where est_revenue_usd is null
),

at_mart as (
    select
        m.snapshot_id,
        m.est_revenue_usd,
        m.has_published_revenue
    from {{ ref('mart_game_market_daily') }} m
    join withheld w on m.snapshot_id = w.snapshot_id
)

select
    snapshot_id,
    est_revenue_usd,
    has_published_revenue
from at_mart
where est_revenue_usd is not null
   or has_published_revenue <> 0
