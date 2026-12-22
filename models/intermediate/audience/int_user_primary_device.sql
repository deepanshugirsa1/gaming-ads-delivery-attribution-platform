-- One device per resolved user: the device with the most observed sessions.
--
-- Why this model has to exist. The ad feeds in this project log an impression
-- against a user_id; the telemetry feed logs behaviour against a device_id. To
-- report delivery by audience segment, the two have to meet, and a user with three
-- devices would otherwise multiply every impression by three.
--
-- The rule is "the device the person actually uses", resolved by observed sessions,
-- with device_id as the tiebreaker so the choice is stable across runs rather than
-- depending on scan order. Ties are rare and the tiebreaker is arbitrary; what
-- matters is that the same device wins on every build, because an audience whose
-- membership flickers between runs cannot be sold against.
--
-- The honest limitation, stated here rather than discovered later: on a genuinely
-- device-resident ad network the impression would carry the device_id natively and
-- this collapse would not be needed. It is a property of this dataset, not a
-- modelling preference, and it means segment-level delivery under-counts
-- multi-device households.

with graph as (
    select
        device_id,
        resolved_user_id,
        observed_sessions
    from {{ ref('dim_identity_graph') }}
    where resolved_user_id is not null
),

ranked as (
    select
        resolved_user_id,
        device_id,
        observed_sessions,
        row_number() over (
            partition by resolved_user_id
            order by observed_sessions desc, device_id
        ) as device_rank,
        count(*) over (partition by resolved_user_id) as devices_for_user
    from graph
)

select
    resolved_user_id            as user_id,
    device_id                   as primary_device_id,
    observed_sessions           as primary_device_sessions,
    devices_for_user
from ranked
where device_rank = 1
