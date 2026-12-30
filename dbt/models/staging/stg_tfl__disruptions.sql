{{
    config(
        materialized='incremental',
        unique_key='disruption_key',
        incremental_strategy='merge',
        on_schema_change='append_new_columns',
        partition_by={
            'field': 'created',
            'data_type': 'timestamp',
            'granularity': 'day'
        }
    )
}}

/*
Current-state staging table: one row per disruption_key, upserted from the
landing raw table. disruption_key makes re-runs idempotent.

Incremental runs read the last `lookback_days` (default 7) of landing by
fetched_at. Every matched row in that window is rewritten on each run, so
stg_loaded_at is the last run that saw the disruption, not the last change.
*/

WITH cleaned AS (

    SELECT
        *,
        CURRENT_TIMESTAMP() AS stg_loaded_at
    FROM {{ ref('base_tfl__disruptions') }}

    {% if is_incremental() %}
    WHERE fetched_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {{ var('lookback_days') }} DAY)
    {% endif %}

)

SELECT *
FROM cleaned
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY disruption_key
    ORDER BY last_update DESC, fetched_at DESC
) = 1
