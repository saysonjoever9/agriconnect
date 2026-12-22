# Architecture

AgriConnect AI is an **offline-first** mobile app (Flutter, Android/iOS) backed by a
FastAPI + PostgreSQL service. Everything a farmer creates is written to the local
SQLite database and queued for sync first; the network is only used for features that
genuinely need it (account sign-in, cloud analysis, live weather, market prices,
assistant, IoT, photo backup, inbox advisories, model downloads).

```
┌──────────────────────────── Flutter app (Android / iOS) ────────────────────────────┐
│  UI (screens/)  ──watches──▶  Riverpod providers (providers.dart)                   │
│                                    │                                                 │
│                                    ▼                                                 │
│  Repositories (data/repositories)  ── single transaction ──▶  Drift / SQLite         │
│    Farm / Reminder / Detection / Weather / Market / Assistant / Notification / IoT   │
│                                    │                    └──▶  SyncQueue (coalesced)  │
│  SyncController ──▶ SyncEngine ──▶ ApiClient ──▶ FastAPI                            │
│    ▲ ConnectivityService (probe + interface watch + 25 s timer)                      │
│    └ LocalChangeApplier (pull/conflict application)                                 │
│  ModelManager + TfliteDiseaseClassifier (downloaded .tflite, on-device inference)    │
│  LocalImageStore (app-private photos, compression)  LocalNotifier + ReminderScheduler│
└──────────────────────────────────────────────────────────────────────────────────────┘
                                      │ HTTPS/JSON (+ WebSocket for IoT)
┌────────────────────────────────────▼─────────────────────────────────────────────────┐
│  FastAPI (backend/app)                                                               │
│   /api/v1/auth  /sync  /weather  /market  /content  /assistant  /models              │
│   /detections  /uploads  /iot (+WS)  /notifications  /admin                          │
│   Services: sync_logic (LWW), plant_model (LiteRT/TFLite), weather (Open-Meteo),      │
│             assistant (OpenAI or cited KB), storage (local or S3), push (optional FCM)│
│   PostgreSQL (asyncpg + SQLAlchemy 2, Alembic migrations)                            │
└──────────────────────────────────────────────────────────────────────────────────────┘
```

## 1. Offline-first data flow

- Every local mutation goes through a repository. The repository writes the entity and
  inserts/coalesces a row in `sync_queue` **inside one Drift transaction**, so a record
  can never exist locally without its pending sync marker (or vice versa).
- Entities use client-generated UUIDs, UTC microsecond timestamps (`createdAt`,
  `updatedAt`), a `syncState` (`pending`, `synced`, `failed`, `conflict`) and optional
  `syncError`. Deletes are soft deletes (`deleted = true`) so tombstones replicate.
- The queue holds `operationId`, `entityType`, `entityId`, `operation` (`upsert` /
  `delete`), `updatedAt`, payload JSON, attempt count, and next-attempt time. Repeated
  edits to the same entity coalesce into one queue row with a fresh `operationId` and
  timestamp.
- `SyncCountsRepository` exposes counts that drive badges: queued changes, pending
  cloud analyses, queued assistant questions, pending photo backups, conflicts, failed
  items.

### Local schema (Drift)

`farms`, `crops`, `activities`, `reminders`, `detections`, `sync_queue`,
`sync_conflicts`, `weather_snapshots`, `market_prices`, `guides`, `disease_references`,
`chat_messages`, `notifications`, `ai_models`, `iot_devices`, `sensor_readings`,
`settings`, plus `sync_meta`. The database is opened with `NativeDatabase` in a
background isolate (`AppDatabase.openDefault()`); tests use `AppDatabase.memory()`.

## 2. Connectivity and badges

`ConnectivityService` is the single source of truth:

1. Interface hint (`connectivity_plus`) — debounced 350 ms.
2. Real HTTP probes — `GET {API_BASE_URL}/health` must return `status == "ok"` **and**
   `service == "agriconnect-api"`, and `https://clients3.google.com/generate_204` must
   return 204. No internet at all → `offline`; internet but API unreachable →
   `backendUnavailable`.
3. Periodic 25-second re-check while running, plus manual `checkNow()` on Sync Now.

`SyncController` derives the badge from connectivity, sync state, error state and
pending counts. Priority: `Syncing` → `Offline`/backend unavailable → `Sync failed`
(failed items or a persisted error) → `Pending (n)` → `Online`. A non-compact
`Sync failed` badge exposes **Retry** (runs `syncNow()`).

`SyncEngine.run` cycle:

1. Flush queued assistant questions (when online).
2. Upload/analyze queued cloud detections and photo backups honouring Low Data Mode
   (`forceUploads` from an explicit user confirmation bypasses deferral).
3. Push queue batches (≤100, dependency order farm → crop → reminder → activity →
   detection).
4. Pull changes page by page using the persisted `SyncChange.seq` cursor.
5. Refresh inbox advisories/read receipts.
6. Reconcile reminder notifications with the OS scheduler.

### Sync results and conflicts

| Server result (`status`) | Client behaviour |
| --- | --- |
| `applied` | Mark entity synced; delete queue row if unchanged. |
| `duplicate` / `already_processed` | Treat as applied (idempotent replay). |
| `conflict` (server record strictly newer) | Save a `sync_conflicts` row, apply the server record locally, drop the queue row. Never overwrite newer data with older data. |
| `rejected` + `retryable` | Increment attempts, keep the queue row, back off 1 m / 5 m / 15 m / 1 h, mark entity `failed` with the error. |
| `rejected` (permanent) | Delete queue row, mark entity `failed`; surfaced in Sync status. |
| Transport/auth failure mid-cycle | Abort with a partial result; unsynced rows stay queued. |

Pull application (`LocalChangeApplier`) is also LWW-safe: a strictly older local
pending edit isn't overwritten by an older server row; a newer/equal pending edit is
saved to `sync_conflicts` before the server copy is applied; unchanged or stale local
rows are handled explicitly. Conflict replay bumps `updated_at` so the re-queued edit
wins on the server.

## 3. Low Data Mode

`LowDataPolicy` centralises the rules:

- Text-first UI; essential records only.
- Photos compressed more aggressively before storage/upload; large uploads deferred on
  mobile data until Wi-Fi or an explicit "send anyway" confirmation.
- No automatic model or large-image downloads; manual confirmations required.
- Assistant sends no `farm_context` and an empty history.
- Fewer/cheaper refresh calls (longer intervals, smaller limits) and cached weather,
  market, guides and disease references remain available offline.

## 4. On-device disease detection

- The TFLite model is **not** bundled in the APK. `ModelManager` downloads it from
  `GET /api/v1/models/plant_disease_model.tflite` (plus manifest with SHA-256, size,
  license), verifies checksum/size, and records it in `ai_models`. Downloads are never
  started automatically in Low Data Mode.
- `TfliteDiseaseClassifier` preprocesses a 224×224 RGB float tensor (`/255`), runs
  inference, and applies the same rules as the server (`prediction_logic.dart` ↔
  `plant_model.py`): confidence ≥ 0.60, top-vs-second margin ≥ 0.15, predicted crop must
  match the selected crop, otherwise an explicit **uncertain** result. Softmax is only
  applied when raw scores do not already sum to ~1.
- Supported crops are the 14 PlantVillage crops shipped with the model (apple,
  blueberry, cherry, corn/maize, grape, orange, peach, bell pepper, potato, raspberry,
  soybean, squash, strawberry, tomato). Rice and pests are **not** supported and the
  app never claims otherwise.
- Saving a detection persists it locally (image path, crop, disease, confidence,
  uncertain flag, source, model version) and enqueues it for sync. Cloud analysis
  (`POST /api/v1/detections/analyze`) is an alternative when the local model is absent
  or the farmer chooses the cloud; pending cloud analyses are queued locally and run
  during sync.

## 5. Backend design

- **Auth**: bcrypt (cost 12) password hashes, short-lived JWT access tokens (30 min,
  HS256) and rotating DB-backed refresh tokens (30 days). Logout revokes the refresh
  token; the access JWT is stateless and simply expires, while the client wipes tokens
  and local data on logout/expiry.
- **Sync**: `/sync/push` processes each operation in its own transaction; a
  `SyncOperation` row keyed by `operation_id` makes retries idempotent. `/sync/pull`
  reads the per-user append-only `sync_changes` log ordered by `seq`.
- **Weather**: Open-Meteo proxy with a 30-minute DB cache keyed by rounded coordinates
  and day count; serves stale cache if the upstream fails. Responses carry the
  attribution `Weather data by Open-Meteo (CC BY 4.0)`.
- **Market prices**: no invented live feed. Operators import verified observations via
  `POST /api/v1/market/prices/import` with `X-Admin-Key`; the app shows the source and
  observation time, and an honest empty state when nothing has been imported.
- **Assistant**: uses OpenAI when `OPENAI_API_KEY` is configured, otherwise returns a
  cited knowledge-base answer (`provider: knowledge_base`). Responses always include
  `disclaimer` and `sources`.
- **IoT**: device API keys (`agri_…`) are shown once and stored only as SHA-256 hashes;
  readings authenticate with `X-Device-Key` and are fan-out in-process to WebSocket
  subscribers of `/api/v1/iot/ws` (first message `{"type":"auth","token": <access JWT>}`).
  Because fan-out is in-process, the Docker image defaults to one worker
  (`WEB_CONCURRENCY=1`).
- **Push**: inbox notifications + admin publish + device-token endpoints are complete.
  FCM delivery is optional and only attempted when `firebase-admin` is installed and
  `FIREBASE_CREDENTIALS_PATH` is set; otherwise advisories arrive through sync.
- **Storage**: local `./uploads` (default) or S3/MinIO when `STORAGE_BACKEND=s3`.

## 6. Security and platform notes

See `docs/SECURITY.md`. Android debug builds allow cleartext to `10.0.2.2`/`localhost`
for local development; release builds require HTTPS. Tokens live in
`flutter_secure_storage` (Keychain/Keystore). Session expiry or sign-out wipes local
data, images and tokens.

## 7. Known limitations / not verified on this machine

- No hardware virtualization is available, so the Android emulator cannot boot here;
  no physical Android device was attached. APK build is the verification path for
  Android compilation.
- iOS build, Swift/Info.plist changes, WorkManager/BGTaskScheduler background execution,
  real TFLite inference, FCM delivery, OpenAI calls and live market feeds have not been
  executed end-to-end. See `docs/TESTING.md` for the exact status.
