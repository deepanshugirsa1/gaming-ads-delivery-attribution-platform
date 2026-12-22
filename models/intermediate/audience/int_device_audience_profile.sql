-- One row per device: the hardware and market attributes a segment rule can test,
-- plus the resolved owner where identity could establish one.
--
-- The join to the identity graph is deliberately a left join. A device with no
-- resolved user is still addressable inventory -- on a device-resident network the
-- device *is* the addressable unit, and requiring a person behind it would discard
-- the signed-out population, which is the cheapest audience to reach and the one a
-- user-keyed model systematically under-counts.

with profiles as (
    select * from {{ ref('stg_device_profiles') }}
),

identity as (
    select
        device_id,
        resolved_user_id,
        resolution_method,
        resolution_confidence,
        is_resolved
    from {{ ref('dim_identity_graph') }}
),

activity as (
    select
        device_id,
        sum(foreground_minutes_window)  as total_foreground_minutes_window,
        max(active_days_window)         as max_active_days_window
    from {{ ref('int_device_category_affinity') }}
    group by 1
)

select
    p.device_id,
    p.form_factor,
    p.model_family,
    p.tier,
    p.memory_gb,
    p.display_class,
    p.os_build,
    p.country,
    p.usage_persona,
    p.has_telemetry_consent,
    p.enrolled_at,

    i.resolved_user_id,
    coalesce(i.resolution_method, 'not_in_graph')   as identity_resolution_method,
    coalesce(i.is_resolved, false)                  as has_resolved_owner,

    coalesce(a.total_foreground_minutes_window, 0)  as total_foreground_minutes_window,
    coalesce(a.max_active_days_window, 0)           as active_days_window,

    -- Eligibility is consent AND evidence. A consented device we have never seen
    -- active cannot be placed in a behavioural segment honestly, and counting it
    -- would inflate every reach number sold against it.
    p.has_telemetry_consent
        and coalesce(a.max_active_days_window, 0) >= {{ var('audience_min_active_days') }}
                                                    as is_segmentation_eligible
from profiles p
left join identity i on p.device_id = i.device_id
left join activity a on p.device_id = a.device_id
