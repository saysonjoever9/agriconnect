from __future__ import annotations

from conftest import API, new_uuid


def test_health_get_and_head(client):
    response = client.get("/health")
    assert response.status_code == 200
    body = response.json()
    assert body["status"] == "ok"
    assert body["service"] == "agriconnect-api"
    assert body["time"].endswith("Z")
    assert response.headers["x-content-type-options"] == "nosniff"
    assert response.headers["x-frame-options"] == "DENY"

    head = client.head("/health")
    assert head.status_code == 200


def test_register_login_and_me(client, make_user):
    user = make_user(email="Maria.Farmer@Example.com", full_name="Maria Santos", region="Iloilo")
    assert user["user"]["email"] == "maria.farmer@example.com"
    assert user["user"]["full_name"] == "Maria Santos"
    assert "password" not in user["user"]

    me = client.get(f"{API}/auth/me", headers=user["headers"])
    assert me.status_code == 200
    assert me.json()["email"] == "maria.farmer@example.com"

    # Duplicate registration is rejected regardless of email casing.
    duplicate = client.post(
        f"{API}/auth/register",
        json={
            "email": "MARIA.FARMER@example.com",
            "password": "An0therPass!123",
            "full_name": "Copycat",
        },
    )
    assert duplicate.status_code == 409

    login = client.post(
        f"{API}/auth/login",
        json={"email": "maria.farmer@example.com", "password": user["password"]},
    )
    assert login.status_code == 200
    assert login.json()["access_token"]

    wrong = client.post(
        f"{API}/auth/login",
        json={"email": "maria.farmer@example.com", "password": "wrong-password"},
    )
    assert wrong.status_code == 401

    unknown = client.post(
        f"{API}/auth/login",
        json={"email": "nobody@example.com", "password": "wrong-password"},
    )
    assert unknown.status_code == 401


def test_auth_validation_errors(client):
    short = client.post(
        f"{API}/auth/register",
        json={"email": "short@example.com", "password": "short", "full_name": "Short Pass"},
    )
    assert short.status_code == 422

    bad_email = client.post(
        f"{API}/auth/register",
        json={"email": "not-an-email", "password": "Str0ngPass!123", "full_name": "Bad Email"},
    )
    assert bad_email.status_code == 422

    too_long = "a" * 80
    long_pass = client.post(
        f"{API}/auth/register",
        json={"email": "long@example.com", "password": too_long, "full_name": "Long Pass"},
    )
    assert long_pass.status_code == 422


def test_protected_routes_require_token(client):
    for method, path in [
        ("get", f"{API}/auth/me"),
        ("get", f"{API}/sync/pull"),
        ("get", f"{API}/weather?latitude=14.6&longitude=121.0"),
        ("get", f"{API}/market/prices"),
        ("get", f"{API}/content/guides"),
        ("get", f"{API}/content/diseases"),
        ("post", f"{API}/assistant/chat"),
        ("get", f"{API}/models/manifest"),
        ("get", f"{API}/iot/devices"),
        ("get", f"{API}/notifications"),
    ]:
        response = getattr(client, method)(path)
        assert response.status_code == 401, f"{method} {path} returned {response.status_code}"

    bad_token = client.get(f"{API}/auth/me", headers={"Authorization": "Bearer not-a-jwt"})
    assert bad_token.status_code == 401


def test_refresh_rotation_and_reuse_detection(client, make_user):
    user = make_user()
    first_refresh = user["refresh"]

    rotated = client.post(f"{API}/auth/refresh", json={"refresh_token": first_refresh})
    assert rotated.status_code == 200
    pair = rotated.json()
    assert pair["refresh_token"] != first_refresh
    assert pair["access_token"] != user["access"]

    # The rotated token is valid, the old one has been revoked.
    again = client.post(f"{API}/auth/refresh", json={"refresh_token": pair["refresh_token"]})
    assert again.status_code == 200

    reuse = client.post(f"{API}/auth/refresh", json={"refresh_token": first_refresh})
    assert reuse.status_code == 401

    me = client.get(f"{API}/auth/me", headers={"Authorization": f"Bearer {pair['access_token']}"})
    assert me.status_code == 200

    # Garbage refresh tokens are rejected.
    garbage = client.post(f"{API}/auth/refresh", json={"refresh_token": "x" * 40})
    assert garbage.status_code == 401


def test_logout_revokes_refresh_token(client, make_user):
    user = make_user()
    logout = client.post(f"{API}/auth/logout", json={"refresh_token": user["refresh"]})
    assert logout.status_code == 204

    refresh = client.post(f"{API}/auth/refresh", json={"refresh_token": user["refresh"]})
    assert refresh.status_code == 401

    # Access tokens are short-lived JWTs (30 min) and are not individually
    # denylisted on logout; the app deletes its local copy and wipes local data.
    me = client.get(f"{API}/auth/me", headers=user["headers"])
    assert me.status_code == 200


def test_unknown_route_and_method(client, make_user):
    user = make_user()
    assert client.get("/api/v1/does-not-exist").status_code == 404
    # Unknown guide ids return 404 for an authenticated user.
    assert (
        client.get(f"{API}/content/guides/{new_uuid()}", headers=user["headers"]).status_code
        == 404
    )
