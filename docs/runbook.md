# Runbook – TFL Analytics Pipeline

## Ingestion

Ingestion runs in **prod only** (`tfl-data-pipeline`); lower environments read prod's `landing` dataset. Each script in `ingestion/` is its own Cloud Run service (Functions Framework, entry point `main`), built by its own Cloud Build trigger and called by its own Cloud Scheduler job.

| Feed | Source file | Service (europe-west1) | Trigger (europe-west2) | Scheduler job (us-central1) | Cadence (UTC) | Writes |
|---|---|---|---|---|---|---|
| TfL disruptions | `ingestion/tfl_disruptions.py` | `tfl-analytics-pipeline` | `…-GKyle23-tfl` | `tfl-fetch-schedule` | every 30 min | `gs://tfl-data-pipeline-raw/tfl_disruptions/YYYY/MM/DD/HH/` |
| Weather | `ingestion/weather.py` | `weather-ingest` | `…-GKyle23-weather` | `weather-fetch-schedule` | hourly at :05 | `gs://weather-data-pipeline-raw/weather_forecast_data/YYYY/MM/DD/HH/` |

Each fetch writes its own file, named with the fetch's minute and second (`tfl_disruptions_MMSS.ndjson`, `weather_data_MMSS.ndjson`), so nothing is ever overwritten. Until Dec 2026 both feeds used one fixed name per hour folder, so TfL's :30 fetch overwrote the :00 one and half of all TfL fetches were lost; dbt had already read some of them, which is why `stg_tfl__disruptions` holds rows that landing no longer does. The bucket's 7-day soft delete is the only copy of an overwritten file.

Full trigger names are `rmgpgab-tfl-analytics-pipeline-europe-west1-GKyle23-tfl` and `…-weather`. The TfL service kept the original service name (`tfl-analytics-pipeline`), which is also the repo name, so don't read it as covering both feeds.

### How a deploy works

Both triggers fire on a push to `main` that touches `ingestion/**`, `requirements.txt` or `runtime.txt` (`includedFiles`). Changes to `dbt/`, `sql/`, `docs/` or `tests/` do not redeploy ingestion (`dbt/` has its own trigger, see "Deploy dbt"). Each trigger runs the same three build steps:

1. `pack build` with `GOOGLE_FUNCTION_SOURCE=ingestion/<script>.py` and `GOOGLE_FUNCTION_TARGET=main` (the buildpack picks which file the service runs).
2. Push the image to Artifact Registry (`cloud-run-source-deploy`).
3. `gcloud run services update $_SERVICE_NAME`.

The live trigger configs are saved in `infra/cloudbuild/` (`tfl-trigger.yaml`, `weather-trigger.yaml`); edit the file and re-import it with `gcloud builds triggers import` (command in each file's header) rather than hand-editing in the console, so the repo stays the record.

`$_SERVICE_NAME` is a trigger substitution. **The two triggers must never share a service name.** Until Nov 2026 both deployed to `tfl-analytics-pipeline`, so every push started two builds that overwrote each other and the last one to finish decided whether TfL or weather ran. That caused two multi-week gaps (weather 28 Oct to 19 Nov, TfL 19 Nov to 25 Nov).

Both services run with `976003765037-compute@developer.gserviceaccount.com`, ingress `internal`, no unauthenticated access. The Scheduler jobs call them with an OIDC token from `tfl-pipeline-sa@tfl-data-pipeline.iam.gserviceaccount.com` (`roles/run.invoker` at project level).

Env vars: TfL service `TFL_APP_KEY`, `TFL_BUCKET_NAME`, `WEATHER_BUCKET_NAME`; weather service `WEATHER_BUCKET_NAME`.

### Deploy by hand

```bash
PROJECT=tfl-data-pipeline

# Build and deploy the current main (ignores the file filter)
gcloud builds triggers run <trigger-id> --project $PROJECT --region europe-west2 --branch main
gcloud builds triggers list --project $PROJECT --region europe-west2 --format="value(name,id)"
```

### Roll back

```bash
gcloud run revisions list --service <service> --region europe-west1 --project $PROJECT
gcloud run services update-traffic <service> --region europe-west1 --project $PROJECT \
  --to-revisions <revision>=100
```

A later push will move traffic to the newest revision again.

### Run a feed now

The services use `internal` ingress, so `curl` from a laptop is rejected. Run the Scheduler job instead:

```bash
gcloud scheduler jobs run tfl-fetch-schedule     --project $PROJECT --location us-central1
gcloud scheduler jobs run weather-fetch-schedule --project $PROJECT --location us-central1
```

### Check a feed is healthy

```bash
# newest TfL file should be under 30 minutes old
gcloud storage ls -l -r "gs://tfl-data-pipeline-raw/tfl_disruptions/$(date -u +%Y/%m/%d)/" | tail -2
# newest weather file should be under an hour old
gcloud storage ls -l -r "gs://weather-data-pipeline-raw/weather_forecast_data/$(date -u +%Y/%m/%d)/" | tail -2
```

A `200` from the Scheduler job does not prove a feed works: it only means the service answered. If a feed goes quiet, check which function the service runs: `>>> ENTERED UPLOAD` in the logs is TfL, `Fetching weather data` is weather. Landing's newest `fetched_at` is the quickest staleness signal (see Checks below).

## Deploy dbt (Cloud Run Job)

dbt runs as a Cloud Run **Job** (not a service: it runs to completion and exits). Each run does `dbt build`, then `dbt source freshness` (see `dbt/run.sh`); the execution fails if either fails, so a landing feed that is more than 6 hours stale fails the job even when the models built. The `cloud` target in `dbt/profiles.yml` reads `DBT_GCP_PROJECT` and writes each model to its `+schema` (`staging`, `core`) using the job's service account. `dev` (the default) writes everything to `dbt_dev` using your own login. See `dbt/macros/generate_schema_name.sql`.

**Status:** the job `dbt-build` exists in `tfl-data-pipeline-stg` (`us-central1`) and runs every 30 minutes (:12 and :42 UTC) via the Scheduler job `dbt-build-30min`. It builds all models and their tests (19 nodes) and checks freshness of the 2 landing sources. The job runs an image tagged by commit; see "Build and deploy".

```bash
PROJECT=tfl-data-pipeline-stg        # project dbt writes to
REGION=us-central1                   # must match the BigQuery dataset location
SA=dbt-runner@${PROJECT}.iam.gserviceaccount.com
IMAGE=${REGION}-docker.pkg.dev/${PROJECT}/dbt/dbt-build
```

### One-time setup (already done)

APIs `artifactregistry`, `cloudbuild` and `run` are enabled, and an Artifact Registry Docker repo `dbt` exists in `us-central1`.

```bash
gcloud iam service-accounts create dbt-runner --project $PROJECT
gcloud projects add-iam-policy-binding $PROJECT \
  --member serviceAccount:$SA --role roles/bigquery.jobUser
# Landing tables are EXTERNAL tables over a prod bucket, so the account needs
# read on the bucket as well as on the dataset:
gcloud storage buckets add-iam-policy-binding gs://tfl-data-pipeline-raw \
  --member serviceAccount:$SA --role roles/storage.objectViewer
```

Dataset-level grants are done with SQL, because it works without the `bq` CLI and needs the dataset location set. Add `core` and `mart` the same way when models land there:

```sql
SET @@location = 'us-central1';
GRANT `roles/bigquery.dataEditor` ON SCHEMA `tfl-data-pipeline-stg.staging`
  TO "serviceAccount:dbt-runner@tfl-data-pipeline-stg.iam.gserviceaccount.com";
GRANT `roles/bigquery.dataViewer` ON SCHEMA `tfl-data-pipeline.landing`
  TO "serviceAccount:dbt-runner@tfl-data-pipeline-stg.iam.gserviceaccount.com";
```

The datasets in `tfl-data-pipeline-stg` are `staging`, `core`, `mart` and `dbt_dev`. The weather model also needs `storage.objectViewer` on `gs://weather-data-pipeline-raw`, granted the same way as the TfL bucket.

### Build and deploy

The Cloud Build trigger `dbt-build-deploy` (`infra/cloudbuild/dbt-trigger.yaml`) does this on every push to `main` that touches `dbt/**`: build the image, tag it with the short commit SHA, and run `gcloud run jobs update`. The next scheduled run then uses the new models. Check a deploy with `gcloud builds list --project $PROJECT --region $REGION --limit 3`. To deploy by hand (e.g. a branch, or if the trigger is broken):

```bash
TAG=$(git rev-parse --short HEAD)
gcloud builds submit dbt --project $PROJECT --tag $IMAGE:$TAG

# first time
gcloud run jobs create dbt-build --project $PROJECT --region $REGION \
  --image $IMAGE:$TAG --service-account $SA \
  --set-env-vars DBT_GCP_PROJECT=$PROJECT,DBT_BQ_LOCATION=$REGION \
  --max-retries 0 --task-timeout 15m

# afterwards
gcloud run jobs update dbt-build --project $PROJECT --region $REGION --image $IMAGE:$TAG
```

Tag by commit so you can roll back with `jobs update --image $IMAGE:<older-tag>`. A later push to `dbt/` deploys over a rollback.

#### Set up the deploy trigger (one-time, done Dec 2026)

The repo is connected to Cloud Build in `tfl-data-pipeline-stg` separately from the prod connection the ingestion triggers use. To redo it, connect the repo in the console first: Cloud Build → Triggers (region `us-central1`) → Connect repository → GitHub (Cloud Build GitHub App) → `GKyle23/tfl-analytics-pipeline`. Don't create a trigger in that wizard. Then:

```bash
DEPLOYER=dbt-deployer@${PROJECT}.iam.gserviceaccount.com
gcloud iam service-accounts create dbt-deployer --project $PROJECT
for ROLE in roles/logging.logWriter roles/artifactregistry.writer roles/run.developer; do
  gcloud projects add-iam-policy-binding $PROJECT --member serviceAccount:$DEPLOYER --role $ROLE
done
# jobs update re-deploys the job as dbt-runner, so the deployer must be able to act as it
gcloud iam service-accounts add-iam-policy-binding $SA --project $PROJECT \
  --member serviceAccount:$DEPLOYER --role roles/iam.serviceAccountUser

gcloud builds triggers import --project $PROJECT --region $REGION --source infra/cloudbuild/dbt-trigger.yaml
```

Test it without a push: `gcloud builds triggers run dbt-build-deploy --project $PROJECT --region $REGION --branch main`, then check the job's image (`gcloud run jobs describe dbt-build --project $PROJECT --region $REGION --format="value(spec.template.spec.template.spec.containers[0].image)"`).

### Run

```bash
gcloud run jobs execute dbt-build --project $PROJECT --region $REGION --wait
```

Logs are in Cloud Logging under the job. A failing test or a stale source fails the job, which shows as a failed execution. To run the same project locally: `cd dbt && dbt build` (uses `dev` and `dbt_dev`), and `dbt source freshness`.

### Schedule

Created, with the same cadence as the legacy merge (:12 and :42). The Cloud Scheduler API had to be enabled in the project first, and the very first manual run took about 3 minutes to start while the Scheduler service agent was provisioned; later runs start on time. To run it now: `gcloud scheduler jobs run dbt-build-30min --project $PROJECT --location $REGION`.

```bash
gcloud scheduler jobs create http dbt-build-30min \
  --project $PROJECT --location $REGION \
  --schedule "12,42 * * * *" \
  --uri "https://${REGION}-run.googleapis.com/apis/run.googleapis.com/v1/namespaces/${PROJECT}/jobs/dbt-build:run" \
  --http-method POST \
  --oauth-service-account-email $SA
gcloud run jobs add-iam-policy-binding dbt-build --project $PROJECT --region $REGION \
  --member serviceAccount:$SA --role roles/run.invoker
```

### Cutover from the legacy queries (done)

dbt now owns `staging.stg_tfl__disruptions`, `staging.stg_tfl__disruptions__history`, `staging.stg_weather__hourly` and `core.core_tfl__disruptions__weather`. The four legacy BigQuery scheduled queries are **disabled, not deleted**, and the old tables were renamed with a `_legacy` suffix in the same datasets, so cutover can be reversed:

1. Re-enable the scheduled queries (Scheduled queries → Enable, or `disabled=false` on the transfer config).
2. Rename each `*_legacy` table back to its original name (`ALTER TABLE ... RENAME TO ...`), after dropping or renaming the dbt table that took the name.
3. Roll the `dbt-build` job back to an earlier image.

Differences to know about: the legacy tables had duplicate keys from their bootstrap load; the dbt tables have one row per key, enforced by `unique` tests. The dbt disruptions model coalesces `fetched_at` to `created` for about 4,000 historical landing rows that predate the column; the legacy SQL did not.

Cleanup still to do once things have been quiet for a while: drop the `*_legacy` tables, the old `*_dbt` tables, `staging.stg_tfl__disruptions_merge` (the model's table before it was aliased) and `staging.snap_tfl__disruptions` (a dbt snapshot that duplicated the history model and has been removed), delete the four scheduled queries, and delete `sql/`.

### `bq` CLI on Windows (Git Bash)

If `bq` fails with `python3.14: command not found`, set `CLOUDSDK_PYTHON` to the real interpreter (a user environment variable, plus `export CLOUDSDK_PYTHON=...` in `~/.bashrc` for Git Bash). PowerShell is unaffected.

## Scheduled queries (legacy, disabled)

These were replaced by the dbt job (see "Cutover from the legacy queries") and are kept only as a way back. They are BigQuery scheduled queries (Data Transfer Service) in `tfl-data-pipeline-stg`, region `us-central1`:

| Order | Scheduled query | SQL file | Cadence | Writes |
|---|---|---|---|---|
| 1 | Disruptions history insert | `stg_tfl__disruptions__history_insert.sql` | every 30 min (:05, :35) | `staging.stg_tfl__disruptions__history` |
| 2 | Disruptions merge | `stg_tfl__disruptions_merge.sql` | every 30 min (:12, :42) | `staging.stg_tfl__disruptions` |
| 3 | Weather hourly rebuild | `stg_weather__hourly_bootstrap.sql` | hourly (:29) | `staging.stg_weather__hourly` |
| 4 | Core join rebuild | `core_tfl__disruptions__weather.sql` | hourly (:30) | `core.core_tfl__disruptions__weather` |

To inspect runs:

```sql
SELECT creation_time, statement_type, destination_table.table_id, state, error_result.message
FROM `tfl-data-pipeline-stg`.`region-us-central1`.INFORMATION_SCHEMA.JOBS_BY_PROJECT
WHERE EXISTS (SELECT 1 FROM UNNEST(labels) l WHERE l.key = 'data_source_id')
  AND creation_time > TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 DAY)
ORDER BY creation_time DESC;
```

To change a transformation: edit the file in `sql/`, open the scheduled query in the BigQuery console → Scheduled queries → Edit, paste the new SQL. There is no automated sync.

## Run transformations manually (legacy SQL)

Superseded by dbt: run `gcloud run jobs execute dbt-build` (or `cd dbt && dbt build` locally). The steps below are the legacy path and would write over dbt's tables, so don't use them while the cutover stands.

Order matters. Run against the target environment's project.

1. **First time only** — bootstraps:
   - `sql/staging/tfl/stg_tfl__disruptions_bootstrap.sql`
   - `sql/staging/tfl/stg_tfl__disruptions__history_bootstrap.sql`
2. **Every run:**
   - `sql/staging/tfl/stg_tfl__disruptions_merge.sql`
   - `sql/staging/tfl/stg_tfl__disruptions__history_insert.sql`
   - `sql/staging/weather/stg_weather__hourly_bootstrap.sql` (full rebuild)
   - `sql/core/core_tfl__disruptions__weather.sql` (full rebuild)

```bash
bq query --project_id=tfl-data-pipeline-stg --use_legacy_sql=false < sql/staging/tfl/stg_tfl__disruptions_merge.sql
```

The MERGE and history INSERT are idempotent: re-running them does not duplicate rows. Both read only the last 7 days of `landing` by `fetched_at`.

## Backfill

Raw files in GCS are immutable, so any window can be replayed.

1. Make sure the files for the window are visible in the landing external table (or widen its path filter).
2. Re-read a wider window of landing with a one-off job run: `gcloud run jobs execute dbt-build --project $PROJECT --region $REGION --args="--vars={lookback_days: 30}"` (the args go to `dbt build`; see `dbt/run.sh`). The incremental models only insert or update rows in that window; nothing else changes.
3. To rebuild a table from all of landing instead: `dbt build --select <model> --full-refresh`. Don't do this to `stg_tfl__disruptions__history` unless you mean to: it would lose any version whose landing rows are no longer in GCS.

`core_tfl__disruptions__weather` is a full rebuild on every run, so it picks up a backfill automatically.

## Checks

```sql
-- staging key uniqueness
SELECT disruption_key, COUNT(*) c
FROM `tfl-data-pipeline-stg.staging.stg_tfl__disruptions`
GROUP BY 1 HAVING c > 1;

-- history: one row per (key, last_update)
SELECT disruption_key, last_update, COUNT(*) c
FROM `tfl-data-pipeline-stg.staging.stg_tfl__disruptions__history`
GROUP BY 1, 2 HAVING c > 1;

-- ingestion freshness
SELECT MAX(fetched_at) FROM `tfl-data-pipeline.landing.tfl-disruptions-raw`;
```

## Known gaps

- No landing external-table DDL in the repo yet.
- `core_tfl__disruptions__weather` is a full rebuild; make it incremental when volume warrants.
- No reject table; uncastable rows are silently dropped at staging.
- There is no CI running `dbt build` on pull requests: a broken model is only caught by the first scheduled run after merge (the deploy trigger builds the image but doesn't run dbt). A failed run only shows as a failed execution; nothing alerts on it.
- `TFL_APP_KEY` is a plain-text environment variable on the TfL service. Move it to Secret Manager (`--set-secrets`) and rotate the key.
- A stalled feed now fails the dbt job (source freshness, error after 6 hours), but nothing alerts on failed executions yet: add an alert on `dbt-build` failures so it is noticed in hours, not days.
- The `*_legacy` tables (old duplicate-key data), the unused `*_dbt` tables, `stg_tfl__disruptions_merge` and `snap_tfl__disruptions` still exist until the cleanup noted under "Cutover from the legacy queries".
