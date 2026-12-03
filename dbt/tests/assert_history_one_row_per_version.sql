-- unique over (disruption_key, last_update). GROUP BY treats NULL last_update
-- values as equal, so duplicated NULL versions are caught too.
SELECT
    disruption_key,
    last_update,
    COUNT(*) AS row_count
FROM {{ ref('stg_tfl__disruptions__history') }}
GROUP BY disruption_key, last_update
HAVING COUNT(*) > 1
