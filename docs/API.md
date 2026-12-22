# HTTP & WebSocket API

Base URL: `{PUBLIC_BASE_URL}/api/v1` (local default `http://localhost:8000/api/v1`).
Interactive OpenAPI docs are served at `/docs` and `/openapi.json` outside production.

- **Auth**: `Authorization: Bearer <access_token>` for every endpoint marked 🔒.
- **Errors**: FastAPI JSON `{"detail": "..."}` (validation errors use FastAPI's 422
  structure). Timestamps are UTC ISO-8601 with `Z`.
- **Health** (unauthenticated, at the root, *not* under `/api/v1`):
  `GET /health` → `{"status":"ok","service":"agriconnect-api","version":"1.0.0","time":"..."}`
  (`HEAD /health` also returns 200; the mobile connectivity probe checks both `status`
  and `service`). `GET /` returns service metadata.

## Auth — `/api/v1/auth`

| Method | Path | Body / notes |
| --- | --- | --- |
| POST | `/register` | `{email, password (8–72), full_name (2–100), region?}` → `201` `TokenPair` |
| POST | `/login` | `{email, password}` → `TokenPair`; `401` on bad credentials |
| POST | `/refresh` | `{refresh_token}` → new `TokenPair`; refresh tokens rotate (old one is revoked) |
| POST | `/logout` | `{refresh_token}` → `204`; revokes the refresh token |
| GET | `/me` 🔒 | Current `UserOut` |

`TokenPair`: `{access_token, refresh_token, token_type: "bearer", expires_in (seconds, default 1800), user: {id, email, full_name, region, created_at}}`.
Access tokens are JWTs valid for 30 minutes (`ACCESS_TOKEN_MINUTES`); refresh tokens last
30 days (`REFRESH_TOKEN_DAYS`).

## Sync — `/api/v1/sync` 🔒

### `POST /push`

```json
{
  "device_id": "uuid-or-stable-id",
  "operations": [
    {
      "operation_id": "uuid",
      "entity_type": "farm | crop | reminder | activity | detection",
      "entity_id": "uuid",
      "operation": "upsert | delete",
      "updated_at": "2026-12-22T02:00:00.000000Z",
      "data": { "id": "uuid", "created_at": "...", "updated_at": "...", "...": "entity fields" }
    }
  ]
}
```

- Batch size ≤ 100. Fields per entity type: `FarmData`, `CropData`, `ActivityData`,
  `ReminderData`, `DetectionData` in `backend/app/schemas.py`.
- Response: `{results: [{operation_id, entity_type, entity_id, status, server_record?, error?, retryable, already_processed}], server_time}`
  where `status` is `applied | conflict | rejected | duplicate`.
- Each operation is processed in its own transaction. Replaying the same `operation_id`
  returns the stored result with `already_processed: true` (idempotent).
- Conflict safety: if the incoming `updated_at` is strictly older than the stored row,
  the server returns `status: "conflict"` with `server_record` and does not overwrite.
  Missing/soft-deleted dependencies or cross-user references are rejected.
- `rejected` carries `retryable: true` for transient failures; otherwise it is permanent.

### `GET /pull?cursor=0&limit=200`

- `limit` 1–500 (default 200). Returns `{changes: [{entity_type, record}], cursor, has_more, server_time}`.
- `cursor` is the last `SyncChange.seq` returned; pass it back to continue. Records are
  the latest state per entity, ordered by change sequence, including tombstones
  (`deleted: true`).

## Weather — `/api/v1/weather` 🔒

`GET /weather?latitude={lat}&longitude={lon}&days=7` (`days` 1–7). Proxies Open-Meteo,
caches for 30 minutes per rounded coordinate/day key, and serves stale cache if the
upstream fails (`503` if no data). Attribution: **Weather data by Open-Meteo (CC BY 4.0)**.

## Market prices — `/api/v1/market`

| Method | Path | Notes |
| --- | --- | --- |
| GET 🔒 | `/prices?region=&crop=&limit=200` | Latest imported observations (`limit` 1–500), each with `source`, `source_url?`, `observed_at`, `published_at`. Empty list if nothing was imported. |
| POST | `/prices/import` | Operator only, header `X-Admin-Key`. Body `{prices: [MarketPriceIn, ...]}` (1–5000). Returns `{inserted, updated, skipped_older}`; a newer observation for the same crop/region/market/unit replaces the old one. |

The app ships **no fictitious prices**; live values only appear after an operator imports
verified observations (see `backend/scripts/import_market_prices.py`).

## Content — `/api/v1/content`

| Method | Path | Notes |
| --- | --- | --- |
| GET 🔒 | `/guides` | Published offline guides (catalog). |
| GET 🔒 | `/guides/{guide_id}` | Full guide (markdown body). |
| GET 🔒 | `/diseases` | Disease reference library (name, crop, symptoms, management). |

Guides and disease references are also seeded into the local database for offline use.

## Assistant — `/api/v1/assistant` 🔒

`POST /assistant/chat`

```json
{ "message": "When should I water rice?", "farm_context": "optional text", "history": [{"role": "user|assistant", "content": "..."}] }
```

- `message` 2–2000 chars, `farm_context` ≤ 1000 chars, `history` ≤ 10 messages.
- Response: `{answer, provider: "openai" | "knowledge_base", sources: [{title, kind}], disclaimer, model?}`.
- Without `OPENAI_API_KEY` the server answers from the cited knowledge base and labels
  `provider: "knowledge_base"`. Low Data Mode sends no `farm_context` and empty history.

## Models — `/api/v1/models`

| Method | Path | Notes |
| --- | --- | --- |
| GET (public) | `/manifest` | `{models: [{id, name, version, crops, classes_count, size_bytes, sha256, license, download_url, available}]}` |
| GET (public) | `/{model_id}/file` | Binary `.tflite` (currently `plant_disease_model.tflite`, 11,572,700 bytes, Apache-2.0). `404` unknown id, `503` if the file is missing/unreadable. |

The app verifies size and SHA-256 before installing a downloaded model.

## Disease detection — `/api/v1/detections` 🔒

`POST /detections/analyze` — `multipart/form-data` with `crop` (selected crop name) and
`image` (JPEG/PNG/WebP, ≤ `MAX_UPLOAD_BYTES`, default 8 MB).

Response: `{crop_selected, crop_predicted, disease_key, disease_name, confidence, uncertain, uncertain_reason?, top3, model_version, source: "cloud"}`.

- `422`: unsupported crop or invalid/unreadable image.
- `503`: model file unavailable on the server.
- Uncertainty rules (identical on device): confidence < 0.60, top-1/top-2 margin < 0.15,
  or predicted crop ≠ selected crop ⇒ `uncertain: true` with a reason.
- Supported crops: apple, blueberry, cherry, corn (maize), grape, orange, peach, bell
  pepper, potato, raspberry, soybean, squash, strawberry, tomato. Rice and pests are not
  classified.

## Uploads — `/api/v1/uploads` 🔒

`POST /uploads/detection-image` — `multipart/form-data` field `image`. Validates it is a
real image, re-encodes/strips metadata, stores under a random UUID name, and returns
`{url, key, bytes}`. Files are served at `GET /uploads/{key}` (no directory listing).
With `STORAGE_BACKEND=s3` the object is stored in S3/MinIO instead.

## IoT — `/api/v1/iot`

| Method | Path | Notes |
| --- | --- | --- |
| POST 🔒 | `/devices` | `{farm_id, name}` → the device with a one-time `api_key` (`agri_…`); only a hash is stored. |
| GET 🔒 | `/devices?farm_id=` | Devices for the signed-in user (keys are never returned again). |
| POST | `/readings` | Header `X-Device-Key: agri_…`; JSON `{temperature_c?, humidity_pct?, soil_moisture_pct?, light_lux?, recorded_at?}` — at least one value. Readings more than 7 days old or >5 minutes in the future are rejected. Returns the reading and broadcasts it to WebSocket subscribers. |
| GET 🔒 | `/readings?farm_id=&device_id=&limit=100` | Recent readings (newest first). |
| WS | `/ws` | Real-time readings. First client message: `{"type":"auth","token":"<access JWT>"}`. Server replies `{"type":"connected"}`, sends `{"type":"reading","reading":{...}}`, and answers `{"type":"ping"}` with `{"type":"pong"}`. Unauthorized/expired tokens close with code `4401`. |

Fan-out is in-process; run a single worker (`WEB_CONCURRENCY=1`, the Docker default)
unless a shared pub/sub layer is added.

## Notifications (inbox) — `/api/v1/notifications` 🔒

| Method | Path | Notes |
| --- | --- | --- |
| GET | `?since=` | Inbox for the current user, newest first (`since` optional ISO timestamp). |
| POST | `/{notification_id}/read` | Marks one as read; `404` if not owned. |
| POST | `/read-all` | `204`. |
| POST | `/device-tokens` | `{token, platform: "android" \| "ios"}` registers/refreshes an FCM token (used only when FCM is configured). |
| DELETE | `/device-tokens?token=` | `204`. |

Admin: `POST /api/v1/admin/notifications` with `X-Admin-Key` and
`{user_id | user_email, title, body, category?, data?}` (exactly one of `user_id` /
`user_email`). Creates an inbox notification and attempts FCM delivery if
`firebase-admin` + `FIREBASE_CREDENTIALS_PATH` are configured.

## Operator scripts

- `backend/scripts/import_market_prices.py --csv <file> --base-url <url> --admin-key <key>`
  uploads a CSV of verified price observations (the bundled CSV is **sample data**).
- `backend/scripts/simulate_iot.py --device-key agri_... --count 10 --interval 2`
  posts synthetic sensor readings for testing.
- `backend/scripts/make_admin.py` (if present) / direct SQL can be used for account
  administration.
