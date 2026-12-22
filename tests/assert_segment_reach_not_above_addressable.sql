-- Reached devices can never exceed the addressable audience.
--
-- The failure this catches is a fan-out in the device join: if a user maps to more
-- than one device, reached_devices inflates past the segment it is drawn from and
-- every reach percentage sold off this table becomes greater than 100%. The
-- int_user_primary_device collapse exists to prevent that, and this test is what
-- proves the collapse is still in place.

select
    activity_date,
    segment_key,
    addressable_devices,
    reached_devices
from {{ ref('mart_audience_reach_daily') }}
where reached_devices > addressable_devices
