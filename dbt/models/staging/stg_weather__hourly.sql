{{
    config(
        materialized='incremental',
        unique_key='weather_hour',
        incremental_strategy='merge',
        partition_by={
            'field': 'weather_hour',
            'data_type': 'timestamp',
            'granularity': 'day'
        },
        alias='stg_weather__hourly_dbt'
    )
}}

/*
One row per weather_hour at London (51.5072, -0.1276), upserted incrementally
(MERGE on weather_hour). Incremental runs read only the last 7 days of landing
by fetched_at.

Open-Meteo returns past_days + forecast_days in one payload, so every hour is
fetched many times. Rows whose hour is later than the fetch are forecasts.
Dedupe keeps one row per hour: an observation always beats a forecast, then the
latest fetch wins. The same rule holds across runs: an hour's observation is
fetched after the hour ends, and forecasts of it are fetched before, so a later
batch can never hold only a forecast for an hour already stored as observed.

Aliased with a _dbt suffix so it does not overwrite the legacy
staging.stg_weather__hourly while the two run side by side.
*/

WITH cleaned AS (

    SELECT
        time                                        AS weather_hour,
        -- backfilled history has no fetched_at (and no overlap with fetched
        -- rows); it is archive data, so treat it as observed, not NULL
        COALESCE(time > SAFE_CAST(fetched_at AS TIMESTAMP), FALSE) AS is_forecast,
        SAFE_CAST(temperature_2m AS FLOAT64)        AS temperature_2m,
        SAFE_CAST(precipitation AS FLOAT64)         AS precipitation,
        SAFE_CAST(wind_speed_10m AS FLOAT64)        AS wind_speed_10m,
        SAFE_CAST(relative_humidity_2m AS FLOAT64)  AS relative_humidity_2m,
        SAFE_CAST(latitude AS FLOAT64)              AS latitude,
        SAFE_CAST(longitude AS FLOAT64)             AS longitude,
        SAFE_CAST(fetched_at AS TIMESTAMP)          AS fetched_at,
        CURRENT_TIMESTAMP()                         AS stg_loaded_at

    FROM {{ source('landing', 'weather_raw') }}

    WHERE time IS NOT NULL

    {% if is_incremental() %}
      AND SAFE_CAST(fetched_at AS TIMESTAMP) >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 7 DAY)
    {% endif %}

)

SELECT *
FROM cleaned
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY weather_hour
    ORDER BY is_forecast ASC, fetched_at DESC
) = 1
