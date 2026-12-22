"""Shared pytest fixtures.

Environment variables are set *before* importing the application so the test
settings (temporary SQLite database, temporary upload directory, test secrets)
are picked up by the cached Settings singleton.
"""

from __future__ import annotations

import os
import pathlib
import shutil
import tempfile
import uuid

import pytest

BACKEND_DIR = pathlib.Path(__file__).resolve().parent.parent
TMP_DIR = pathlib.Path(tempfile.mkdtemp(prefix="agriconnect_tests_"))
DB_PATH = TMP_DIR / "test.db"

os.environ["ENVIRONMENT"] = "test"
os.environ["DATABASE_URL"] = f"sqlite+aiosqlite:///{DB_PATH.as_posix()}"
os.environ["UPLOAD_DIR"] = str(TMP_DIR / "uploads")
os.environ["MODEL_DIR"] = str(BACKEND_DIR / "models")
os.environ["ADMIN_API_KEY"] = "test-admin-key-0123456789abcdef"
os.environ["JWT_SECRET"] = "test-secret-0123456789-0123456789-0123456789"
os.environ["PUBLIC_BASE_URL"] = "http://testserver"
os.environ["OPENAI_API_KEY"] = ""
os.environ["FIREBASE_CREDENTIALS_PATH"] = ""
os.environ["WEATHER_CACHE_MINUTES"] = "30"
os.environ["AUTO_CREATE_TABLES"] = "true"

from fastapi.testclient import TestClient  # noqa: E402

from app.main import app  # noqa: E402

API = "/api/v1"
ADMIN_KEY = os.environ["ADMIN_API_KEY"]


@pytest.fixture(scope="session")
def client():
    with TestClient(app) as test_client:
        yield test_client
    shutil.rmtree(TMP_DIR, ignore_errors=True)


@pytest.fixture
def make_user(client):
    """Register a fresh user and return credentials + auth headers."""

    def _make(
        email: str | None = None,
        password: str = "Str0ngPass!123",
        full_name: str = "Test Farmer",
        region: str = "Laguna",
    ) -> dict:
        email = email or f"farmer-{uuid.uuid4().hex[:12]}@example.com"
        response = client.post(
            f"{API}/auth/register",
            json={
                "email": email,
                "password": password,
                "full_name": full_name,
                "region": region,
            },
        )
        assert response.status_code == 201, response.text
        data = response.json()
        return {
            "email": email,
            "password": password,
            "access": data["access_token"],
            "refresh": data["refresh_token"],
            "user": data["user"],
            "headers": {"Authorization": f"Bearer {data['access_token']}"},
        }

    return _make


@pytest.fixture(scope="session")
def sample_image_bytes() -> bytes:
    """A deterministic valid JPEG image used by upload/AI tests."""
    import io

    from PIL import Image

    image = Image.new("RGB", (320, 240), color=(60, 130, 70))
    for x in range(0, 320, 8):
        for y in range(0, 240, 8):
            image.putpixel((x, y), ((x * 3) % 255, (y * 5) % 255, 90))
    buffer = io.BytesIO()
    image.save(buffer, format="JPEG", quality=85)
    return buffer.getvalue()


def new_uuid() -> str:
    return str(uuid.uuid4())


def iso(dt) -> str:
    return dt.isoformat().replace("+00:00", "Z")


def sync_op(
    entity_type: str,
    entity_id: str,
    operation: str,
    updated_at: str,
    data: dict | None = None,
    operation_id: str | None = None,
) -> dict:
    return {
        "operation_id": operation_id or new_uuid(),
        "entity_type": entity_type,
        "entity_id": entity_id,
        "operation": operation,
        "updated_at": updated_at,
        "data": data,
    }


def push(client, headers: dict, operations: list[dict], device_id: str = "test-device-0001"):
    return client.post(
        f"{API}/sync/push",
        headers=headers,
        json={"device_id": device_id, "operations": operations},
    )
