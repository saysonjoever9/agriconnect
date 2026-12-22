from __future__ import annotations

from datetime import datetime, timedelta, timezone

from conftest import API, iso, new_uuid, push, sync_op


def farm_data(farm_id: str, name: str, created_at: str, updated_at: str, **extra) -> dict:
    return {
        "id": farm_id,
        "name": name,
        "location": extra.get("location", "Santa Cruz, Laguna"),
        "latitude": extra.get("latitude", 14.28),
        "longitude": extra.get("longitude", 121.41),
        "size_hectares": extra.get("size_hectares", 1.5),
        "notes": extra.get("notes"),
        "created_at": created_at,
        "updated_at": updated_at,
    }


def test_push_creates_records_and_pull_returns_them(client, make_user):
    user = make_user()
    t0 = datetime.now(timezone.utc) - timedelta(minutes=10)
    t1 = t0 + timedelta(seconds=5)
    t2 = t1 + timedelta(seconds=5)
    farm_id, crop_id, act_id = new_uuid(), new_uuid(), new_uuid()

    response = push(
        client,
        user["headers"],
        [
            sync_op("farm", farm_id, "upsert", iso(t1), farm_data(farm_id, "Home Farm", iso(t0), iso(t1))),
            sync_op(
                "crop",
                crop_id,
                "upsert",
                iso(t2),
                {
                    "id": crop_id,
                    "farm_id": farm_id,
                    "name": "Tomato",
                    "variety": "Diamante Max",
                    "area_hectares": 0.5,
                    "planted_on": "2026-01-10",
                    "expected_harvest_on": "2026-04-20",
                    "status": "growing",
                    "notes": "First trial plot",
                    "created_at": iso(t2),
                    "updated_at": iso(t2),
                },
            ),
            sync_op(
                "activity",
                act_id,
                "upsert",
                iso(t2),
                {
                    "id": act_id,
                    "farm_id": farm_id,
                    "crop_id": crop_id,
                    "type": "watering",
                    "title": "Morning watering",
                    "notes": "20 minutes drip",
                    "performed_at": iso(t2),
                    "created_at": iso(t2),
                    "updated_at": iso(t2),
                },
            ),
        ],
    )
    assert response.status_code == 200, response.text
    body = response.json()
    assert [r["status"] for r in body["results"]] == ["applied", "applied", "applied"]
    assert all(r["already_processed"] is False for r in body["results"])
    assert body["results"][0]["server_record"]["name"] == "Home Farm"
    assert body["results"][1]["server_record"]["planted_on"] == "2026-01-10"
    assert body["results"][2]["server_record"]["crop_id"] == crop_id

    pulled = client.get(f"{API}/sync/pull?cursor=0&limit=500", headers=user["headers"])
    assert pulled.status_code == 200
    pull = pulled.json()
    types = [c["entity_type"] for c in pull["changes"]]
    assert {"farm", "crop", "activity"} <= set(types)
    assert pull["cursor"] > 0 and pull["has_more"] is False
    farm_change = next(c for c in pull["changes"] if c["record"]["id"] == farm_id)
    assert farm_change["record"]["deleted"] is False
    assert farm_change["record"]["updated_at"].endswith("Z")

    # Nothing returned for another user.
    other = make_user()
    other_pull = client.get(f"{API}/sync/pull?cursor=0&limit=500", headers=other["headers"])
    assert other_pull.status_code == 200
    assert other_pull.json()["changes"] == []


def test_duplicate_operation_is_idempotent(client, make_user):
    user = make_user()
    now = datetime.now(timezone.utc)
    t0 = now - timedelta(minutes=1)
    farm_id = new_uuid()
    op = sync_op("farm", farm_id, "upsert", iso(now), farm_data(farm_id, "Idempotent Farm", iso(t0), iso(now)))
    first = push(client, user["headers"], [op]).json()["results"][0]
    assert first["status"] == "applied"
    assert first["already_processed"] is False

    # Replaying the exact same operation id returns the stored result.
    second = push(client, user["headers"], [op]).json()["results"][0]
    assert second["status"] == "applied"
    assert second["already_processed"] is True
    assert second["server_record"]["id"] == farm_id

    # Pull shows the entity exactly once (no duplicate change rows collapse in pull).
    pull = client.get(f"{API}/sync/pull?cursor=0&limit=500", headers=user["headers"]).json()
    matching = [c for c in pull["changes"] if c["record"]["id"] == farm_id]
    assert len(matching) == 1


def test_duplicate_operation_id_cannot_be_reused_by_another_user(client, make_user):
    alice = make_user()
    bob = make_user()
    now = datetime.now(timezone.utc)
    farm_id = new_uuid()
    op = sync_op(
        "farm",
        farm_id,
        "upsert",
        iso(now),
        farm_data(farm_id, "Alice Farm", iso(now), iso(now)),
    )
    assert push(client, alice["headers"], [op]).json()["results"][0]["status"] == "applied"

    # Bob replays Alice's operation id for a different entity id.
    stolen = dict(op)
    stolen["entity_id"] = new_uuid()
    result = push(client, bob["headers"], [stolen]).json()["results"][0]
    assert result["status"] == "rejected"
    assert "not accessible" in result["error"].lower()


def test_older_update_is_rejected_as_conflict_with_server_record(client, make_user):
    user = make_user()
    base = datetime.now(timezone.utc) - timedelta(minutes=5)
    t_old = base
    t_new = base + timedelta(seconds=30)
    t_stale = base + timedelta(seconds=10)
    farm_id = new_uuid()

    r1 = push(
        client,
        user["headers"],
        [sync_op("farm", farm_id, "upsert", iso(t_new), farm_data(farm_id, "Server Newer Name", iso(t_old), iso(t_new)))],
    ).json()["results"][0]
    assert r1["status"] == "applied"

    # A stale offline edit arrives late; it must not overwrite the newer server row.
    r2 = push(
        client,
        user["headers"],
        [sync_op("farm", farm_id, "upsert", iso(t_stale), farm_data(farm_id, "Stale Offline Edit", iso(t_old), iso(t_stale)))],
    ).json()["results"][0]
    assert r2["status"] == "conflict"
    assert r2["server_record"]["name"] == "Server Newer Name"
    assert r2["server_record"]["updated_at"] == iso(t_new)
    assert "newer" in r2["error"].lower()

    # Conflict operation is itself idempotent.
    replay = push(
        client,
        user["headers"],
        [
            sync_op(
                "farm",
                farm_id,
                "upsert",
                iso(t_stale),
                farm_data(farm_id, "Stale Offline Edit", iso(t_old), iso(t_stale)),
                operation_id=None,
            )
        ],
    ).json()["results"][0]
    # A *new* operation id with still-older data is again a conflict.
    assert replay["status"] == "conflict"

    # Server state remained the newer record.
    pull = client.get(f"{API}/sync/pull?cursor=0&limit=500", headers=user["headers"]).json()
    farm = next(c["record"] for c in pull["changes"] if c["record"]["id"] == farm_id)
    assert farm["name"] == "Server Newer Name"

    # A genuinely newer edit applies.
    t_newer = t_new + timedelta(seconds=20)
    r3 = push(
        client,
        user["headers"],
        [sync_op("farm", farm_id, "upsert", iso(t_newer), farm_data(farm_id, "Merged Final Name", iso(t_old), iso(t_newer)))],
    ).json()["results"][0]
    assert r3["status"] == "applied"
    assert r3["server_record"]["name"] == "Merged Final Name"


def test_equal_timestamp_last_arriving_write_wins(client, make_user):
    user = make_user()
    t = datetime.now(timezone.utc) - timedelta(minutes=1)
    farm_id = new_uuid()
    payload = farm_data(farm_id, "First Write", iso(t), iso(t))
    first = push(client, user["headers"], [sync_op("farm", farm_id, "upsert", iso(t), payload)]).json()["results"][0]
    assert first["status"] == "applied"

    # Equal timestamp is *not* older, so the newer-arriving operation wins (LWW).
    second = push(
        client,
        user["headers"],
        [sync_op("farm", farm_id, "upsert", iso(t), farm_data(farm_id, "Second Write", iso(t), iso(t)))],
    ).json()["results"][0]
    assert second["status"] == "applied"
    assert second["server_record"]["name"] == "Second Write"


def test_reference_validation_and_ownership_isolation(client, make_user):
    alice = make_user()
    bob = make_user()
    now = datetime.now(timezone.utc)
    t0 = now - timedelta(minutes=2)
    t1 = now - timedelta(minutes=1)
    alice_farm = new_uuid()
    ok = push(client, alice["headers"], [sync_op("farm", alice_farm, "upsert", iso(t1), farm_data(alice_farm, "Alice Farm", iso(t0), iso(t1)))])
    assert ok.json()["results"][0]["status"] == "applied"

    # Bob cannot overwrite Alice's farm by guessing its UUID.
    hijack = push(
        client,
        bob["headers"],
        [sync_op("farm", alice_farm, "upsert", iso(t1), farm_data(alice_farm, "Hijacked", iso(t0), iso(t1)))],
    ).json()["results"][0]
    assert hijack["status"] == "rejected"
    assert hijack["retryable"] is False
    assert "not accessible" in hijack["error"].lower()

    # Bob cannot attach a crop to Alice's farm.
    bob_crop = new_uuid()
    cross = push(
        client,
        bob["headers"],
        [
            sync_op(
                "crop",
                bob_crop,
                "upsert",
                iso(t1),
                {
                    "id": bob_crop,
                    "farm_id": alice_farm,
                    "name": "Rice",
                    "created_at": iso(t0),
                    "updated_at": iso(t1),
                },
            )
        ],
    ).json()["results"][0]
    assert cross["status"] == "rejected"
    assert cross["retryable"] is False

    # Crop referencing a farm that has not been synced yet is retryable.
    missing_farm = new_uuid()
    orphan_crop = new_uuid()
    orphan = push(
        client,
        bob["headers"],
        [
            sync_op(
                "crop",
                orphan_crop,
                "upsert",
                iso(t1),
                {
                    "id": orphan_crop,
                    "farm_id": missing_farm,
                    "name": "Eggplant",
                    "created_at": iso(t0),
                    "updated_at": iso(t1),
                },
            )
        ],
    ).json()["results"][0]
    assert orphan["status"] == "rejected"
    assert orphan["retryable"] is True
    assert "not been synced" in orphan["error"].lower()

    # After Bob's own farm syncs, the same crop applies.
    assert push(
        client,
        bob["headers"],
        [sync_op("farm", missing_farm, "upsert", iso(t1), farm_data(missing_farm, "Bob Farm", iso(t0), iso(t1)))],
    ).json()["results"][0]["status"] == "applied"
    retried = push(
        client,
        bob["headers"],
        [
            sync_op(
                "crop",
                orphan_crop,
                "upsert",
                iso(t1),
                {
                    "id": orphan_crop,
                    "farm_id": missing_farm,
                    "name": "Eggplant",
                    "created_at": iso(t0),
                    "updated_at": iso(t1),
                },
            )
        ],
    ).json()["results"][0]
    assert retried["status"] == "applied"

    # Crop must belong to the same farm as the activity.
    other_farm = new_uuid()
    push(client, bob["headers"], [sync_op("farm", other_farm, "upsert", iso(t1), farm_data(other_farm, "Bob Farm 2", iso(t0), iso(t1)))])
    activity_id = new_uuid()
    mismatch = push(
        client,
        bob["headers"],
        [
            sync_op(
                "activity",
                activity_id,
                "upsert",
                iso(t1),
                {
                    "id": activity_id,
                    "farm_id": other_farm,
                    "crop_id": orphan_crop,
                    "type": "fertilizing",
                    "title": "Side dress",
                    "performed_at": iso(t1),
                    "created_at": iso(t0),
                    "updated_at": iso(t1),
                },
            )
        ],
    ).json()["results"][0]
    assert mismatch["status"] == "rejected"
    assert "does not belong" in mismatch["error"].lower()


def test_tombstone_delete_and_newer_resurrection(client, make_user):
    user = make_user()
    base = datetime.now(timezone.utc) - timedelta(minutes=5)
    t0 = base
    t1 = base + timedelta(seconds=10)
    t2 = base + timedelta(seconds=20)
    t3 = base + timedelta(seconds=30)
    farm_id = new_uuid()

    push(client, user["headers"], [sync_op("farm", farm_id, "upsert", iso(t1), farm_data(farm_id, "To Delete", iso(t0), iso(t1)))])
    deleted = push(client, user["headers"], [sync_op("farm", farm_id, "delete", iso(t2))]).json()["results"][0]
    assert deleted["status"] == "applied"
    assert deleted["server_record"]["deleted"] is True

    # An older edit arriving after the delete is a conflict, not resurrection.
    stale = push(
        client,
        user["headers"],
        [sync_op("farm", farm_id, "upsert", iso(t1) + "", farm_data(farm_id, "Old Edit", iso(t0), iso(t1)))],
    ).json()["results"][0]
    # t1 < t2, so it is stale.
    assert stale["status"] == "conflict"
    assert stale["server_record"]["deleted"] is True

    pull = client.get(f"{API}/sync/pull?cursor=0&limit=500", headers=user["headers"]).json()
    farm = next(c["record"] for c in pull["changes"] if c["record"]["id"] == farm_id)
    assert farm["deleted"] is True

    # Deleting an unknown entity is an idempotent no-op with no server record.
    ghost = new_uuid()
    ghost_delete = push(client, user["headers"], [sync_op("farm", ghost, "delete", iso(t3))]).json()["results"][0]
    assert ghost_delete["status"] == "applied"
    assert ghost_delete["server_record"] is None

    # A newer upsert after delete re-creates the record (last writer wins).
    t4 = base + timedelta(seconds=40)
    revived = push(
        client,
        user["headers"],
        [sync_op("farm", farm_id, "upsert", iso(t4), farm_data(farm_id, "Restored", iso(t0), iso(t4)))],
    ).json()["results"][0]
    assert revived["status"] == "applied"
    assert revived["server_record"]["deleted"] is False


def test_payload_validation_errors(client, make_user):
    user = make_user()
    now = datetime.now(timezone.utc)
    farm_id = new_uuid()

    missing_data = sync_op("farm", farm_id, "upsert", iso(now))
    # Pydantic on the request schema requires data for upserts.
    bad_request = push(client, user["headers"], [missing_data])
    assert bad_request.status_code == 422

    mismatched = sync_op(
        "farm",
        farm_id,
        "upsert",
        iso(now),
        farm_data(new_uuid(), "Wrong Id", iso(now), iso(now)),
    )
    result = push(client, user["headers"], [mismatched]).json()["results"][0]
    assert result["status"] == "rejected"
    assert "does not match" in result["error"]

    # Payload updated_at must match the operation updated_at.
    same_id = farm_data(farm_id, "Mismatch", iso(now), iso(now))
    wrong_ts = sync_op("farm", farm_id, "upsert", iso(now + timedelta(minutes=1)), same_id)
    result2 = push(client, user["headers"], [wrong_ts]).json()["results"][0]
    assert result2["status"] == "rejected"
    assert "updated_at" in result2["error"]

    # Invalid field values are rejected without failing the rest of the batch.
    bad_payload = farm_data(farm_id, "", iso(now), iso(now))
    good_id = new_uuid()
    batch = push(
        client,
        user["headers"],
        [
            sync_op("farm", farm_id, "upsert", iso(now), bad_payload),
            sync_op("farm", good_id, "upsert", iso(now), farm_data(good_id, "Valid Farm", iso(now), iso(now))),
        ],
    ).json()["results"]
    assert batch[0]["status"] == "rejected"
    assert "Invalid farm data" in batch[0]["error"]
    assert batch[1]["status"] == "applied"

    # Batch size limit of 100 operations is enforced at the schema level.
    too_many = [
        sync_op("farm", new_uuid(), "upsert", iso(now), {}) for _ in range(101)
    ]
    assert push(client, user["headers"], too_many).status_code == 422


def test_all_entity_types_round_trip(client, make_user):
    user = make_user()
    base = datetime.now(timezone.utc) - timedelta(minutes=5)
    t0 = base
    t1 = base + timedelta(seconds=2)
    farm_id, crop_id, act_id, rem_id, det_id = (new_uuid() for _ in range(5))
    ops = [
        sync_op("farm", farm_id, "upsert", iso(t1), farm_data(farm_id, "Full Farm", iso(t0), iso(t1))),
        sync_op(
            "crop",
            crop_id,
            "upsert",
            iso(t1),
            {"id": crop_id, "farm_id": farm_id, "name": "Rice", "status": "flowering", "created_at": iso(t0), "updated_at": iso(t1)},
        ),
        sync_op(
            "reminder",
            rem_id,
            "upsert",
            iso(t1),
            {
                "id": rem_id,
                "farm_id": farm_id,
                "title": "Apply organic compost",
                "notes": "One handful per hill",
                "due_at": "2026-02-01T22:00:00Z",
                "completed": False,
                "created_at": iso(t0),
                "updated_at": iso(t1),
            },
        ),
        sync_op(
            "activity",
            act_id,
            "upsert",
            iso(t1),
            {
                "id": act_id,
                "farm_id": farm_id,
                "crop_id": crop_id,
                "type": "planting",
                "title": "Transplanted seedlings",
                "performed_at": iso(t1),
                "created_at": iso(t0),
                "updated_at": iso(t1),
            },
        ),
        sync_op(
            "detection",
            det_id,
            "upsert",
            iso(t1),
            {
                "id": det_id,
                "farm_id": farm_id,
                "crop_selected": "Tomato",
                "crop_predicted": "Tomato",
                "disease_key": "tomato_early_blight",
                "disease_name": "Tomato early blight",
                "confidence": 0.91,
                "uncertain": False,
                "source": "on_device",
                "model_version": "plantvillage-38class-1.0.0",
                "image_url": None,
                "notes": "Lower leaves",
                "captured_at": iso(t1),
                "created_at": iso(t0),
                "updated_at": iso(t1),
            },
        ),
    ]
    results = push(client, user["headers"], ops).json()["results"]
    assert [r["status"] for r in results] == ["applied"] * 5

    # Complete a reminder, then sync it again with a newer timestamp.
    t2 = base + timedelta(seconds=10)
    completed = push(
        client,
        user["headers"],
        [
            sync_op(
                "reminder",
                rem_id,
                "upsert",
                iso(t2),
                {
                    "id": rem_id,
                    "farm_id": farm_id,
                    "title": "Apply organic compost",
                    "notes": "Done",
                    "due_at": "2026-02-01T22:00:00Z",
                    "completed": True,
                    "completed_at": iso(t2),
                    "created_at": iso(t0),
                    "updated_at": iso(t2),
                },
            )
        ],
    ).json()["results"][0]
    assert completed["status"] == "applied"
    assert completed["server_record"]["completed"] is True
    assert completed["server_record"]["completed_at"] == iso(t2)

    pull = client.get(f"{API}/sync/pull?cursor=0&limit=500", headers=user["headers"]).json()
    types = {c["entity_type"]: c["record"] for c in pull["changes"]}
    assert set(types) == {"farm", "crop", "activity", "reminder", "detection"}
    assert types["detection"]["confidence"] == 0.91
    assert types["reminder"]["completed"] is True


def test_pull_cursor_pagination_and_incremental_sync(client, make_user):
    user = make_user()
    base = datetime.now(timezone.utc) - timedelta(minutes=2)
    ids = []
    ops = []
    for i in range(5):
        farm_id = new_uuid()
        ids.append(farm_id)
        ts = base + timedelta(seconds=i)
        ops.append(sync_op("farm", farm_id, "upsert", iso(ts), farm_data(farm_id, f"Farm {i}", iso(ts), iso(ts))))
    results = push(client, user["headers"], ops).json()["results"]
    assert [r["status"] for r in results] == ["applied"] * 5

    collected = []
    cursor = 0
    pages = 0
    while True:
        page = client.get(f"{API}/sync/pull?cursor={cursor}&limit=2", headers=user["headers"]).json()
        pages += 1
        collected.extend(c["record"]["id"] for c in page["changes"])
        cursor = page["cursor"]
        if not page["has_more"]:
            break
        assert pages < 10
    assert sorted(collected) == sorted(ids)
    assert pages >= 3

    # Nothing new after the final cursor.
    empty = client.get(f"{API}/sync/pull?cursor={cursor}", headers=user["headers"]).json()
    assert empty["changes"] == []
    assert empty["cursor"] == cursor
    assert empty["has_more"] is False

    # A subsequent change is returned after the cursor.
    new_farm = new_uuid()
    ts = base + timedelta(seconds=30)
    push(client, user["headers"], [sync_op("farm", new_farm, "upsert", iso(ts), farm_data(new_farm, "Late Farm", iso(ts), iso(ts)))])
    incremental = client.get(f"{API}/sync/pull?cursor={cursor}", headers=user["headers"]).json()
    assert [c["record"]["id"] for c in incremental["changes"]] == [new_farm]
    assert incremental["cursor"] > cursor

    # Cursor validation.
    assert client.get(f"{API}/sync/pull?cursor=-1", headers=user["headers"]).status_code == 422
    assert client.get(f"{API}/sync/pull?limit=0", headers=user["headers"]).status_code == 422
    assert client.get(f"{API}/sync/pull?limit=501", headers=user["headers"]).status_code == 422
