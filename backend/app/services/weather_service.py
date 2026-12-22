from __future__ import annotations

import logging
from datetime import datetime, timezone
from typing import Any

import httpx
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import settings
from app.models import WeatherCache
from app.timeutils import from_epoch_us, now_epoch_us

logger = logging.getLogger(__name__)

ATTRIBUTION = "Weather data by Open-Meteo (CC BY 4.0)"

# WMO weather interpretation codes used by Open-Meteo.
WMO_CODES: dict[int, str] = {
    0: "Clear sky",
    1: "Mainly clear",
    2: "Partly cloudy",
    3: "Overcast",
    45: "Fog",
    48: "Depositing rime fog",
    51: "Light drizzle",
    53: "Moderate drizzle",
    55: "Dense drizzle",
    56: "Light freezing drizzle",
    57: "Dense freezing drizzle",
    61: "Slight rain",
    63: "Moderate rain",
    65: "Heavy rain",
    66: "Light freezing rain",
    67: "Heavy freezing rain",
    71: "Slight snow",
    73: "Moderate snow",
    75: "Heavy snow",
    77: "Snow grains",
    80: "Slight rain showers",
    81: "Moderate rain showers",
    82: "Violent rain showers",
    85: "Slight snow showers",
    86: "Heavy snow showers",
    95: "Thunderstorm",
    96: "Thunderstorm with slight hail",
    99: "Thunderstorm with heavy hail",
}


class WeatherUpstreamError(RuntimeError):
    pass


def describe_code(code: int | None) -> str:
    if code is None:
        return "Unknown"
    return WMO_CODES.get(int(code), f"Weather code {code}")


def _iso_from_us(value_us: int) -> str:
    dt = from_epoch_us(value_us)
    assert dt is not None
    return dt.isoformat().replace("+00:00", "Z")


async def fetch_forecast(latitude: float, longitude: float, days: int) -> dict[str, Any]:
    """Fetch current weather and a daily outlook from Open-Meteo."""
    params = {
        "latitude": f"{latitude:.4f}",
        "longitude": f"{longitude:.4f}",
        "current": ",".join(
            [
                "temperature_2m",
                "relative_humidity_2m",
                "precipitation",
                "rain",
                "weather_code",
                "wind_speed_10m",
                "is_day",
            ]
        ),
        "daily": ",".join(
            [
                "weather_code",
                "temperature_2m_max",
                "temperature_2m_min",
                "precipitation_sum",
                "precipitation_probability_max",
            ]
        ),
        "timezone": "auto",
        "forecast_days": days,
        "wind_speed_unit": "kmh",
    }
    try:
        async with httpx.AsyncClient(timeout=httpx.Timeout(12.0)) as client:
            response = await client.get(settings.weather_base_url, params=params)
            response.raise_for_status()
            data = response.json()
    except (httpx.HTTPError, ValueError) as exc:
        raise WeatherUpstreamError("The weather service is temporarily unavailable") from exc

    current_raw = data.get("current") or {}
    daily_raw = data.get("daily") or {}
    current_code = current_raw.get("weather_code")
    current = {
        "time": current_raw.get("time"),
        "temperature_c": current_raw.get("temperature_2m"),
        "humidity_pct": current_raw.get("relative_humidity_2m"),
        "precipitation_mm": current_raw.get("precipitation"),
        "rain_mm": current_raw.get("rain"),
        "wind_speed_kmh": current_raw.get("wind_speed_10m"),
        "is_day": bool(current_raw.get("is_day", 1)),
        "weather_code": current_code,
        "condition": describe_code(current_code),
    }
    daily: list[dict[str, Any]] = []
    times = daily_raw.get("time") or []
    for idx, day in enumerate(times):
        code = (daily_raw.get("weather_code") or [None] * len(times))[idx]
        daily.append(
            {
                "date": day,
                "weather_code": code,
                "condition": describe_code(code),
                "temp_max_c": (daily_raw.get("temperature_2m_max") or [None] * len(times))[idx],
                "temp_min_c": (daily_raw.get("temperature_2m_min") or [None] * len(times))[idx],
                "precipitation_mm": (daily_raw.get("precipitation_sum") or [None] * len(times))[idx],
                "precipitation_probability_pct": (
                    daily_raw.get("precipitation_probability_max") or [None] * len(times)
                )[idx],
            }
        )
    return {
        "latitude": data.get("latitude", latitude),
        "longitude": data.get("longitude", longitude),
        "timezone": data.get("timezone"),
        "current": current,
        "daily": daily,
        "attribution": ATTRIBUTION,
    }


async def get_weather(
    db: AsyncSession, latitude: float, longitude: float, days: int
) -> dict[str, Any]:
    cache_key = f"{latitude:.2f},{longitude:.2f},d{days}"
    now = now_epoch_us()
    cached = await db.get(WeatherCache, cache_key)
    if cached is not None and cached.expires_at_us > now:
        payload = dict(cached.payload)
        payload["fetched_at"] = _iso_from_us(cached.fetched_at_us)
        payload["cached"] = True
        payload["stale"] = False
        return payload

    try:
        payload = await fetch_forecast(latitude, longitude, days)
    except WeatherUpstreamError:
        if cached is not None:
            stale = dict(cached.payload)
            stale["fetched_at"] = _iso_from_us(cached.fetched_at_us)
            stale["cached"] = True
            stale["stale"] = True
            return stale
        raise

    fetched_at = now_epoch_us()
    expires_at = fetched_at + settings.weather_cache_minutes * 60 * 1_000_000
    if cached is None:
        db.add(
            WeatherCache(
                cache_key=cache_key,
                payload=payload,
                fetched_at_us=fetched_at,
                expires_at_us=expires_at,
            )
        )
    else:
        cached.payload = payload
        cached.fetched_at_us = fetched_at
        cached.expires_at_us = expires_at
    await db.commit()
    result = dict(payload)
    result["fetched_at"] = _iso_from_us(fetched_at)
    result["cached"] = False
    result["stale"] = False
    return result


def iso_now() -> str:
    return datetime.now(timezone.utc).isoformat().replace("+00:00", "Z")
