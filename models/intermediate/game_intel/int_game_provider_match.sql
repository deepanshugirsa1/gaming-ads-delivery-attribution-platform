-- Resolves our internal game_id to the provider's game key.
--
-- Two-stage resolution, and the stages are deliberately separate:
--
--   1. `exact_normalized` -- our game_id equals the provider's title once both
--      are lowercased and stripped to alphanumerics. This reaches the titles
--      whose slug is just the name (fortnite, minecraft, valorant) and needs no
--      maintenance.
--
--   2. `alias` -- a row in the committed crosswalk seed, each with a written
--      reason and the date it was added. This reaches the titles whose slug is
--      an abbreviation or an initialism (cs2, league, tft, apex), which no
--      deterministic rule can recover without guessing.
--
-- Anything neither stage reaches stays in this model with match_method
-- 'unmatched' and a null provider key. That is the whole point: an inner join
-- here would silently delete both the games we have activity for and no market
-- estimate, and the games the provider tracks that nobody here plays. Those two
-- populations are the coverage story, and the coverage story is what tells you
-- whether a market comparison can be trusted at all.
--
-- The model is a full outer join for the same reason. Each side keeps its
-- unmatched rows, and `match_side` records which direction a row came from.

with internal_games as (
    select distinct
        game_id as internal_game_id,
        {{ normalize_game_name('game_id') }} as internal_game_id_normalized
    from {{ ref('stg_game_session_events') }}
),

provider_games as (
    select distinct
        provider_game_key,
        provider_game_name,
        provider_game_name_normalized,
        publisher_name,
        genre
    from {{ ref('stg_game_intel_catalog') }}
),

aliases as (
    select
        internal_game_id,
        provider_game_key,
        alias_reason
    from {{ ref('game_intel_game_aliases') }}
),

-- Stage 1. Deterministic rule.
exact_matches as (
    select
        i.internal_game_id,
        p.provider_game_key,
        'exact_normalized' as match_method,
        cast(null as string) as match_reason
    from internal_games i
    join provider_games p
        on i.internal_game_id_normalized = p.provider_game_name_normalized
),

-- Stage 2. Curated exceptions, and only for games the rule did not already
-- reach. Ordering it this way means an alias row for a title that later becomes
-- an exact match is harmless rather than a duplicate: the rule wins, and the
-- crosswalk row simply stops being used.
alias_matches as (
    select
        a.internal_game_id,
        a.provider_game_key,
        'alias' as match_method,
        a.alias_reason as match_reason
    from aliases a
    left join exact_matches e
        on a.internal_game_id = e.internal_game_id
    where e.internal_game_id is null
),

resolved as (
    select * from exact_matches
    union all
    select * from alias_matches
),

-- Each of the three populations is assembled explicitly rather than falling out
-- of a join's null pattern. A full outer join would produce the same rows, but
-- which side a null came from would have to be inferred by the reader, and the
-- unmatched populations are the part of this model people actually need to
-- understand.
matched as (
    select
        r.internal_game_id,
        r.provider_game_key,
        p.provider_game_name,
        p.publisher_name,
        p.genre,
        r.match_method,
        r.match_reason,
        'matched' as match_side
    from resolved r
    join provider_games p
        on r.provider_game_key = p.provider_game_key
),

internal_only as (
    select
        i.internal_game_id,
        cast(null as string) as provider_game_key,
        cast(null as string) as provider_game_name,
        cast(null as string) as publisher_name,
        cast(null as string) as genre,
        'unmatched'          as match_method,
        cast(null as string) as match_reason,
        'internal_only'      as match_side
    from internal_games i
    left join resolved r
        on i.internal_game_id = r.internal_game_id
    where r.internal_game_id is null
),

provider_only as (
    select
        cast(null as string) as internal_game_id,
        p.provider_game_key,
        p.provider_game_name,
        p.publisher_name,
        p.genre,
        'unmatched'          as match_method,
        cast(null as string) as match_reason,
        'provider_only'      as match_side
    from provider_games p
    left join resolved r
        on p.provider_game_key = r.provider_game_key
    where r.provider_game_key is null
)

select * from matched
union all
select * from internal_only
union all
select * from provider_only
