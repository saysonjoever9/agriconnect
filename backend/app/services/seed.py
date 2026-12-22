from __future__ import annotations

import json
from pathlib import Path

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import DiseaseReference, Guide
from app.timeutils import now_epoch_us

CONTENT_DIR = Path(__file__).resolve().parent.parent / "content"


def load_content(filename: str) -> list[dict]:
    path = CONTENT_DIR / filename
    with path.open("r", encoding="utf-8") as handle:
        return json.load(handle)


async def seed_content(db: AsyncSession) -> None:
    """Idempotently upsert bundled guides and disease references."""
    now = now_epoch_us()
    guides = load_content("guides.json")
    for item in guides:
        row = await db.get(Guide, item["id"])
        if row is None:
            db.add(
                Guide(
                    id=item["id"],
                    title=item["title"],
                    category=item["category"],
                    summary=item["summary"],
                    content_md=item["content_md"],
                    read_minutes=int(item.get("read_minutes", 4)),
                    version=int(item.get("version", 1)),
                    updated_at_us=now,
                )
            )
        elif (
            row.title != item["title"]
            or row.summary != item["summary"]
            or row.content_md != item["content_md"]
            or row.category != item["category"]
            or row.version != int(item.get("version", 1))
        ):
            row.title = item["title"]
            row.category = item["category"]
            row.summary = item["summary"]
            row.content_md = item["content_md"]
            row.read_minutes = int(item.get("read_minutes", 4))
            row.version = int(item.get("version", 1))
            row.updated_at_us = now

    diseases = load_content("diseases.json")
    for item in diseases:
        row = await db.get(DiseaseReference, item["key"])
        if row is None:
            db.add(
                DiseaseReference(
                    key=item["key"],
                    crop=item["crop"],
                    disease_name=item["disease_name"],
                    healthy=bool(item.get("healthy", False)),
                    summary=item["summary"],
                    symptoms=item["symptoms"],
                    management=item["management"],
                    prevention=item["prevention"],
                    updated_at_us=now,
                )
            )
        elif (
            row.summary != item["summary"]
            or row.symptoms != item["symptoms"]
            or row.management != item["management"]
            or row.prevention != item["prevention"]
            or row.disease_name != item["disease_name"]
        ):
            row.crop = item["crop"]
            row.disease_name = item["disease_name"]
            row.healthy = bool(item.get("healthy", False))
            row.summary = item["summary"]
            row.symptoms = item["symptoms"]
            row.management = item["management"]
            row.prevention = item["prevention"]
            row.updated_at_us = now
    await db.commit()


async def content_counts(db: AsyncSession) -> tuple[int, int]:
    guides = len((await db.scalars(select(Guide.id))).all())
    diseases = len((await db.scalars(select(DiseaseReference.key))).all())
    return guides, diseases
