#!/bin/sh
# Entry point for the dbt-build Cloud Run job.
#
# Builds first, so stale landing data never stops the models from updating,
# then checks source freshness (dbt build does not). The job fails if either
# step fails, so a stalled ingestion feed shows up as a failed execution.
#
# Arguments are passed to dbt build, e.g. for a backfill:
#   gcloud run jobs execute dbt-build --args="--vars={lookback_days: 30}"

dbt build --target cloud "$@"
build_status=$?

dbt source freshness --target cloud
freshness_status=$?

[ "$build_status" -eq 0 ] && [ "$freshness_status" -eq 0 ]
