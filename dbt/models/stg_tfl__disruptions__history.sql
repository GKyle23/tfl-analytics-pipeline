{{
    config(
        materialized='incremental',
        unique_key=['disruption_key', 'last_update'],
        incremental_strategy='merge',
        partition_by={
            'field': 'fetched_at',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        cluster_by=['disruption_key'],
        alias='stg_tfl__disruptions__history_dbt'
    )
}}

/*
Append-only history: one row per (disruption_key, last_update), so it records
each change TfL makes, not every fetch. Existing rows are never updated.

Append-only comes from the anti-join at the bottom, not from the strategy
(dbt-bigquery has no 'append'). Only unseen versions reach the MERGE, so it
only ever inserts. The anti-join uses IS NOT DISTINCT FROM because last_update
can be NULL, and the MERGE's own `=` on unique_key would never match NULL.

Aliased with a _dbt suffix so it does not write into the legacy
staging.stg_tfl__disruptions__history while the two run side by side.
*/

WITH cleaned AS (

    SELECT
        TO_HEX(
            SHA256(
                CONCAT(
                    CAST(SAFE_CAST(created AS TIMESTAMP) AS STRING),
                    '|',
                    LOWER(TRIM(description)),
                    '|',
                    LOWER(TRIM(type))
                )
            )
        ) AS disruption_key,

        SAFE_CAST(created AS TIMESTAMP)     AS created,
        SAFE_CAST(lastUpdate AS TIMESTAMP)  AS last_update,
        LOWER(TRIM(description))            AS description,
        LOWER(TRIM(category))               AS category,
        LOWER(TRIM(type))                   AS type,
        SAFE_CAST(closureText AS STRING)    AS closure_text,
        affectedRoutes,
        affectedStops,
        meta_type,

        COALESCE(fetched_at, SAFE_CAST(created AS TIMESTAMP)) AS fetched_at,
        CURRENT_TIMESTAMP()                 AS history_loaded_at

    FROM {{ source('landing', 'tfl_disruptions_raw') }}

    WHERE SAFE_CAST(created AS TIMESTAMP) IS NOT NULL

    {% if is_incremental() %}
      AND fetched_at >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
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
