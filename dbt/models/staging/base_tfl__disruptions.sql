{{ config(materialized='ephemeral') }}

/*
Shared cleaning for the TfL disruptions landing table, used by
stg_tfl__disruptions and stg_tfl__disruptions__history so both build
disruption_key the same way. Ephemeral: compiled into each model as a CTE,
never built as a table. Incremental filters live in the models that use it.

Landing columns are already typed (created / lastUpdate / fetched_at are
TIMESTAMP), so there is no casting here, only renaming and normalising.
*/

SELECT
    TO_HEX(
        SHA256(
            CONCAT(
                CAST(created AS STRING),
                '|',
                LOWER(TRIM(description)),
                '|',
                LOWER(TRIM(type))
            )
        )
    ) AS disruption_key,

    created,
    lastUpdate                  AS last_update,
    LOWER(TRIM(description))    AS description,
    LOWER(TRIM(category))       AS category,
    LOWER(TRIM(type))           AS type,
    closureText                 AS closure_text,
    affectedRoutes,
    affectedStops,
    meta_type,
    -- ~4,000 historical landing rows pre-date fetched_at; fall back to created
    COALESCE(fetched_at, created) AS fetched_at

FROM {{ source('landing', 'tfl_disruptions_raw') }}

WHERE created IS NOT NULL
