{{
    config(
        materialized='table',
        schema='core',
        partition_by={
            'field': 'created',
            'data_type': 'timestamp',
            'granularity': 'day'
        }
    )
}}

/*
One row per disruption, left-joined to the observed weather for the hour the
disruption was created. Weather columns are NULL when no observation exists for
that hour yet. Rebuilt in full.
*/

WITH disruptions AS (

    SELECT
        disruption_key,
        last_update,
        description,
        type,
        category,
        affectedStops,
        created,
        TIMESTAMP_TRUNC(created, HOUR) AS created_hour
    FROM {{ ref('stg_tfl__disruptions_merge') }}

),

weather AS (

    SELECT
        weather_hour,
        temperature_2m,
        precipitation,
        wind_speed_10m,
        relative_humidity_2m
    FROM {{ ref('stg_weather__hourly') }}
    WHERE NOT is_forecast

)

SELECT
    d.disruption_key,
    d.created,
    d.last_update,
    d.description,
    d.type,
    d.category,
    d.affectedStops,
    w.weather_hour,
    w.temperature_2m,
    w.precipitation,
    w.wind_speed_10m
FROM disruptions AS d
LEFT JOIN weather AS w
    ON d.created_hour = w.weather_hour
