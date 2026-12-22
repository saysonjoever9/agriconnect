# AgriConnect AI – Smart Farming Assistant

Offline-first farm notebook, crop disease scanner, AI assistant, and sync client
for Filipino farmers, with a FastAPI + PostgreSQL backend.

- `agriconnect_ai/` — Flutter app (Android/iOS)
- `backend/` — FastAPI API, TFLite disease model, Alembic migrations, operator scripts
- `docs/` — API, architecture, security, and testing notes

## 1. Run the backend

Prerequisites: Python 3.11 (`.venv` already exists in this workspace), PostgreSQL
running locally on port `5432`, and a database matching `DATABASE_URL` in
`backend/.env`. `AUTO_CREATE_TABLES=true` creates tables on startup; for a
managed schema run Alembic instead.

```powershell
cd "C:\Users\Administrator\Documents\Default Project\backend"
.\.venv\Scripts\python.exe -m uvicorn app.main:app --host 0.0.0.0 --port 8000 --reload
```

Verify:

- Health: http://localhost:8000/health → `{"status":"ok","service":"agriconnect-api",...}`
- OpenAPI docs: http://localhost:8000/docs

Notes:

- Bind to `0.0.0.0` so an Android emulator or a phone on the same Wi-Fi can reach it.
- `backend/.env` already points at the local PostgreSQL database `agriconnect` and
  contains development secrets. Replace `JWT_SECRET` and `ADMIN_API_KEY` before any
  deployment and set `ENVIRONMENT=production`.
- The disease model file is `backend/models/plant_disease_model.tflite` (38 classes,
  Apache-2.0). It is **not** bundled into the app; it is downloaded at runtime.
- The Flutter app reads `API_BASE_URL` at build time and defaults to
  `http://10.0.2.2:8000` (the Android emulator alias for the host's localhost).
- To recreate the schema from migrations instead of auto-create:

  ```powershell
  .\.venv\Scripts\alembic.exe upgrade head
  ```

## 2. Run the Flutter app

Prerequisites: Flutter SDK, plus an Android emulator/device (Android Studio with the
Android SDK) or a macOS machine with Xcode for iOS. On this Windows workstation
there is currently **no Android SDK**, so `flutter devices` only lists Windows,
Chrome, and Edge — install Android Studio (SDK + emulator) or plug in an Android
phone with USB debugging before running the mobile app.

```powershell
cd "C:\Users\Administrator\Documents\Default Project\agriconnect_ai"
flutter pub get
flutter emulators                       # list available Android emulators
flutter emulators --launch <emulator>   # start one (or connect a phone via USB)
flutter devices                         # confirm the device is listed
flutter run
```

- **Android emulator:** default `API_BASE_URL=http://10.0.2.2:8000` already points to
  the backend running on this PC. No extra flag is needed.
- **Physical Android phone (same Wi-Fi):** pass your PC's LAN IP. Debug builds allow
  cleartext HTTP; release builds require HTTPS (only `10.0.2.2`/`localhost` are
  permitted cleartext).

  ```powershell
  flutter run --dart-define=API_BASE_URL=http://192.168.1.20:8000
  ```

  Allow port `8000` through Windows Firewall if the phone cannot connect.
- **First use requires internet** to sign in or create an account. After that the
  app works offline; records are stored in SQLite and queued for sync.
- **Build installable artifacts (once the Android SDK is installed):**

  ```powershell
  flutter build apk --release --dart-define=API_BASE_URL=https://your-api.example.org
  ```

- On-device disease detection: open **Scan**, download the PlantVillage model
  (~11.6 MB) over Wi-Fi from the backend, then scan. Supported crops are the 14
  PlantVillage crops listed on the Scan screen (not rice or pest identification).
  Without the model or when offline, cloud classification / the disease reference
  library are used instead.

### Optional backend configuration (`backend/.env`)

| Setting | Effect when unset | Effect when set |
| --- | --- | --- |
| `OPENAI_API_KEY` | Assistant answers from the cited offline knowledge base (`provider: knowledge_base`) | Assistant calls the configured OpenAI-compatible chat model (`provider: openai`) |
| `FIREBASE_CREDENTIALS_PATH` + `firebase-admin` | Inbox advisories come from sync; local notifications only | Server also attempts FCM push to registered device tokens |
| `ADMIN_API_KEY` | Market import / notification publishing disabled | Enables operator endpoints (`X-Admin-Key` header) |
| `STORAGE_BACKEND=s3` + S3_* | Local `./uploads` directory | S3/MinIO object storage |

### Seed optional data

The app ships without fake market prices. To import verified price observations
(the bundled CSV is **sample data only**, not live prices):

```powershell
cd "C:\Users\Administrator\Documents\Default Project\backend"
.\.venv\Scripts\python.exe scripts\import_market_prices.py `
  --csv scripts\sample_market_prices.csv `
  --base-url http://localhost:8000 `
  --admin-key "<ADMIN_API_KEY from .env>"
```

To simulate IoT readings for a device created in the app (synthetic values):

```powershell
.\.venv\Scripts\python.exe scripts\simulate_iot.py --device-key "agri_..." --count 10 --interval 2
```

## 3. Run the automated checks

```powershell
# Backend (from backend/ so relative ./models and ./uploads resolve)
cd "C:\Users\Administrator\Documents\Default Project\backend"
.\.venv\Scripts\python.exe -m pytest -q

# Flutter (from agriconnect_ai/)
cd "C:\Users\Administrator\Documents\Default Project\agriconnect_ai"
flutter analyze
flutter test
```

See `docs/TESTING.md` for the scenario-to-test mapping and what still needs a
real device or build verification.
