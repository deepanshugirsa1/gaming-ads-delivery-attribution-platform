{#
    Resolves a raw device-telemetry feed for the active target.

    Identical contract to ads_raw(): the device feed is generated to disk rather
    than seeded, because one run of the daily table is a third of a million rows
    at default scale and that does not belong in version control.

    all_varchar=true for the same reason as ads_raw -- CSV type inference samples
    rows, and telemetry_consent is a text 'true'/'false' that must cast the same
    way on both warehouses. Typing happens in staging, in one place.
#}

{% macro device_raw(table_name) -%}
    {%- if target.type == 'duckdb' -%}
        read_csv_auto('{{ var("device_raw_path") }}/{{ table_name }}/*.csv.gz', all_varchar=true)
    {%- elif target.type == 'bigquery' -%}
        `{{ target.project }}.{{ var("device_raw_dataset") }}.{{ table_name }}`
    {%- else -%}
        {{ exceptions.raise_compiler_error(
            "device_raw() supports duckdb and bigquery; got target.type = " ~ target.type
        ) }}
    {%- endif -%}
{%- endmacro %}
