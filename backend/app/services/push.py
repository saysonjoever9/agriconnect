"""Optional Firebase Cloud Messaging delivery.

Push delivery is disabled unless FIREBASE_CREDENTIALS_PATH points to a real
service-account JSON and the optional ``firebase-admin`` package is installed.
The notification inbox works regardless, and mobile sync turns new inbox items
into local notifications. We never claim a remote push was delivered when it
was not.
"""

from __future__ import annotations

import logging
from typing import Any

from app.config import settings

logger = logging.getLogger(__name__)


def push_configured() -> bool:
    return bool(settings.firebase_credentials_path)


def send_push(tokens: list[str], title: str, body: str, data: dict[str, Any] | None = None) -> int:
    """Send a multicast notification. Returns the number of accepted tokens."""
    if not tokens or not settings.firebase_credentials_path:
        return 0
    try:
        import firebase_admin  # type: ignore[import-not-found]
        from firebase_admin import credentials, messaging  # type: ignore[import-not-found]
    except ImportError:
        logger.warning("FIREBASE_CREDENTIALS_PATH is set but firebase-admin is not installed")
        return 0
    try:
        if not firebase_admin._apps:  # noqa: SLF001 - documented initialization check
            cred = credentials.Certificate(settings.firebase_credentials_path)
            firebase_admin.initialize_app(cred)
        message = messaging.MulticastMessage(
            tokens=tokens[:500],
            notification=messaging.Notification(title=title, body=body),
            data={k: str(v) for k, v in (data or {}).items()},
        )
        response = messaging.send_each_for_multicast(message)
        return int(response.success_count)
    except Exception:  # noqa: BLE001 - push failure must not break the inbox
        logger.exception("FCM push delivery failed")
        return 0
