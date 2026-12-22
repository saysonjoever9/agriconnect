from __future__ import annotations

from datetime import datetime, timezone


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


def to_epoch_us(value: datetime) -> int:
    """Convert a datetime to a UTC microsecond epoch.

    Naive datetimes are treated as UTC. This keeps SQLite and PostgreSQL
    behaviour identical and gives the sync protocol a monotonic integer field.
    """
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return int(value.astimezone(timezone.utc).timestamp() * 1_000_000)


def from_epoch_us(value: int | None) -> datetime | None:
    if value is None:
        return None
    return datetime.fromtimestamp(value / 1_000_000, tz=timezone.utc)


def now_epoch_us() -> int:
    return to_epoch_us(utcnow())
