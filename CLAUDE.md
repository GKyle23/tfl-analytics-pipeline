# CLAUDE.md

TfL disruptions + Open-Meteo weather → GCS → BigQuery → dbt, on GCP. The README covers the architecture, `docs/runbook.md` the operations, and `docs/data_model.md` the tables. This file holds the facts and rules to know before changing anything.

## Where things run

| What | Project | Region | Name |
|---|---|---|---|
| Ingestion services (Cloud Run, internal ingress) | `tfl-data-pipeline` (prod) | europe-west1 | `tfl-analytics-pipeline` (TfL), `weather-ingest` (weather) |
| Ingestion schedules (Cloud Scheduler) | `tfl-data-pipeline` | us-central1 | `tfl-fetch-schedule` (`*/30 * * * *`), `weather-fetch-schedule` (`5 * * * *`); invoker `tfl-pipeline-sa@tfl-data-pipeline.iam.gserviceaccount.com` |
| Ingestion deploy triggers (Cloud Build) | `tfl-data-pipeline` | europe-west2 | defined in `infra/cloudbuild/tfl-trigger.yaml`, `weather-trigger.yaml` |
| Raw files (GCS) | `tfl-data-pipeline` | | `gs://tfl-data-pipeline-raw/tfl_disruptions/YYYY/MM/DD/HH/tfl_disruptions_MMSS.ndjson`, `gs://weather-data-pipeline-raw/weather_forecast_data/YYYY/MM/DD/HH/weather_data_MMSS.ndjson` |
| Landing (BigQuery external tables) | `tfl-data-pipeline`, dataset `landing` | us-central1 | `tfl-disruptions-raw`, `weather-raw` |
| dbt (Cloud Run Job) | `tfl-data-pipeline-stg` | us-central1 | job `dbt-build`, schedule `dbt-build-30min` (`12,42 * * * *`), runs as `dbt-runner@tfl-data-pipeline-stg`; deploy trigger `dbt-build-deploy` (`infra/cloudbuild/dbt-trigger.yaml`, as `dbt-deployer`) |
| dbt outputs | `tfl-data-pipeline-stg` | us-central1 | datasets `staging`, `core`; local dev target writes to `dbt_dev` |

Landing exists only in prod; staging and dev read it cross-project. A push to `main` touching `ingestion/**`, `requirements.txt` or `runtime.txt` redeploys both ingestion services; one touching `dbt/**` rebuilds the dbt image.

Artifact Registry: `europe-west1-docker.pkg.dev/tfl-data-pipeline/cloud-run-source-deploy`. GitHub: `GKyle23/tfl-analytics-pipeline`.

## Rules

- **Raw is immutable.** Every fetch writes a new, uniquely named file (`blob_name_for(now)`); nothing in the raw buckets is overwritten or edited. Both buckets have 7-day soft delete and no object versioning.
- **One timestamp per fetch.** `fetched_at` on every row and the file path both come from the single `now` taken in `main()`.
- **Never full-refresh `stg_tfl__disruptions__history`** unless you mean to: it would lose versions whose landing files are gone. To reprocess, widen the look-back instead: `--vars={lookback_days: N}`.
- **Ask before** changing cloud resources (services, triggers, schedules, IAM, secrets), dropping or replacing any table in `landing`, `staging` or `core`, or running anything against prod data that writes.
- **Trigger files:** `_SERVICE_NAME` and `_TRIGGER_ID` must be unique to each trigger. After editing one, re-import it with `gcloud builds triggers import` (command at the top of each file).
- **Commits:** no `Co-Authored-By` trailer. Branch from `main` and open a PR; don't push to `main`.

## Commands

```bash
pytest                                              # ingestion tests
cd dbt && dbt build                                 # dev target, dataset dbt_dev
gcloud run jobs execute dbt-build --project tfl-data-pipeline-stg --region us-central1 \
  --args="--vars={lookback_days: 8}"                # one-off cloud run with a wider look-back
```

On Windows, `bq` in Git Bash needs `CLOUDSDK_PYTHON` set (see the runbook).

## Known issues

- `TFL_APP_KEY` is a plain-text environment variable on the TfL service; it belongs in Secret Manager.
- Alerts (since 30 Dec 2026) email the pipeline owner on a stalled feed, a failed or missing `dbt-build` run, and a failed `dbt-build-30min` attempt. Definitions are in `monitoring/`; see the runbook's Alerts section.
- The ingestion services run as the default compute service account.
- TfL disruptions has no raw files (so no data, and no historical API to recover it) for 17 Dec 2025 – 23 Feb 2026, 28 Feb – 23 Apr, 25 Jun – 27 Oct and 20–24 Nov 2026. The weather gaps fall at other times; the pattern fits the two ingestion triggers once sharing one Cloud Run service, so whichever deployed last ran.
- Weather files from 24 Jun to 30 Jul 2026 (876 files) carry a different grid point (51.5, -0.25) from the rest (51.51147, -0.13078); staging dedupes on the hour only.
- Weather has gaps where ingestion wrote no files (UTC, from landing `_FILE_NAME`): 24–27 Feb (72 h), 24 Apr – 24 Jun (1,463 h) and 28 Oct – 19 Nov 2026 (529 h), plus a few shorter ones in March–April. Forecasts from earlier fetches partly cover the edges.
- Before 9 Dec 2026, each TfL hour folder kept only the :30 fetch (the :00 file was overwritten); 9–16 Dec was restored from soft delete.
- Existing feeds use `YYYY/MM/DD/HH` folders; new feeds should use `dt=YYYY-MM-DD` partition folders (the `add-feed` skill's default).
