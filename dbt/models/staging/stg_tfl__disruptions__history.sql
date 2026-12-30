{{
    config(
        materialized='incremental',
        unique_key=['disruption_key', 'last_update'],
        incremental_strategy='merge',
        on_schema_change='append_new_columns',
        partition_by={
            'field': 'fetched_at',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by=['disruption_key']
    )
}}

/*
Append-only history: one row per (disruption_key, last_update), so it records
each change TfL makes, not every fetch. Existing rows are never updated.

Append-only comes from the anti-join at the bottom, not from the strategy
(dbt-bigquery has no 'append'). Only unseen versions reach the MERGE, so it
only ever inserts. The anti-join uses IS NOT DISTINCT FROM because last_update
can be NULL, and the MERGE's own `=` on unique_key would never match NULL.
*/

WITH cleaned AS (

    SELECT
        *,
        CURRENT_TIMESTAMP() AS history_loaded_at
    FROM {{ ref('base_tfl__disruptions') }}

    {% if is_incremental() %}
    WHERE fetched_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {{ var('lookback_days') }} DAY)
    {% endif %}

),

-- collapse repeat fetches of the same version, keeping the first time we saw it
versions AS (

    SELECT *
    FROM cleaned
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY disruption_key, last_update
        ORDER BY fetched_at ASC
    ) = 1

)

SELECT *
FROM versions AS s

{% if is_incremental() %}
WHERE NOT EXISTS (
    SELECT 1
    FROM {{ this }} AS h
    WHERE h.disruption_key = s.disruption_key
      AND h.last_update IS NOT DISTINCT FROM s.last_update
)
{% endif %}
