from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.database import get_db
from app.models import DiseaseReference, Guide, User
from app.security import get_current_user
from app.services.sync_logic import iso_us

router = APIRouter(prefix="/content", tags=["content"])


@router.get("/guides")
async def list_guides(
    _: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)
) -> list[dict]:
    rows = (await db.scalars(select(Guide).order_by(Guide.category, Guide.title))).all()
    return [
        {
            "id": row.id,
            "title": row.title,
            "category": row.category,
            "summary": row.summary,
            "read_minutes": row.read_minutes,
            "version": row.version,
            "updated_at": iso_us(row.updated_at_us),
        }
        for row in rows
    ]


@router.get("/guides/{guide_id}")
async def get_guide(
    guide_id: str,
    _: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> dict:
    row = await db.get(Guide, guide_id)
    if row is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Guide not found")
    return {
        "id": row.id,
        "title": row.title,
        "category": row.category,
        "summary": row.summary,
        "content_md": row.content_md,
        "read_minutes": row.read_minutes,
        "version": row.version,
        "updated_at": iso_us(row.updated_at_us),
    }


@router.get("/diseases")
async def list_diseases(
    _: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)
) -> list[dict]:
    rows = (
        await db.scalars(select(DiseaseReference).order_by(DiseaseReference.crop, DiseaseReference.disease_name))
    ).all()
    return [
        {
            "key": row.key,
            "crop": row.crop,
            "disease_name": row.disease_name,
            "healthy": row.healthy,
            "summary": row.summary,
            "symptoms": row.symptoms,
            "management": row.management,
            "prevention": row.prevention,
            "updated_at": iso_us(row.updated_at_us),
        }
        for row in rows
    ]
