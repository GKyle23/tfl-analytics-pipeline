
import argparse
import os
import json
import datetime as dt
import http_client
import logging
from google.cloud import storage


logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")

BUCKET_NAME = os.getenv("WEATHER_BUCKET_NAME")

def fetch_weather_data():
    logging.info("Fetching weather data")
    url = "https://api.open-meteo.com/v1/forecast"
    params = {
        "latitude": 51.5072,
        "longitude": -0.1276,
        "hourly": [
            "temperature_2m",
            "precipitation",
            "wind_speed_10m",
            "relative_humidity_2m"
        ],
        "past_days": 1,
        "forecast_days": 1,
        "timezone": "UTC",
        # Pin the model and the elevation used for height correction, so
        # Open-Meteo can't switch them under us. Its default (best_match) moved
        # to another model and grid point between 24 Jun and 30 Jul 2026.
        # ukmo_seamless is what best_match returned here on 30 Dec 2026, with
        # identical values (grid cell 51.51147, -0.13078; elevation 16 m).
        "models": "ukmo_seamless",
        "elevation": 16
    }
    resp = http_client.get(url, params=params)
    logging.info("Weather API status %s", resp.status_code)
    return resp.json()


def flatten_to_ndjson(data, now=None):
    hourly = data["hourly"]
    # main() passes the same `now` it uses for the file name, so fetched_at
    # and the hour folder (which dbt parses for old files) always agree.
    fetched_at = (now or dt.datetime.now(tz=dt.timezone.utc)).isoformat()

    rows = []
    for i, ts in enumerate(hourly["time"]):
        rows.append({
            "fetched_at": fetched_at,
            "time": ts,
            "temperature_2m": hourly["temperature_2m"][i],
            "precipitation": hourly["precipitation"][i],
            "wind_speed_10m": hourly["wind_speed_10m"][i],
            "relative_humidity_2m": hourly["relative_humidity_2m"][i],
            "latitude": data["latitude"],
            "longitude": data["longitude"]
        })

    return "\n".join(json.dumps(r) for r in rows)


def blob_name_for(now):
    # One file per fetch, so a manual run never overwrites the scheduled
    # fetch for the same hour. The hour folder stays: dbt reads the fetch
    # hour from it for early files that predate fetched_at.
    return f"weather_forecast_data/{now:%Y/%m/%d/%H}/weather_data_{now:%M%S}.ndjson"


def upload_to_gcs(ndjson_string, now=None):
    client = storage.Client()
    bucket = client.bucket(BUCKET_NAME)

    blob_name = blob_name_for(now or dt.datetime.now(tz=dt.timezone.utc))

    logging.info("Uploading to gs://%s/%s", BUCKET_NAME, blob_name)

    blob = bucket.blob(blob_name)
    blob.upload_from_string(
        ndjson_string,
        content_type="application/x-ndjson"
    )


def main(request=None, dry_run=False):
    now = dt.datetime.now(tz=dt.timezone.utc)  # one timestamp for fetched_at and the file path
    raw_data = fetch_weather_data()
    ndjson = flatten_to_ndjson(raw_data, now)
    if dry_run:
        print(f"Would upload {len(ndjson.splitlines())} rows")
        return "Dry run: nothing uploaded."
    upload_to_gcs(ndjson, now)
    return "Weather data fetched, cleaned, and uploaded to GCS."

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Fetch weather data and upload to GCS.")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Fetch and flatten the data, but log the upload instead of doing it.",
    )
    args = parser.parse_args()
    main(dry_run=args.dry_run)
