-- The market grain must be unique after revision dedupe.
--
-- This is the test the whole game-intel layer rests on. The provider restates
-- about a fifth of its rows, and a restatement arrives as a second row with the
-- same (snapshot_date, game, country, platform). If the dedupe in
-- int_game_intel_current ever stops working -- a changed partition key, a new
-- revision column, a provider that starts emitting ties -- every downstream sum
-- inflates by the restatement rate, and nothing else in the project would
-- notice, because the inflated totals are entirely plausible.

select
    snapshot_date,
    provider_game_key,
    country,
    platform,
    count(*) as rows_at_grain
from {{ ref('int_game_intel_current') }}
group by 1, 2, 3, 4
having count(*) > 1
