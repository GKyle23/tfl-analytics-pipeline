# dbt – tfl_pipeline

Transformations for the pipeline: landing → staging → core in BigQuery. See [docs/data_model.md](../docs/data_model.md) for what each table is and [docs/runbook.md](../docs/runbook.md) ("Deploy dbt") for how the scheduled job is built and run.

## Run locally

```bash
cd dbt
pip install -r requirements.txt
gcloud auth application-default login
export DBT_PROFILES_DIR=.      # profiles.yml lives here

dbt build                      # all models + tests, into dataset dbt_dev
dbt build --select stg_weather__hourly+
dbt source freshness
```

The default `dev` target writes every model to `tfl-data-pipeline-stg.dbt_dev`, whatever its `+schema`, so experiments never touch real tables. The `cloud` target is for the Cloud Run job only: it writes to `staging` / `core` in the project named by `DBT_GCP_PROJECT` (see `macros/generate_schema_name.sql`).

## Layout

| Path | What |
|---|---|
| `models/staging/` | `base_tfl__disruptions` (ephemeral shared cleaning), `stg_tfl__disruptions`, `stg_tfl__disruptions__history`, `stg_weather__hourly` |
| `models/core/` | `core_tfl__disruptions__weather` |
| `models/schema.yml` | column descriptions and generic tests |
| `models/sources.yml` | landing tables (prod project) and their freshness thresholds |
| `tests/` | singular tests |
| `run.sh` | Cloud Run job entry point: `dbt build`, then `dbt source freshness` |

## Variables

| Var | Default | Use |
|---|---|---|
| `lookback_days` | 7 | Days of landing (by `fetched_at`) the incremental models re-read each run. Widen for a backfill: `dbt build --vars '{lookback_days: 30}'`. |
