"""Send sample IoT readings for a registered device to the backend.

This is a simulator for verifying the ingestion + real-time pipeline without
physical hardware. Values are synthetic and drift smoothly; do not present
them as real field measurements.

Create a device in the app (Farm > IoT sensors > Add device) or via
``POST /api/v1/iot/devices`` and copy the one-time API key, then:

    python scripts/simulate_iot.py --device-key agri_xxx_yyy --count 10 --interval 2
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
import sys
import time
from datetime import datetime, timezone

import httpx


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--device-key", default=os.environ.get("AGRICONNECT_DEVICE_KEY", ""))
    parser.add_argument("--base-url", default=os.environ.get("AGRICONNECT_API_URL", "http://localhost:8000"))
    parser.add_argument("--count", type=int, default=5, help="Number of readings (0 = run until stopped)")
    parser.add_argument("--interval", type=float, default=2.0, help="Seconds between readings")
    parser.add_argument("--seed", type=int, default=None)
    return parser.parse_args()


def build_reading(index: int, rng: random.Random) -> dict:
    wave = math.sin(index / 6.0)
    return {
        "temperature_c": round(28.0 + 3.5 * wave + rng.uniform(-0.3, 0.3), 2),
        "humidity_pct": round(78.0 - 6.0 * wave + rng.uniform(-1.0, 1.0), 2),
        "soil_moisture_pct": round(max(5.0, 42.0 - 1.2 * (index % 20) + rng.uniform(-0.4, 0.4)), 2),
        "light_lux": round(max(0.0, 14000.0 + 3000.0 * wave + rng.uniform(-250.0, 250.0)), 1),
        "recorded_at": datetime.now(timezone.utc).isoformat().replace("+00:00", "Z"),
    }


def main() -> int:
    args = parse_args()
    if not args.device_key.startswith("agri_"):
        raise SystemExit("Provide a device API key via --device-key or AGRICONNECT_DEVICE_KEY")
    rng = random.Random(args.seed)
    url = f"{args.base_url.rstrip('/')}/api/v1/iot/readings"
    headers = {"X-Device-Key": args.device_key}
    index = 0
    sent = 0
    with httpx.Client(timeout=15.0) as client:
        try:
            while args.count == 0 or sent < args.count:
                payload = build_reading(index, rng)
                response = client.post(url, headers=headers, json=payload)
                if response.status_code != 201:
                    print(f"Reading rejected ({response.status_code}): {response.text}", file=sys.stderr)
                    return 1
                body = response.json()
                print(json.dumps({"id": body["id"], "temperature_c": body["temperature_c"], "soil_moisture_pct": body["soil_moisture_pct"], "recorded_at": body["recorded_at"]}))
                index += 1
                sent += 1
                if args.count == 0 or sent < args.count:
                    time.sleep(max(0.0, args.interval))
        except KeyboardInterrupt:
            print("\nStopped.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
