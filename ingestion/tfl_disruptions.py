import argparse
import os
import json
import datetime as dt
import http_client
from google.cloud import storage

APP_KEY= os.getenv("TFL_APP_KEY")
BUCKET_NAME= os.getenv("TFL_BUCKET_NAME")
MODES = "tube,dlr,overground,elizabeth-line,tram,bus"
def fetch_tfl_data():
    url = f"https://api.tfl.gov.uk/Line/Mode/{MODES}/Disruption"
    params = {"app_key": APP_KEY}
    headers = {"Cache-Control": "no-cache"}
    resp = http_client.get(url, params=params, headers=headers)
    return resp.json()   # returns a list of disruptions


# Enforced schema
def clean_record(record, now_iso):
    return {
        "meta_type": record.get("$type"),

        "category": record.get("category"),
        "type": record.get("type"),
        "description": record.get("description"),
        "categoryDescription": record.get("categoryDescription"),

        # ALWAYS present 
        "created": record.get("created"),
        "lastUpdate": record.get("lastUpdate"),

        "closureText": record.get("closureText"),

        # Arrays always present
        "affectedRoutes": record.get("affectedRoutes", []),
        "affectedStops": record.get("affectedStops", []),

        # Optional field (safe)
        "additionalInfo": record.get("additionalInfo"),

        # Ingestion timestamp
        "fetched_at": now_iso
    }


def clean_data(records, now=None):
    # main() passes the same `now` it uses for the file name, so fetched_at
    # and the hour folder can never disagree across an hour boundary.
    now_iso = (now or dt.datetime.now(dt.timezone.utc)).isoformat()
    cleaned = []

    for r in records:
        try:
            row = clean_record(r, now_iso)

            # Ensure JSON serialisable 
            json.dumps(row)

            cleaned.append(row)

        except Exception as e:
            print("Skipping bad record:", repr(e), flush=True)

    return cleaned


def blob_name_for(now):
    # One file per fetch. The service runs every 30 minutes, so a fixed name
    # per hour folder made the :30 fetch overwrite the :00 one. Minute and
    # second keep every fetch (and any manual run) in its own file; the
    # landing table reads tfl_disruptions*, so any name here is picked up.
    return f"tfl_disruptions/{now:%Y/%m/%d/%H}/tfl_disruptions_{now:%M%S}.ndjson"


def upload_to_gcs(cleaned_records, now=None):
    print(">>> ENTERED UPLOAD", flush=True)
    try:
        client = storage.Client()
        bucket = client.bucket(BUCKET_NAME)

        blob_name = blob_name_for(now or dt.datetime.now(tz=dt.timezone.utc))
        blob = bucket.blob(blob_name)

        ndjson_string = "\n".join(json.dumps(r) for r in cleaned_records)

        blob.upload_from_string(
            ndjson_string,
            content_type="application/x-ndjson"
        )

        print(f"Uploaded to gs://{BUCKET_NAME}/{blob_name}", flush=True)

    except Exception as e:
        print("UPLOAD FAILED:", repr(e), flush=True)
        raise


def main(request=None, dry_run=False):
    now = dt.datetime.now(tz=dt.timezone.utc)  # one timestamp for fetched_at and the file path
    raw_data = fetch_tfl_data()
    cleaned = clean_data(raw_data, now)
    if dry_run:
        print(f"Would upload {len(cleaned)} rows")
        return "Dry run: nothing uploaded."
    upload_to_gcs(cleaned, now)
    return "TFL Disruptions data fetched, cleaned, and uploaded to GCS."


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Fetch TfL disruptions and upload to GCS.")
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Fetch and clean the data, but print the upload instead of doing it.",
    )
    args = parser.parse_args()
    main(dry_run=args.dry_run)




