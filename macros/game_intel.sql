{#
    Name normalisation for third-party game titles.

    The provider spells a game the way its publisher markets it -- "Counter-Strike 2",
    "Call of Duty: Mobile", "Honkai: Star Rail". We spell it the way our own clients
    emit it -- `cs2`, `fortnite`, `league`. Resolving the two is an entity-resolution
    problem, and it is handled in two stages on purpose:

      1. This macro: a deterministic rule. Lowercase, then strip everything that is
         not a letter or a digit. "VALORANT" -> "valorant", "Minecraft" -> "minecraft".
         It is pure, reproducible, and it needs no human to maintain.

      2. A committed crosswalk seed (`game_intel_game_aliases.csv`) for the titles the
         rule cannot reach, each with a written reason and the date it was added.

    The split matters. A fuzzy matcher would resolve `cs2` to "Counter-Strike 2" and
    also, on a bad day, `league` to "Legends of Runeterra", and nobody would know
    which matches were earned and which were guessed. A deterministic rule plus a
    reviewable exception list means every single match can be explained in code
    review, and the exception list is the audit trail.
#}

{% macro normalize_game_name(column_name) -%}
    {%- if target.type == 'duckdb' -%}
        regexp_replace(lower({{ column_name }}), '[^a-z0-9]', '', 'g')
    {%- elif target.type == 'bigquery' -%}
        regexp_replace(lower({{ column_name }}), r'[^a-z0-9]', '')
    {%- else -%}
        {{ exceptions.raise_compiler_error(
            "normalize_game_name() supports duckdb and bigquery; got target.type = " ~ target.type
        ) }}
    {%- endif -%}
{%- endmacro %}


{#
    Resolves a raw game-intel feed for the active target, mirroring ads_raw().
    Kept as its own macro rather than reusing ads_raw() because the two feeds land
    in different datasets and folders, and a single macro taking a dataset argument
    would make every call site read as though the dataset were a free choice.
#}
{% macro game_intel_raw(table_name) -%}
    {%- if target.type == 'duckdb' -%}
        read_csv_auto('{{ var("game_intel_raw_path") }}/{{ table_name }}/*.csv.gz', all_varchar=true)
    {%- elif target.type == 'bigquery' -%}
        `{{ target.project }}.{{ var("game_intel_raw_dataset") }}.{{ table_name }}`
    {%- else -%}
        {{ exceptions.raise_compiler_error(
            "game_intel_raw() supports duckdb and bigquery; got target.type = " ~ target.type
        ) }}
    {%- endif -%}
{%- endmacro %}
