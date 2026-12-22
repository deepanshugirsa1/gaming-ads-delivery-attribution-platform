with source as (
    select * from {{ device_raw('device_profiles') }}
)

-- One row per device, carrying what the device itself reports: hardware class,
-- OS, market, and whether its owner consented to telemetry collection.
--
-- telemetry_consent is cast here and nowhere else. Every downstream model that
-- touches behaviour reads this column, so it has exactly one definition and a
-- string that fails to parse breaks the build rather than silently resolving to
-- false and quietly widening the addressable audience.
select
    cast(device_id as string)                   as device_id,
    lower(cast(form_factor as string))          as form_factor,
    lower(cast(model_family as string))         as model_family,
    lower(cast(tier as string))                 as tier,
    cast(memory_gb as int)                      as memory_gb,
    lower(cast(display_class as string))        as display_class,
    cast(os_build as string)                    as os_build,
    upper(cast(country as string))              as country,
    lower(cast(usage_persona as string))        as usage_persona,
    lower(cast(telemetry_consent as string)) = 'true'  as has_telemetry_consent,
    cast(enrolled_ts as timestamp)              as enrolled_at
from source
