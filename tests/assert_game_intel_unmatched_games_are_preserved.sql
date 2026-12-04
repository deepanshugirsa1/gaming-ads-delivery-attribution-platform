-- Entity resolution must never delete a game.
--
-- The provider's catalogue contains titles nobody on our platform plays, and our
-- session events could contain a game the provider does not track. Both
-- populations have to survive into int_game_provider_match, because both are the
-- coverage story. The failure this guards against is the easy one to write: an
-- inner join between the two sides, which makes the unmatched rows vanish and
-- makes every coverage percentage look like 100%.
--
-- Fails if either side loses an entity between its source and the match model.

with internal_source as (
    select count(distinct game_id) as n from {{ ref('stg_game_session_events') }}
),

provider_source as (
    select count(distinct provider_game_key) as n from {{ ref('stg_game_intel_catalog') }}
),

internal_in_match as (
    select count(distinct internal_game_id) as n
    from {{ ref('int_game_provider_match') }}
    where internal_game_id is not null
),

provider_in_match as (
    select count(distinct provider_game_key) as n
    from {{ ref('int_game_provider_match') }}
    where provider_game_key is not null
)

select
    'internal games lost in entity resolution' as failure,
    s.n as source_entities,
    m.n as match_entities
from internal_source s
cross join internal_in_match m
where m.n < s.n

union all

select
    'provider games lost in entity resolution' as failure,
    s.n as source_entities,
    m.n as match_entities
from provider_source s
cross join provider_in_match m
where m.n < s.n
