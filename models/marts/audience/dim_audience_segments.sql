-- The segment catalogue: one row per sellable segment, with the rule that defines
-- it rendered as text.
--
-- The rule lives in a seed rather than in SQL so that adding a segment is a data
-- change reviewed in a pull request, not a model change. The rendered definition
-- column exists because the first question any advertiser asks about a segment is
-- "what counts as one", and the honest answer should come out of the warehouse
-- rather than out of a slide someone wrote last quarter.

with rules as (
    select * from {{ ref('audience_segment_rules') }}
)

select
    segment_key,
    segment_name,
    segment_family,
    nullif(app_category, '')        as app_category,
    min_minutes_window,
    min_active_days,
    nullif(required_form_factor, '') as required_form_factor,
    nullif(required_tier, '')        as required_tier,
    min_memory_gb,
    rule_notes,

    case
        when segment_family = 'behavioural' then
            concat(
                'at least ', cast(min_minutes_window as string),
                ' foreground minutes of ', app_category,
                ' across at least ', cast(min_active_days as string),
                ' active days in the trailing window'
            )
        else
            concat(
                'device is a ', coalesce(required_tier, 'any'),
                ' ', coalesce(required_form_factor, 'device'),
                ' with at least ', cast(min_memory_gb as string),
                'GB memory and at least ', cast(min_active_days as string),
                ' active days'
            )
    end as segment_definition
from rules
