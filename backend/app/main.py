from __future__ import annotations

import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles

from app import __version__
from app.api import (
    assistant,
    auth,
    content,
    detections,
    iot,
    market,
    models,
    notifications,
    sync,
    uploads,
    weather,
)
from app.config import settings
from app.database import SessionLocal, create_tables, engine
from app.services.seed import seed_content
from app.timeutils import utcnow

logging.basicConfig(
    level=logging.INFO if not settings.is_production else logging.WARNING,
    format="%(asctime)s %(levelname)s %(name)s %(message)s",
)
logger = logging.getLogger("agriconnect")


@asynccontextmanager
async def lifespan(_: FastAPI):
    settings.upload_dir.mkdir(parents=True, exist_ok=True)
    if settings.auto_create_tables:
        await create_tables()
    async with SessionLocal() as db:
        try:
            await seed_content(db)
        except Exception:
            await db.rollback()
            logger.exception("Content seeding failed")
            if settings.is_production:
                raise
    yield
    await engine.dispose()


app = FastAPI(
    title=settings.app_name,
    version=__version__,
    description=(
        "Offline-first sync, weather, crop disease screening, IoT, content, and "
        "advisory services for the AgriConnect AI mobile app."
    ),
    lifespan=lifespan,
    docs_url=None if settings.is_production else "/docs",
    redoc_url=None,
    openapi_url=None if settings.is_production else "/openapi.json",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_credentials=False,
    allow_methods=["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type", "X-Admin-Key", "X-Device-Key"],
)


@app.middleware("http")
async def security_headers(request: Request, call_next):
    response: Response = await call_next(request)
    response.headers.setdefault("X-Content-Type-Options", "nosniff")
    response.headers.setdefault("X-Frame-Options", "DENY")
    response.headers.setdefault("Referrer-Policy", "no-referrer")
    if settings.is_production:
        response.headers.setdefault(
            "Strict-Transport-Security", "max-age=31536000; includeSubDomains"
        )
    return response


@app.get("/health", tags=["system"])
async def health() -> dict:
    return {
        "status": "ok",
        "service": "agriconnect-api",
        "version": __version__,
        "time": utcnow().isoformat().replace("+00:00", "Z"),
    }


@app.head("/health", tags=["system"])
async def health_head() -> Response:
    return Response(status_code=200)


@app.get("/", include_in_schema=False)
async def root() -> JSONResponse:
    return JSONResponse(
        {
            "service": settings.app_name,
            "version": __version__,
            "health": "/health",
            "api": settings.api_v1_prefix,
        }
    )


for router in (
    auth.router,
    sync.router,
    weather.router,
    market.router,
    content.router,
    assistant.router,
    models.router,
    detections.router,
    uploads.router,
    iot.router,
    notifications.router,
    notifications.admin_router,
):
    app.include_router(router, prefix=settings.api_v1_prefix)

# Uploaded images are served only after validation at upload time. Names are
# random UUIDs generated server-side; directory listing is not exposed.
settings.upload_dir.mkdir(parents=True, exist_ok=True)
app.mount("/uploads", StaticFiles(directory=str(settings.upload_dir)), name="uploads")
