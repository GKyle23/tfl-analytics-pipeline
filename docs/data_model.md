# Data Model – TFL Analytics Pipeline

All tables live in `tfl-data-pipeline-<env>` except `landing`, which lives only in prod (`tfl-data-pipeline`). See [scaffold.md](scaffold.md) §2.

Every model is built by dbt (`dbt/models/`). Column descriptions and tests live in [`dbt/models/schema.yml`](../dbt/models/schema.yml); run `cd dbt && dbt docs generate && dbt docs serve` to browse them with lineage. This page covers what the YAML doesn't: how the tables fit together and why.

## Lineage

```
landing.tfl-disruptions-raw ──> base_tfl__disruptions ──┬──> staging.stg_tfl__disruptions ──────────┐
                                (ephemeral)             └──> staging.stg_tfl__disruptions__history   ├──> core.core_tfl__disruptions__weather
landing.weather-raw ──────────────────────────────────────> staging.stg_weather__hourly ──────────┘
```

`base_tfl__disruptions` is compiled into both disruptions models as a CTE; it is never a table. It exists so both build `disruption_key` from the same code.

## Keys

**`disruption_key`** = `SHA256(created | lower(trim(description)) | lower(trim(type)))`, hex-encoded.

The TfL disruption endpoint has no stable id. `created` + `type` + `description` is the best available natural key. Known limitation: if TfL edits a description in place, the hash changes and the disruption appears as a new row; the old row is never updated or closed.

**Line status disruptions without `created`.** TfL sends real-time line status disruptions (tube, Elizabeth line, Overground, DLR; `category = 'realtime'`) with no `created` or `lastUpdate`. They used to be dropped, which was 2–31% of rows a day in December 2026. Now `created` is taken from the fetches. It is the first fetch of an unbroken run of fetches carrying the same type and description, where a gap of more than 90 minutes starts a new run, and `created_from_first_fetch` is TRUE.

- **Why the whole of landing:** runs are computed over all of it, not the incremental window, so a key never depends on the look-back. No run has lasted 7 days.
- **Accuracy:** `created` is accurate to the 30-minute fetch, not the minute.
- **Wording changes:** TfL rewords line status often (about 40% of runs appear in a single fetch), and each wording is its own disruption, the same limitation as above.
- **Not recovered:** about 450 early landing rows have neither `created` nor `fetched_at`. They are still dropped.

## Tables

| Table | Grain | Materialisation | Partition / cluster |
|---|---|---|---|
| `staging.stg_tfl__disruptions` | one row per `disruption_key` (latest version) | incremental MERGE on `disruption_key` | `DATE(created)` |
| `staging.stg_tfl__disruptions__history` | one row per `(disruption_key, last_update)` | incremental, insert-only | `DATE(fetched_at)` / `disruption_key` |
| `staging.stg_weather__hourly` | one row per hour at London (51.5072, -0.1276) | incremental MERGE on `weather_hour` | `DATE(weather_hour)` |
| `core.core_tfl__disruptions__weather` | one row per disruption | table, rebuilt every run | `DATE(created)` |

Incremental models re-read the last `lookback_days` (default 7) of landing by `fetched_at` on each run; see the runbook's Backfill section to widen it.

### Disruptions: current state vs history

`stg_tfl__disruptions` keeps the latest version of each disruption (highest `last_update`, then latest fetch). Every matched row in the lookback window is rewritten on each run, so `stg_loaded_at` means "last run that saw it", not "last changed".

`stg_tfl__disruptions__history` adds a row only when a `(disruption_key, last_update)` pair hasn't been seen before, so repeat fetches of an unchanged disruption add nothing. `fetched_at` is the first fetch that saw that version. A NULL `last_update` counts as one version (the anti-join uses `IS NOT DISTINCT FROM`).

### Weather: observations vs forecasts

Open-Meteo returns `past_days=1` + `forecast_days=1` in each hourly fetch, so every hour is captured many times. `is_forecast` is `weather_hour > fetched_at`. Dedupe keeps one row per hour, preferring an observation over any forecast, then the latest fetch. Files written before ingestion recorded `fetched_at` (16 Dec 2025 to 24 Feb 2026) take their fetch time from the GCS path hour (`.../YYYY/MM/DD/HH/`); for every row that does have `fetched_at`, the path hour equals `TIMESTAMP_TRUNC(fetched_at, HOUR)`.

### Core join

Disruptions are left-joined to observed weather on `TIMESTAMP_TRUNC(created, HOUR) = weather_hour AND NOT is_forecast`. Weather columns are NULL when no observation exists for that hour yet; the next rebuild fills them in.
