{{
    config(
        materialized='incremental',
        unique_key='weather_hour',
        incremental_strategy='merge',
        partition_by={
            'field': 'weather_hour',
            'data_type': 'timestamp',
            'granularity': 'day'
        }
    )
}}

/*
One row per weather_hour at London (51.5072, -0.1276), upserted incrementally
(MERGE on weather_hour). Incremental runs read the last `lookback_days`
(default 7) of landing by fetched_at.

Open-Meteo returns past_days + forecast_days in one payload, so every hour is
fetched many times. Rows whose hour is later than the fetch are forecasts.
Dedupe keeps one row per hour: an observation always beats a forecast, then the
latest fetch wins. The same rule holds across runs: an hour's observation is
fetched after the hour ends, and forecasts of it are fetched before, so a later
batch can never hold only a forecast for an hour already stored as observed.

Files written before ingestion added fetched_at (16 Dec 2025 to 24 Feb 2026)
are ordinary hourly fetches, forecasts included, not archive data. Their fetch
time is recovered from the file path (.../YYYY/MM/DD/HH/), which matches
TIMESTAMP_TRUNC(fetched_at, HOUR) for every row that does have fetched_at.
*/

WITH source AS (

    SELECT
        *,
        COALESCE(
            fetched_at,
            PARSE_TIMESTAMP(
                '%Y/%m/%d/%H',
                REGEXP_EXTRACT(_FILE_NAME, r'/(\d{4}/\d{2}/\d{2}/\d{2})/')
            )
        ) AS fetched_at_filled
    FROM {{ source('landing', 'weather_raw') }}

),

cleaned AS (

    SELECT
        time                                        AS weather_hour,
        time > fetched_at_filled                    AS is_forecast,
        temperature_2m,
        precipitation,
        wind_speed_10m,
        -- INT64 in landing; kept FLOAT64 to match the existing table
        CAST(relative_humidity_2m AS FLOAT64)       AS relative_humidity_2m,
        latitude,
        longitude,
        fetched_at_filled                           AS fetched_at,
        CURRENT_TIMESTAMP()                         AS stg_loaded_at

    FROM source

    WHERE time IS NOT NULL

    {% if is_incremental() %}
      AND fetched_at_filled >=TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL {{ var('lookback_days') }} DAY)
    {% endif %}

)

SELECT *
FROM cleaned
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY weather_hour
    ORDER BY is_forecast ASC, fetched_at DESC
) = 1
