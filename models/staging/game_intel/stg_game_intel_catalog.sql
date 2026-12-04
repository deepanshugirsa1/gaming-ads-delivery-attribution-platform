with source as (
    select * from {{ game_intel_raw('game_intel_catalog') }}
)

select
    cast(provider_game_key as string)       as provider_game_key,
    cast(provider_game_name as string)      as provider_game_name,
    -- Normalised once, here, so every downstream match uses the same spelling.
    -- Doing it at each join site is how two models end up disagreeing about
    -- whether a game matched.
    {{ normalize_game_name('cast(provider_game_name as string)') }}
                                            as provider_game_name_normalized,
    cast(publisher_name as string)          as publisher_name,
    lower(cast(genre as string))            as genre,
    lower(cast(platform as string))         as platform,
    cast(first_tracked_date as date)        as first_tracked_date,
    cast(provider_ingest_ts as timestamp)   as provider_ingested_at
from source
