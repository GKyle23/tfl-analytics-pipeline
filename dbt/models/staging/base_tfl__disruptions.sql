{{ config(materialized='ephemeral') }}

/*
Shared cleaning for the TfL disruptions landing table, used by
stg_tfl__disruptions and stg_tfl__disruptions__history so both build
disruption_key the same way. Ephemeral: compiled into each model as a CTE,
never built as a table. Incremental filters live in the models that use it.

Landing columns are already typed (created / lastUpdate / fetched_at are
TIMESTAMP), so there is no casting here, only renaming and normalising.

TfL sends real-time line status disruptions (tube, Elizabeth line,
Overground, DLR) with no created or lastUpdate. Each one gets an event time
instead: the first fetch of an unbroken run of fetches carrying the same
type + description, where a gap of more than 90 minutes (three missed
30-minute fetches) starts a new run. Runs are worked out over all of landing,
not the incremental window, so a run's start, and so its disruption_key,
doesn't depend on the look-back. Rows with a real created are unchanged.
*/

WITH src AS (

    SELECT
        *,
        LOWER(TRIM(description)) AS description_norm,
        LOWER(TRIM(type))        AS type_norm
    FROM {{ source('landing', 'tfl_disruptions_raw') }}

),

line_status_fetches AS (

    SELECT DISTINCT description_norm, type_norm, fetched_at
    FROM src
    WHERE created IS NULL
      AND fetched_at IS NOT NULL

),

line_status_breaks AS (

    SELECT
        *,
        COALESCE(
            TIMESTAMP_DIFF(
                fetched_at,
                LAG(fetched_at) OVER (PARTITION BY description_norm, type_norm ORDER BY fetched_at),
                MINUTE
            ) > 90,
            TRUE
        ) AS starts_run
    FROM line_status_fetches

),

line_status_runs AS (

    SELECT
        *,
        COUNTIF(starts_run) OVER (PARTITION BY description_norm, type_norm ORDER BY fetched_at) AS run_number
    FROM line_status_breaks

),

line_status_created AS (

    SELECT
        description_norm,
        type_norm,
        fetched_at,
        MIN(fetched_at) OVER (PARTITION BY description_norm, type_norm, run_number) AS run_started_at
    FROM line_status_runs

),

cleaned AS (

    SELECT
        COALESCE(s.created, l.run_started_at) AS created,
        s.created IS NULL                     AS created_from_first_fetch,
        s.lastUpdate                          AS last_update,
        s.description_norm                    AS description,
        LOWER(TRIM(s.category))               AS category,
        s.type_norm                           AS type,
        s.closureText                         AS closure_text,
        s.affectedRoutes,
        s.affectedStops,
        s.meta_type,
        -- ~4,000 historical landing rows pre-date fetched_at; fall back to created
        COALESCE(s.fetched_at, s.created)     AS fetched_at
    FROM src AS s
    LEFT JOIN line_status_created AS l
        ON  s.created IS NULL
        AND s.description_norm = l.description_norm
        AND s.type_norm = l.type_norm
        AND s.fetched_at = l.fetched_at

)

SELECT
    TO_HEX(
        SHA256(
            CONCAT(
                CAST(created AS STRING),
                '|',
                description,
                '|',
                type
            )
        )
    ) AS disruption_key,

    created,
    last_update,
    description,
    category,
    type,
    closure_text,
    affectedRoutes,
    affectedStops,
    meta_type,
    fetched_at,
    created_from_first_fetch

FROM cleaned

-- rows with neither created nor fetched_at (early landing) can't be placed in time
WHERE created IS NOT NULL
