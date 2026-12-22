from __future__ import annotations

import sqlite3
from datetime import datetime, timedelta, timezone

import conftest
from conftest import ADMIN_KEY, API, iso, new_uuid, push, sync_op
from app.services import weather_service as ws
from app.services.weather_service import WeatherUpstreamError


def _headers(user: dict) -> dict:
    return user["headers"]


# ------------------------------------------------------------------ Content


def test_content_guides_and_diseases(client, make_user):
    user = make_user()
    assert client.get(f"{API}/content/guides").status_code == 401
    assert client.get(f"{API}/content/diseases").status_code == 401

    guides = client.get(f"{API}/content/guides", headers=_headers(user))
    assert guides.status_code == 200
    items = guides.json()
    assert len(items) == 7
    assert all({"id", "title", "category", "summary", "read_minutes", "version", "updated_at"} <= set(g) for g in items)
    assert "content_md" not in items[0]

    guide = client.get(f"{API}/content/guides/{items[0]['id']}", headers=_headers(user))
    assert guide.status_code == 200
    assert len(guide.json()["content_md"]) > 100

    missing = client.get(f"{API}/content/guides/not-a-guide", headers=_headers(user))
    assert missing.status_code == 404

    diseases = client.get(f"{API}/content/diseases", headers=_headers(user))
    assert diseases.status_code == 200
    rows = diseases.json()
    assert len(rows) == 38
    for row in rows:
        assert row["symptoms"] and row["management"] and row["prevention"]
        assert row["summary"]
        assert isinstance(row["healthy"], bool)
    keys = {row["key"] for row in rows}
    assert {"tomato_early_blight", "tomato_healthy", "corn_common_rust"} <= keys


# ------------------------------------------------------------------ Market


def _price(observed_at: datetime, price_min: float, price_max: float, price_avg: float, **extra) -> dict:
    payload = {
        "crop": "Tomato",
        "variety": "Diamante Max",
        "region": "Laguna",
        "market": "San Pablo City Public Market",
        "unit": "kg",
        "price_min": price_min,
        "price_max": price_max,
        "price_avg": price_avg,
        "source": "Operator-verified sample (not live)",
        "source_url": "https://example.org/price-source",
        "observed_at": iso(observed_at),
    }
    payload.update(extra)
    return payload


def test_market_import_requires_admin_and_deduplicates(client, make_user):
    user = make_user()
    assert client.get(f"{API}/market/prices").status_code == 401

    # No seeded fake prices: a fresh region is empty.
    empty = client.get(f"{API}/market/prices?region=Zambales", headers=_headers(user))
    assert empty.status_code == 200
    assert empty.json() == []

    observed = datetime.now(timezone.utc) - timedelta(hours=2)
    body = {"prices": [_price(observed, 40.0, 60.0, 50.0, region="Zambales", market="Iba Public Market")]}

    assert client.post(f"{API}/market/prices/import", json=body).status_code == 401
    wrong = client.post(f"{API}/market/prices/import", json=body, headers={"X-Admin-Key": "wrong-key"})
    assert wrong.status_code == 401

    first = client.post(f"{API}/market/prices/import", json=body, headers={"X-Admin-Key": ADMIN_KEY})
    assert first.status_code == 200
    assert first.json() == {"inserted": 1, "updated": 0, "skipped_older": 0}

    # Re-importing the same observation neither duplicates nor updates it.
    again = client.post(f"{API}/market/prices/import", json=body, headers={"X-Admin-Key": ADMIN_KEY})
    assert again.json() == {"inserted": 0, "updated": 0, "skipped_older": 1}

    # A newer observation updates the same single row.
    newer = observed + timedelta(hours=1)
    updated_body = {"prices": [_price(newer, 45.0, 65.0, 55.0, region="Zambales", market="Iba Public Market")]}
    updated = client.post(f"{API}/market/prices/import", json=updated_body, headers={"X-Admin-Key": ADMIN_KEY})
    assert updated.json() == {"inserted": 0, "updated": 1, "skipped_older": 0}

    # An older observation is ignored.
    older_body = {"prices": [_price(observed, 1.0, 2.0, 1.5, region="Zambales", market="Iba Public Market")]}
    skipped = client.post(f"{API}/market/prices/import", json=older_body, headers={"X-Admin-Key": ADMIN_KEY})
    assert skipped.json() == {"inserted": 0, "updated": 0, "skipped_older": 1}

    listed = client.get(f"{API}/market/prices?region=Zambales", headers=_headers(user))
    assert listed.status_code == 200
    rows = listed.json()
    assert len(rows) == 1
    row = rows[0]
    assert row["price_avg"] == 55.0
    assert row["observed_at"] == iso(newer)
    assert row["source"] == "Operator-verified sample (not live)"
    assert row["source_url"] == "https://example.org/price-source"

    # A second region/crop is a distinct row.
    other = {"prices": [_price(newer, 20.0, 30.0, 25.0, crop="Eggplant", region="Batangas", market="Lipa Market")]}
    assert client.post(f"{API}/market/prices/import", json=other, headers={"X-Admin-Key": ADMIN_KEY}).json()["inserted"] == 1
    filtered = client.get(f"{API}/market/prices?crop=eggplant", headers=_headers(user)).json()
    assert len(filtered) == 1 and filtered[0]["crop"] == "Eggplant"

    # Business rules are enforced.
    invalid = {"prices": [_price(newer, 60.0, 40.0, 50.0)]}
    assert client.post(f"{API}/market/prices/import", json=invalid, headers={"X-Admin-Key": ADMIN_KEY}).status_code == 422
    avg_outside = {"prices": [_price(newer, 10.0, 20.0, 30.0)]}
    assert client.post(f"{API}/market/prices/import", json=avg_outside, headers={"X-Admin-Key": ADMIN_KEY}).status_code == 422


# ---------------------------------------------------------------- Assistant


def test_assistant_chat_uses_cited_knowledge_base_without_llm(client, make_user):
    user = make_user()
    assert client.post(f"{API}/assistant/chat", json={"message": "yellow leaves on tomato"}).status_code == 401

    response = client.post(
        f"{API}/assistant/chat",
        headers=_headers(user),
        json={"message": "My tomato leaves have yellow spots and brown patches", "history": []},
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert body["provider"] == "knowledge_base"
    assert body["model"] is None
    assert body["disclaimer"]
    assert body["answer"]
    assert "knowledge base" in body["answer"].lower()
    assert len(body["sources"]) >= 1
    assert all(s["kind"] in {"guide", "disease"} for s in body["sources"])

    no_match = client.post(
        f"{API}/assistant/chat",
        headers=_headers(user),
        json={"message": "zzzz qqqq xxxx"},
    )
    assert no_match.status_code == 200
    nbody = no_match.json()
    assert nbody["provider"] == "knowledge_base"
    assert nbody["sources"] == []
    assert "could not find" in nbody["answer"].lower()

    too_short = client.post(f"{API}/assistant/chat", headers=_headers(user), json={"message": "a"})
    assert too_short.status_code == 422


# ------------------------------------------------------------------ Weather

FAKE_WEATHER = {
    "latitude": 14.676,
    "longitude": 121.044,
    "timezone": "Asia/Manila",
    "current": {
        "time": "2026-01-15T10:00",
        "temperature_c": 29.5,
        "humidity_pct": 78,
        "precipitation_mm": 0.0,
        "rain_mm": 0.0,
        "wind_speed_kmh": 12.0,
        "is_day": True,
        "weather_code": 2,
        "condition": "Partly cloudy",
    },
    "daily": [
        {
            "date": "2026-01-15",
            "weather_code": 2,
            "condition": "Partly cloudy",
            "temp_max_c": 31.0,
            "temp_min_c": 24.0,
            "precipitation_mm": 1.2,
            "precipitation_probability_pct": 40,
        }
    ],
    "attribution": ws.ATTRIBUTION,
}


def test_weather_cache_and_stale_fallback(client, make_user, monkeypatch):
    user = make_user()
    assert client.get(f"{API}/weather?latitude=14.676&longitude=121.044").status_code == 401
    assert client.get(f"{API}/weather?latitude=999&longitude=121.044", headers=_headers(user)).status_code == 422
    assert client.get(f"{API}/weather?latitude=14.676&longitude=121.044&days=8", headers=_headers(user)).status_code == 422

    calls = {"count": 0}

    async def fake_fetch(lat, lon, days):
        calls["count"] += 1
        return FAKE_WEATHER

    monkeypatch.setattr(ws, "fetch_forecast", fake_fetch)

    first = client.get(f"{API}/weather?latitude=14.676&longitude=121.044&days=3", headers=_headers(user))
    assert first.status_code == 200, first.text
    body = first.json()
    assert body["cached"] is False
    assert body["stale"] is False
    assert body["fetched_at"].endswith("Z")
    assert body["attribution"] == ws.ATTRIBUTION
    assert body["current"]["temperature_c"] == 29.5
    assert calls["count"] == 1

    second = client.get(f"{API}/weather?latitude=14.676&longitude=121.044&days=3", headers=_headers(user))
    assert second.status_code == 200
    assert second.json()["cached"] is True
    assert second.json()["stale"] is False
    assert second.json()["fetched_at"] == body["fetched_at"]
    assert calls["count"] == 1  # served from DB cache, no upstream call

    # Expire the cache row and make the upstream fail: stale cache is served.
    with sqlite3.connect(conftest.DB_PATH) as conn:
        conn.execute("UPDATE weather_cache SET expires_at_us = 0 WHERE cache_key = '14.68,121.04,d3'")
        conn.commit()

    async def failing_fetch(lat, lon, days):
        calls["count"] += 1
        raise WeatherUpstreamError("The weather service is temporarily unavailable")

    monkeypatch.setattr(ws, "fetch_forecast", failing_fetch)
    stale = client.get(f"{API}/weather?latitude=14.676&longitude=121.044&days=3", headers=_headers(user))
    assert stale.status_code == 200
    assert stale.json()["cached"] is True
    assert stale.json()["stale"] is True
    assert stale.json()["current"]["temperature_c"] == 29.5
    assert calls["count"] == 2

    # No cache and failing upstream -> honest 503.
    uncached = client.get(f"{API}/weather?latitude=10.3157&longitude=123.8854", headers=_headers(user))
    assert uncached.status_code == 503
    assert "unavailable" in uncached.json()["detail"].lower()

    # Upstream recovers -> fresh data replaces the stale cache.
    async def recovered_fetch(lat, lon, days):
        return {**FAKE_WEATHER, "latitude": lat, "longitude": lon}

    monkeypatch.setattr(ws, "fetch_forecast", recovered_fetch)
    fresh = client.get(f"{API}/weather?latitude=14.676&longitude=121.044&days=3", headers=_headers(user))
    assert fresh.status_code == 200
    assert fresh.json()["cached"] is False
    assert fresh.json()["stale"] is False


# ----------------------------------------------------------------------- IoT


def _farm_for(client, user, name="IoT Farm"):
    now = datetime.now(timezone.utc) - timedelta(minutes=1)
    farm_id = new_uuid()
    result = push(
        client,
        _headers(user),
        [sync_op("farm", farm_id, "upsert", iso(now), {"id": farm_id, "name": name, "created_at": iso(now), "updated_at": iso(now)})],
    ).json()["results"][0]
    assert result["status"] == "applied"
    return farm_id


def test_iot_device_creation_ingestion_and_ownership(client, make_user):
    alice = make_user()
    bob = make_user()
    farm_id = _farm_for(client, alice)

    assert client.post(f"{API}/iot/devices", json={"farm_id": farm_id, "name": "Field Node 1"}).status_code == 401
    assert client.post(f"{API}/iot/devices", headers=_headers(alice), json={"farm_id": new_uuid(), "name": "Ghost"}).status_code == 404
    assert client.post(f"{API}/iot/devices", headers=_headers(bob), json={"farm_id": farm_id, "name": "Steal"}).status_code == 404

    created = client.post(f"{API}/iot/devices", headers=_headers(alice), json={"farm_id": farm_id, "name": "Field Node 1"})
    assert created.status_code == 201, created.text
    device = created.json()
    api_key = device["api_key"]
    assert api_key.startswith("agri_")
    assert device["farm_id"] == farm_id

    listed = client.get(f"{API}/iot/devices", headers=_headers(alice)).json()
    assert len(listed) == 1
    assert listed[0]["id"] == device["id"]
    assert listed[0]["api_key"] is None  # secret is shown only once at creation

    # Bad / missing device keys are rejected.
    payload = {"temperature_c": 29.4, "humidity_pct": 76.0, "soil_moisture_pct": 41.5, "light_lux": 12000}
    assert client.post(f"{API}/iot/readings", json=payload).status_code == 401
    assert client.post(f"{API}/iot/readings", json=payload, headers={"X-Device-Key": "agri_deadbeef_wrong"}).status_code == 401
    assert client.post(f"{API}/iot/readings", json=payload, headers={"X-Device-Key": api_key[:-2] + "xx"}).status_code == 401

    # Validation: at least one reading, plausible values, not in the future.
    assert client.post(f"{API}/iot/readings", json={}, headers={"X-Device-Key": api_key}).status_code == 422
    assert client.post(f"{API}/iot/readings", json={"humidity_pct": 150}, headers={"X-Device-Key": api_key}).status_code == 422
    future = (datetime.now(timezone.utc) + timedelta(hours=1)).isoformat()
    assert client.post(f"{API}/iot/readings", json={**payload, "recorded_at": future}, headers={"X-Device-Key": api_key}).status_code == 422
    too_old = (datetime.now(timezone.utc) - timedelta(days=30)).isoformat()
    assert client.post(f"{API}/iot/readings", json={**payload, "recorded_at": too_old}, headers={"X-Device-Key": api_key}).status_code == 422

    ingested = client.post(f"{API}/iot/readings", json=payload, headers={"X-Device-Key": api_key})
    assert ingested.status_code == 201, ingested.text
    reading = ingested.json()
    assert reading["device_id"] == device["id"]
    assert reading["device_name"] == "Field Node 1"
    assert reading["farm_id"] == farm_id
    assert reading["temperature_c"] == 29.4
    assert reading["id"] is not None

    # A reading with only one sensor value is accepted.
    partial = client.post(f"{API}/iot/readings", json={"soil_moisture_pct": 39.0}, headers={"X-Device-Key": api_key})
    assert partial.status_code == 201
    assert partial.json()["soil_moisture_pct"] == 39.0

    history = client.get(f"{API}/iot/readings", headers=_headers(alice))
    assert history.status_code == 200
    rows = history.json()
    assert len(rows) == 2
    assert rows[0]["id"] < rows[1]["id"]  # chronological order
    assert rows[0]["temperature_c"] == 29.4
    assert rows[1]["soil_moisture_pct"] == 39.0

    filtered = client.get(f"{API}/iot/readings?farm_id={farm_id}&limit=1", headers=_headers(alice)).json()
    assert len(filtered) == 1
    assert filtered[0]["soil_moisture_pct"] == 39.0

    # Other users cannot see Alice's devices or readings.
    assert client.get(f"{API}/iot/devices", headers=_headers(bob)).json() == []
    assert client.get(f"{API}/iot/readings", headers=_headers(bob)).json() == []
    assert client.get(f"{API}/iot/readings").status_code == 401

    # Device metadata shows last_seen_at after ingestion.
    refreshed = client.get(f"{API}/iot/devices", headers=_headers(alice)).json()[0]
    assert refreshed["last_seen_at"] is not None


def test_iot_websocket_authentication_and_realtime_broadcast(client, make_user):
    user = make_user()
    farm_id = _farm_for(client, user, "Realtime Farm")
    device = client.post(
        f"{API}/iot/devices", headers=_headers(user), json={"farm_id": farm_id, "name": "Realtime Node"}
    ).json()
    api_key = device["api_key"]

    # Invalid token is rejected with close code 4401.
    with client.websocket_connect(f"{API}/iot/ws") as ws:
        ws.send_json({"type": "auth", "token": "not-a-valid-token"})
        message = ws.receive()
        assert message["type"] == "websocket.close"
        assert message["code"] == 4401

    # Wrong first message type is rejected.
    with client.websocket_connect(f"{API}/iot/ws") as ws:
        ws.send_json({"type": "ping"})
        message = ws.receive()
        assert message["type"] == "websocket.close"
        assert message["code"] == 4401

    # Valid auth -> connected, ping/pong, then live reading broadcast.
    with client.websocket_connect(f"{API}/iot/ws") as ws:
        ws.send_json({"type": "auth", "token": user["access"]})
        assert ws.receive_json() == {"type": "connected"}
        ws.send_json({"type": "ping"})
        assert ws.receive_json() == {"type": "pong"}

        ingest = client.post(
            f"{API}/iot/readings",
            headers={"X-Device-Key": api_key},
            json={"temperature_c": 31.2, "soil_moisture_pct": 35.0},
        )
        assert ingest.status_code == 201
        event = ws.receive_json()
        assert event["type"] == "reading"
        assert event["reading"]["device_id"] == device["id"]
        assert event["reading"]["device_name"] == "Realtime Node"
        assert event["reading"]["temperature_c"] == 31.2
        assert event["reading"]["recorded_at"].endswith("Z")


# ------------------------------------------------------------- Notifications


def test_notification_inbox_admin_publish_and_device_tokens(client, make_user):
    alice = make_user(full_name="Alice Farmer")
    bob = make_user(full_name="Bob Farmer")

    payload = {
        "user_email": alice["email"],
        "title": "Heavy rain advisory",
        "body": "Secure seedlings and check drainage before tonight.",
        "category": "weather",
        "data": {"kind": "weather"},
    }
    # Admin key required.
    assert client.post(f"{API}/admin/notifications", json=payload).status_code == 401
    assert client.post(f"{API}/admin/notifications", json=payload, headers={"X-Admin-Key": "nope"}).status_code == 401

    published = client.post(f"{API}/admin/notifications", json=payload, headers={"X-Admin-Key": ADMIN_KEY})
    assert published.status_code == 200, published.text
    notification = published.json()
    assert notification["read"] is False
    assert notification["data"] == {"kind": "weather"}

    # Target validation.
    bad_target = {"title": "x", "body": "y"}
    assert client.post(f"{API}/admin/notifications", json=bad_target, headers={"X-Admin-Key": ADMIN_KEY}).status_code == 422
    unknown_user = {**payload, "user_email": "nobody@example.com"}
    assert client.post(f"{API}/admin/notifications", json=unknown_user, headers={"X-Admin-Key": ADMIN_KEY}).status_code == 404

    # Publish by user id too.
    by_id = {**payload, "user_email": None, "user_id": alice["user"]["id"], "title": "Second notice"}
    second = client.post(f"{API}/admin/notifications", json=by_id, headers={"X-Admin-Key": ADMIN_KEY})
    assert second.status_code == 200

    listed = client.get(f"{API}/notifications", headers=_headers(alice))
    assert listed.status_code == 200
    rows = listed.json()
    assert [r["title"] for r in rows] == ["Heavy rain advisory", "Second notice"]
    assert all(r["read"] is False for r in rows)

    # Bob's inbox is empty and he cannot mark Alice's notification as read.
    assert client.get(f"{API}/notifications", headers=_headers(bob)).json() == []
    forbidden = client.post(f"{API}/notifications/{notification['id']}/read", headers=_headers(bob))
    assert forbidden.status_code == 404

    read = client.post(f"{API}/notifications/{notification['id']}/read", headers=_headers(alice))
    assert read.status_code == 200
    assert read.json()["read"] is True

    since = iso(datetime.now(timezone.utc) - timedelta(minutes=5))
    incremental = client.get(f"{API}/notifications", params={"since": since}, headers=_headers(alice)).json()
    assert len(incremental) == 2

    read_all = client.post(f"{API}/notifications/read-all", headers=_headers(alice))
    assert read_all.status_code == 204
    assert all(r["read"] for r in client.get(f"{API}/notifications", headers=_headers(alice)).json())

    # Device token registration/removal.
    token = "fcm-test-token-" + "x" * 30
    assert client.post(f"{API}/notifications/device-tokens", headers=_headers(alice), json={"token": token, "platform": "android"}).status_code == 204
    assert client.post(f"{API}/notifications/device-tokens", headers=_headers(alice), json={"token": token, "platform": "ios"}).status_code == 204
    assert client.post(f"{API}/notifications/device-tokens", headers=_headers(alice), json={"token": "short", "platform": "android"}).status_code == 422
    assert client.delete(f"{API}/notifications/device-tokens?token={token}", headers=_headers(alice)).status_code == 204
    assert client.post(f"{API}/notifications/device-tokens", json={"token": token, "platform": "android"}).status_code == 401
