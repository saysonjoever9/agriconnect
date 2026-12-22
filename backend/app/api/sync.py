from __future__ import annotations

import logging

from fastapi import APIRouter, Depends, Query
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.database import get_db
from app.models import SyncChange, User
from app.schemas import (
    SyncPullChange,
    SyncPullResponse,
    SyncPushRequest,
    SyncPushResponse,
    SyncResult,
)
from app.security import get_current_user
from app.services.sync_logic import (
    ENTITY_MODELS,
    SyncOpError,
    process_operation,
    serialize_entity,
)
from app.timeutils import utcnow

logger = logging.getLogger(__name__)
router = APIRouter(prefix="/sync", tags=["sync"])


@router.post("/push", response_model=SyncPushResponse)
async def push(
    payload: SyncPushRequest,
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SyncPushResponse:
    user_id = user.id
    results: list[SyncResult] = []
    for op in payload.operations:
        try:
            result = await process_operation(db, user_id, op)
            await db.commit()
        except SyncOpError as exc:
            await db.rollback()
            result = SyncResult(
                operation_id=str(op.operation_id),
                entity_type=op.entity_type,
                entity_id=str(op.entity_id),
                status="rejected",
                error=exc.message,
                retryable=exc.retryable,
            )
        except Exception:  # noqa: BLE001 - one bad operation must not fail the batch
            await db.rollback()
            logger.exception("Unhandled sync operation failure for %s", op.operation_id)
            result = SyncResult(
                operation_id=str(op.operation_id),
                entity_type=op.entity_type,
                entity_id=str(op.entity_id),
                status="rejected",
                error="Temporary server error while processing this record",
                retryable=True,
            )
        results.append(result)
    return SyncPushResponse(results=results, server_time=utcnow())


@router.get("/pull", response_model=SyncPullResponse)
async def pull(
    cursor: int = Query(default=0, ge=0),
    limit: int = Query(default=200, ge=1, le=500),
    user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SyncPullResponse:
    rows = (
        await db.scalars(
            select(SyncChange)
            .where(SyncChange.user_id == user.id, SyncChange.seq > cursor)
            .order_by(SyncChange.seq.asc())
            .limit(limit)
        )
    ).all()
    if not rows:
        return SyncPullResponse(changes=[], cursor=cursor, has_more=False, server_time=utcnow())

    seen: set[tuple[str, str]] = set()
    changes: list[SyncPullChange] = []
    for change in rows:
        key = (change.entity_type, change.entity_id)
        if key in seen:
            continue
        seen.add(key)
        model = ENTITY_MODELS.get(change.entity_type)
        if model is None:
            continue
        row = await db.get(model, change.entity_id)
        if row is None or row.user_id != user.id:
            continue
        changes.append(
            SyncPullChange(
                entity_type=change.entity_type,
                record=serialize_entity(change.entity_type, row),
            )
        )
    return SyncPullResponse(
        changes=changes,
        cursor=rows[-1].seq,
        has_more=len(rows) == limit,
        server_time=utcnow(),
    )
