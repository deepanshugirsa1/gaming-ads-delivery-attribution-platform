-- One row per game session, with the player attributes and the length bucket.
--
-- The enrichment and the bucket thresholds were the two open questions that sat on this
-- model. Both are now resolved: the attributes come from dim_users, and the
-- thresholds live in dbt_project.yml rather than inside the case statement,
-- because where the line between a "short" and a "long" session falls is a
-- product judgement that someone will want to argue about, and an argument about
-- a number in version control is a pull request rather than a rewrite.
--
-- Two things worth noting for anyone reading downstream:
--
--   * The join to dim_users is a left join and `country` can be null. Dropping
--     sessions whose user is missing would quietly understate activity, and a
--     missing user is itself worth seeing.
--   * `signup_platform` is the platform the account was created on, not the
--     platform the session was played on -- we do not collect the latter. It is
--     named for what it is so nobody joins market data to it at platform grain
--     and inherits precision that was never measured.

with sessions as (
    select * from {{ ref('int_game_sessions') }}
),

users as (
    select
        user_id,
        country,
        signup_platform,
        signup_date
    from {{ ref('dim_users') }}
)

select
    s.game_session_id,
    s.user_id,
    s.game_id,
    s.started_at,
    s.ended_at,
    s.started_date,
    s.is_completed,
    s.duration_minutes,

    u.country,
    u.signup_platform,
    -- Days between signup and this session. A tenure bucket would hard-code
    -- another threshold argument; the raw day count lets a consumer pick.
    case
        when u.signup_date is not null
        then {{ dbt.datediff('u.signup_date', 's.started_date', 'day') }}
    end as account_age_days_at_session,

    -- Null for an unterminated session rather than bucketed as short: we do not
    -- know how long it ran, and calling an unknown duration "short" would bias
    -- every length distribution toward the bucket with the least information.
    case
        when s.duration_minutes is null then null
        when s.duration_minutes <= {{ var('session_short_max_minutes') }} then 'short'
        when s.duration_minutes >= {{ var('session_long_min_minutes') }} then 'long'
        else 'medium'
    end as session_length_bucket
from sessions s
left join users u on s.user_id = u.user_id
