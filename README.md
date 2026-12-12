# TFL Analytics Pipeline 🚧 *(Work in Progress)*

An end-to-end data pipeline that ingests Transport for London (TfL) disruption data and weather data, stores raw API responses in Google Cloud Storage, and prepares analytics-ready datasets in BigQuery.

> ⚠️ **Status:** This project is actively being developed.
> Expect incomplete features, evolving data models, and ongoing refactoring.

---

## Overview

This project demonstrates a modern analytics engineering workflow on Google Cloud Platform (GCP), including:

- API ingestion using Python
- Raw data archiving in Cloud Storage
- Incremental data processing in BigQuery
- Layered data modeling
- Analytics-ready outputs for reporting and exploration

**Project Goal**

Explore the relationship between transport disruptions and weather conditions by combining TfL disruption data with weather observations and forecasts.

---

## Architecture

The pipeline uses the following GCP components:

- **Cloud Run** – Executes ingestion services
- **Cloud Scheduler** – Triggers ingestion jobs
- **Cloud Storage (GCS)** – Stores raw JSON API responses
- **BigQuery** – Stores staging, historical, and analytics datasets
- **Looker** *(planned)* – Visualisation and reporting

### Data Flow

```text
TFL API + Weather API
          ↓
Cloud Run
          ↓
Cloud Storage (raw JSON archive)
          ↓
BigQuery Landing
          ↓
BigQuery Staging
          ↓
BigQuery Historical Models
          ↓
Analytics & Reporting

```

## Features

### Data Ingestion

- TfL disruption API ingestion
- Open-Meteo weather API ingestion
- Raw JSON archival in GCS
- Timestamped data collection

### Data Processing

- dbt models, run as a Cloud Run Job every 30 minutes
- Incremental MERGE processing with a configurable lookback
- Historical disruption tracking (append-only change log)
- Data tests and source freshness checks on every run
- Idempotent loading patterns

### Analytics Engineering Practices

- Layered data architecture
- Partitioned BigQuery tables
- Incremental processing
- Separation of raw and historical datasets
- Documentation and runbooks

---

## Repository Structure

```
dbt/                    # transformations (staging, core); deployed as the dbt-build Cloud Run Job
├── models/
│   ├── staging/        # base_tfl__disruptions, stg_tfl__disruptions(__history), stg_weather__hourly
│   ├── core/           # core_tfl__disruptions__weather
│   ├── schema.yml      # column docs + tests
│   └── sources.yml     # landing tables + freshness
├── tests/              # singular tests
├── run.sh              # job entry point: dbt build, then source freshness
└── Dockerfile

docs/
├── data_model.md       # lineage, keys, grain of each table
├── runbook.md          # deploy, run, backfill
└── scaffold.md         # environments, naming, conventions

infra/cloudbuild/       # Cloud Build trigger configs (ingestion services, dbt image)

ingestion/
├── http_client.py      # shared HTTP session with retries
├── tfl_disruptions.py  # TfL ingestion service
└── weather.py          # Open-Meteo ingestion service

notebooks/
└── tfl-api-explore.py  # API exploration only; not deployed

sql/                    # legacy scheduled-query SQL, kept for rollback only; to be deleted
tests/                  # pytest for ingestion

requirements.txt        # runtime (Cloud Run ingestion)
requirements-dev.txt    # tests / notebooks
runtime.txt
```

---

## Environments

Three GCP projects: `tfl-data-pipeline-dev`, `tfl-data-pipeline-stg`, and `tfl-data-pipeline` (prod).

Ingestion runs once, in prod. Dev and staging build their own `staging` / `core` / `mart` datasets by reading prod's `landing` dataset cross-project. This keeps one copy of raw API captures and one set of Cloud Run / Scheduler jobs; the trade-off is that ingestion changes can't be rehearsed in a lower environment before they reach prod.

### Orchestration

Ingestion is triggered by Cloud Scheduler → Cloud Run (prod). Transformations run as a dbt build on a Cloud Run Job (`dbt-build`, every 30 min at :12 and :42), triggered by Cloud Scheduler; see `dbt/` and `docs/runbook.md`. Landing tables are external tables over the GCS archive, so there is no load step: new files are visible to the next dbt run.

The BigQuery scheduled queries that ran the transformations before dbt are disabled and kept only as a rollback path (`sql/`, see the runbook).

- `main` → stable; feature branches → development

---

## Current Focus (WIP)

- Improving data quality and validation (rejects handling)  
- Refining incremental load strategy (MERGE patterns)  
- Expanding weather enrichment coverage  
- Building out analytics-ready marts  
- Enhancing observability and pipeline monitoring  

---

## Documentation

- [Scaffold & Environment Setup](docs/scaffold.md)  
- [Data Model Dictionary](docs/data_model.md)  
- [Runbook](docs/runbook.md)  

---

## Why this project?

This project is designed to reflect **real-world analytics engineering practices**, including:

- Handling semi-structured API data  
- Designing idempotent pipelines  
- Building layered data models  
- Working across multiple environments  
- Balancing cost, performance, and data quality in BigQuery  
