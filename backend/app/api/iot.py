from __future__ import annotations

import asyncio
import hashlib
import hmac
import secrets
import uuid
from datetime import datetime, timedelta, timezone

from fastapi import (
    APIRouter,
    Depends,
    Header,
    HTTPException,
    Query,
    WebSocket,
    WebSocketDisconnect,
    status,
)
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.database import SessionLocal, get_db
from app.models import Farm, IoTDevice, SensorReading, User
from app.schemas import IoTDeviceCreate, IoTDeviceOut, IoTReadingIn, IoTReadingOut
from app.security import get_user_from_access_token, get_current_user
from app.services.iot_manager import iot_manager
from app.services.sync_logic import iso_us
from app.timeutils import from_epoch_us, now_epoch_us, to_epoch_us

router = APIRouter(prefix="/iot", tags=["iot"])

MAX_CLOCK_SKEW_FUTURE = timedelta(minutes=5)
MAX_READING_AGE = timedelta(days=7)


def _hash_key(api_key: str) -> str:
    return hashlib.sha256(api_key.encode("utf-8")).hexdigest()


def _device_out(row: IoTDevice, api_key: str | None = None) -> IoTDeviceOut:
    return IoTDeviceOut(
        id=row.id,
        farm_id=row.farm_id,
        name=row.name,
        api_key=api_key,
        last_seen_at=from_epoch_us(row.last_seen_at_us),
        created_at=from_epoch_us(row.created_at_us),  # type: ignore[arg-type]
    )


def _reading_out(row: SensorReading, device_name: str | None = None) -> IoTReadingOut:
    return IoTReadingOut(
        id=row.id,
        device_id=row.device_id,
        device_name=device_name,
        farm_id=row.farm_id,
        temperature_c=row.temperature_c,
        humidity_pct=row.humidity_pct,
        soil_moisture_pct=row.soil_moisture_pct,
        light_lux=row.light_lux,
        recorded_at=from_epoch_us(row.recorded_at_us),  # type: ignore[arg-type]
        received_at=from_epoch_us(row.received_at_us),  # type: ignore[arg-type]
    )


@router.post("/devices", response_model=IoTDeviceOut, status_code=status.HTTP_201_CREATED)
async def create_device(
    payload: IoTDeviceCreate,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> IoTDeviceOut:
    farm = await db.get(Farm, str(payload.farm_id))
    if farm is None or farm.user_id != user.id or farm.deleted:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Farm not found")
    prefix = secrets.token_hex(4)
    api_key = f"agri_{prefix}_{secrets.token_urlsafe(24)}"
    row = IoTDevice(
        id=str(uuid.uuid4()),
        user_id=user.id,
        farm_id=farm.id,
        name=payload.name.strip(),
        api_key_prefix=prefix,
        api_key_hash=_hash_key(api_key),
        created_at_us=now_epoch_us(),
    )
    db.add(row)
    await db.commit()
    return _device_out(row, api_key=api_key)


@router.get("/devices", response_model=list[IoTDeviceOut])
async def list_devices(
    farm_id: str | None = Query(default=None),
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[IoTDeviceOut]:
    stmt = select(IoTDevice).where(IoTDevice.user_id == user.id)
    if farm_id:
        stmt = stmt.where(IoTDevice.farm_id == farm_id)
    rows = (await db.scalars(stmt.order_by(IoTDevice.created_at_us.desc()))).all()
    return [_device_out(row) for row in rows]


@router.post("/readings", response_model=IoTReadingOut, status_code=status.HTTP_201_CREATED)
async def ingest_reading(
    payload: IoTReadingIn,
    x_device_key: str | None = Header(default=None, alias="X-Device-Key"),
    db: AsyncSession = Depends(get_db),
) -> IoTReadingOut:
    if not x_device_key or not x_device_key.startswith("agri_") or x_device_key.count("_") < 2:
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid device key")
    prefix = x_device_key.split("_", 2)[1]
    device = await db.scalar(select(IoTDevice).where(IoTDevice.api_key_prefix == prefix))
    if device is None or not hmac.compare_digest(device.api_key_hash, _hash_key(x_device_key)):
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid device key")

    now = datetime.now(timezone.utc)
    recorded = payload.recorded_at or now
    if recorded.tzinfo is None:
        recorded = recorded.replace(tzinfo=timezone.utc)
    if recorded > now + MAX_CLOCK_SKEW_FUTURE:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="recorded_at cannot be in the future",
        )
    if recorded < now - MAX_READING_AGE:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="recorded_at is too old",
        )
    now_us = now_epoch_us()
    row = SensorReading(
        device_id=device.id,
        user_id=device.user_id,
        farm_id=device.farm_id,
        temperature_c=payload.temperature_c,
        humidity_pct=payload.humidity_pct,
        soil_moisture_pct=payload.soil_moisture_pct,
        light_lux=payload.light_lux,
        recorded_at_us=to_epoch_us(recorded),
        received_at_us=now_us,
    )
    db.add(row)
    device.last_seen_at_us = now_us
    await db.commit()
    await db.refresh(row)
    out = _reading_out(row, device.name)
    message = {
        "type": "reading",
        "reading": {
            "id": out.id,
            "device_id": out.device_id,
            "device_name": out.device_name,
            "farm_id": out.farm_id,
            "temperature_c": out.temperature_c,
            "humidity_pct": out.humidity_pct,
            "soil_moisture_pct": out.soil_moisture_pct,
            "light_lux": out.light_lux,
            "recorded_at": iso_us(row.recorded_at_us),
            "received_at": iso_us(row.received_at_us),
        },
    }
    await iot_manager.broadcast(device.user_id, message)
    return out


@router.get("/readings", response_model=list[IoTReadingOut])
async def get_readings(
    farm_id: str | None = Query(default=None),
    device_id: str | None = Query(default=None),
    since: datetime | None = Query(default=None),
    limit: int = Query(default=100, ge=1, le=500),
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[IoTReadingOut]:
    stmt = select(SensorReading).where(SensorReading.user_id == user.id)
    if farm_id:
        stmt = stmt.where(SensorReading.farm_id == farm_id)
    if device_id:
        stmt = stmt.where(SensorReading.device_id == device_id)
    if since is not None:
        if since.tzinfo is None:
            since = since.replace(tzinfo=timezone.utc)
        stmt = stmt.where(SensorReading.recorded_at_us > to_epoch_us(since))
    stmt = stmt.order_by(SensorReading.recorded_at_us.desc(), SensorReading.id.desc()).limit(limit)
    rows = list((await db.scalars(stmt)).all())
    rows.reverse()
    device_ids = {row.device_id for row in rows}
    names: dict[str, str] = {}
    if device_ids:
        devices = (
            await db.scalars(select(IoTDevice).where(IoTDevice.id.in_(device_ids)))
        ).all()
        names = {d.id: d.name for d in devices}
    return [_reading_out(row, names.get(row.device_id)) for row in rows]


@router.websocket("/ws")
async def iot_websocket(websocket: WebSocket) -> None:
    """Authenticated real-time feed.

    The client connects and sends {"type":"auth","token":"<access token>"} as
    its first message. Tokens are not placed in URLs, so they do not leak into
    proxy access logs.
    """
    await websocket.accept()
    user_id: str | None = None
    try:
        first = await asyncio.wait_for(websocket.receive_json(), timeout=10.0)
        if not isinstance(first, dict) or first.get("type") != "auth":
            await websocket.close(code=4401)
            return
        token = str(first.get("token") or "")
        async with SessionLocal() as db:
            user = await get_user_from_access_token(db, token)
            if user is None:
                await websocket.close(code=4401)
                return
            user_id = user.id
        await iot_manager.connect(user_id, websocket)
        await websocket.send_json({"type": "connected"})
        while True:
            message = await websocket.receive_json()
            if isinstance(message, dict) and message.get("type") == "ping":
                await websocket.send_json({"type": "pong"})
    except (WebSocketDisconnect, asyncio.TimeoutError, RuntimeError, ValueError):
        pass
    finally:
        if user_id:
            await iot_manager.disconnect(user_id, websocket)
        try:
            await websocket.close()
        except RuntimeError:
            pass
