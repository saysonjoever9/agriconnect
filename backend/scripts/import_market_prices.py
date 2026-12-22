"""Import market price observations through the operator-only API.

The bundled CSV is *sample data* to exercise the import path; it is not live
market data. Replace it with rows transcribed or fetched from a verified
upstream source (for example a DA price monitoring bulletin) and keep the
``source`` and ``source_url`` columns accurate.

Example:
    python scripts/import_market_prices.py \
        --csv scripts/sample_market_prices.csv \
        --base-url http://localhost:8000 \
        --admin-key "$ADMIN_API_KEY"
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import sys
from datetime import datetime, timezone
from pathlib import Path

import httpx

REQUIRED_COLUMNS = [
    "crop",
    "region",
    "market",
    "unit",
    "price_min",
    "price_max",
    "price_avg",
    "source",
    "observed_at",
]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--csv", required=True, type=Path, help="CSV file with market observations")
    parser.add_argument("--base-url", default=os.environ.get("AGRICONNECT_API_URL", "http://localhost:8000"))
    parser.add_argument("--admin-key", default=os.environ.get("ADMIN_API_KEY", ""))
    parser.add_argument("--chunk-size", type=int, default=500)
    parser.add_argument("--dry-run", action="store_true", help="Validate and print a summary without sending")
    return parser.parse_args()


def parse_observed_at(raw: str) -> str:
    value = raw.strip().replace("Z", "+00:00")
    parsed = datetime.fromisoformat(value)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    parsed = parsed.astimezone(timezone.utc)
    return parsed.isoformat().replace("+00:00", "Z")


def load_rows(path: Path) -> list[dict]:
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        if reader.fieldnames is None:
            raise SystemExit("CSV has no header row")
        missing = [column for column in REQUIRED_COLUMNS if column not in reader.fieldnames]
        if missing:
            raise SystemExit(f"CSV is missing required columns: {', '.join(missing)}")
        rows: list[dict] = []
        for line_number, raw in enumerate(reader, start=2):
            if not raw.get("crop"):
                continue
            try:
                price_min = float(raw["price_min"])
                price_max = float(raw["price_max"])
                price_avg = float(raw["price_avg"])
                if not price_min <= price_max:
                    raise ValueError("price_min is greater than price_max")
                if not price_min <= price_avg <= price_max:
                    raise ValueError("price_avg is outside price_min..price_max")
                rows.append(
                    {
                        "crop": raw["crop"].strip(),
                        "variety": (raw.get("variety") or "").strip() or None,
                        "region": raw["region"].strip(),
                        "market": raw["market"].strip(),
                        "unit": raw["unit"].strip() or "kg",
                        "price_min": price_min,
                        "price_max": price_max,
                        "price_avg": price_avg,
                        "source": raw["source"].strip(),
                        "source_url": (raw.get("source_url") or "").strip() or None,
                        "observed_at": parse_observed_at(raw["observed_at"]),
                    }
                )
            except (ValueError, KeyError) as exc:
                raise SystemExit(f"Line {line_number}: {exc}") from exc
    return rows


def main() -> int:
    args = parse_args()
    if not args.csv.is_file():
        raise SystemExit(f"CSV not found: {args.csv}")
    rows = load_rows(args.csv)
    if not rows:
        raise SystemExit("No rows to import")
    if args.dry_run:
        print(f"Validated {len(rows)} rows from {args.csv} (dry run, nothing sent)")
        return 0
    if not args.admin_key:
        raise SystemExit("--admin-key or ADMIN_API_KEY is required (the import endpoint is operator-only)")

    totals = {"inserted": 0, "updated": 0, "skipped_older": 0}
    url = f"{args.base_url.rstrip('/')}/api/v1/market/prices/import"
    with httpx.Client(timeout=30.0) as client:
        for start in range(0, len(rows), args.chunk_size):
            chunk = rows[start : start + args.chunk_size]
            response = client.post(
                url,
                headers={"X-Admin-Key": args.admin_key},
                json={"prices": chunk},
            )
            if response.status_code != 200:
                print(f"Import failed ({response.status_code}): {response.text}", file=sys.stderr)
                return 1
            result = response.json()
            for key in totals:
                totals[key] += int(result.get(key, 0))
    print(json.dumps({"rows": len(rows), **totals}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
