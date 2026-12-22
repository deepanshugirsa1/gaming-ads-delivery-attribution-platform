-- The consent control, asserted rather than asserted-about.
--
-- Every device in fct_device_segment_membership must carry telemetry consent. This
-- is the one test in the project whose failure is a governance incident rather than
-- a data-quality one: a non-consented device in a sellable segment means behaviour
-- was used for targeting without permission.
--
-- It is written as a singular test against the published mart, not as a filter
-- check on an intermediate model, because what matters is the state of the table
-- an advertiser can buy from. A future refactor that moves the consent filter, or
-- adds a third rule family that forgets it, fails here.

select
    m.device_id,
    m.segment_key,
    p.has_telemetry_consent
from {{ ref('fct_device_segment_membership') }} m
join {{ ref('stg_device_profiles') }} p on p.device_id = m.device_id
where not p.has_telemetry_consent
