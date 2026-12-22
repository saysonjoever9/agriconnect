from __future__ import annotations

import uuid
from datetime import datetime, timezone

from fastapi import APIRouter, Depends, HTTPException, Query, Response, status
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession
from starlette.concurrency import run_in_threadpool

from app.database import get_db
from app.models import DeviceToken, Notification, User
from app.schemas import DeviceTokenIn, NotificationCreate, NotificationOut
from app.security import get_current_user, require_admin
from app.services.push import send_push
from app.timeutils import from_epoch_us, now_epoch_us, to_epoch_us

router = APIRouter(prefix="/notifications", tags=["notifications"])
admin_router = APIRouter(prefix="/admin", tags=["admin"])


def _notification_out(row: Notification) -> NotificationOut:
    return NotificationOut(
        id=row.id,
        title=row.title,
        body=row.body,
        category=row.category,
        read=row.read,
        data=row.data,
        created_at=from_epoch_us(row.created_at_us),  # type: ignore[arg-type]
    )


@router.get("", response_model=list[NotificationOut])
async def list_notifications(
    since: datetime | None = Query(default=None),
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[NotificationOut]:
    stmt = select(Notification).where(Notification.user_id == user.id)
    if since is not None:
        if since.tzinfo is None:
            since = since.replace(tzinfo=timezone.utc)
        stmt = stmt.where(Notification.created_at_us > to_epoch_us(since))
        stmt = stmt.order_by(Notification.created_at_us.asc()).limit(200)
    else:
        stmt = stmt.order_by(Notification.created_at_us.desc()).limit(50)
    rows = list((await db.scalars(stmt)).all())
    if since is None:
        rows.reverse()
    return [_notification_out(row) for row in rows]


@router.post("/{notification_id}/read", response_model=NotificationOut)
async def mark_read(
    notification_id: str,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> NotificationOut:
    row = await db.get(Notification, notification_id)
    if row is None or row.user_id != user.id:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Notification not found")
    row.read = True
    await db.commit()
    return _notification_out(row)


@router.post("/read-all", status_code=status.HTTP_204_NO_CONTENT)
async def mark_all_read(
    user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)
) -> Response:
    await db.execute(
        update(Notification).where(Notification.user_id == user.id).values(read=True)
    )
    await db.commit()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.post("/device-tokens", status_code=status.HTTP_204_NO_CONTENT)
async def register_device_token(
    payload: DeviceTokenIn,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> Response:
    row = await db.get(DeviceToken, payload.token)
    now = now_epoch_us()
    if row is None:
        db.add(
            DeviceToken(
                token=payload.token,
                user_id=user.id,
                platform=payload.platform,
                created_at_us=now,
            )
        )
    else:
        row.user_id = user.id
        row.platform = payload.platform
    await db.commit()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@router.delete("/device-tokens", status_code=status.HTTP_204_NO_CONTENT)
async def remove_device_token(
    token: str = Query(min_length=20),
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> Response:
    row = await db.get(DeviceToken, token)
    if row is not None and row.user_id == user.id:
        await db.delete(row)
        await db.commit()
    return Response(status_code=status.HTTP_204_NO_CONTENT)


@admin_router.post(
    "/notifications",
    response_model=NotificationOut,
    dependencies=[Depends(require_admin)],
)
async def publish_notification(
    payload: NotificationCreate, db: AsyncSession = Depends(get_db)
) -> NotificationOut:
    target: User | None
    if payload.user_id:
        target = await db.get(User, str(payload.user_id))
    else:
        target = await db.scalar(
            select(User).where(User.email == str(payload.user_email).lower())
        )
    if target is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="User not found")
    row = Notification(
        id=str(uuid.uuid4()),
        user_id=target.id,
        title=payload.title.strip(),
        body=payload.body.strip(),
        category=payload.category.strip(),
        read=False,
        data=payload.data,
        created_at_us=now_epoch_us(),
    )
    db.add(row)
    await db.commit()
    tokens = list(
        (await db.scalars(select(DeviceToken.token).where(DeviceToken.user_id == target.id))).all()
    )
    if tokens:
        await run_in_threadpool(send_push, tokens, row.title, row.body, payload.data)
    return _notification_out(row)
