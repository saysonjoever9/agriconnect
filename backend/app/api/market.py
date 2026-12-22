from __future__ import annotations

import uuid

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.database import get_db
from app.models import MarketPrice, User
from app.schemas import (
    MarketImportRequest,
    MarketImportResponse,
    MarketPriceIn,
    MarketPriceOut,
)
from app.security import get_current_user, require_admin
from app.timeutils import from_epoch_us, now_epoch_us, to_epoch_us

router = APIRouter(prefix="/market", tags=["market"])

_PRICE_NAMESPACE = uuid.UUID("6f2f0d5e-3c1a-4d0e-9a57-7e1d2f3a4b5c")


def _price_id(item: MarketPriceIn) -> str:
    # One row per crop/variety/region/market/unit, holding the latest observation.
    name = "|".join(
        [
            item.crop.strip().lower(),
            (item.variety or "").strip().lower(),
            item.region.strip().lower(),
            item.market.strip().lower(),
            item.unit.strip().lower(),
        ]
    )
    return str(uuid.uuid5(_PRICE_NAMESPACE, name))


def _to_out(row: MarketPrice) -> MarketPriceOut:
    return MarketPriceOut(
        id=row.id,
        crop=row.crop,
        variety=row.variety,
        region=row.region,
        market=row.market,
        unit=row.unit,
        price_min=row.price_min,
        price_max=row.price_max,
        price_avg=row.price_avg,
        source=row.source,
        source_url=row.source_url,
        observed_at=from_epoch_us(row.observed_at_us),  # type: ignore[arg-type]
        published_at=from_epoch_us(row.published_at_us),  # type: ignore[arg-type]
    )


@router.get("/prices", response_model=list[MarketPriceOut])
async def list_prices(
    region: str | None = Query(default=None, max_length=80),
    crop: str | None = Query(default=None, max_length=80),
    limit: int = Query(default=200, ge=1, le=500),
    _: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[MarketPriceOut]:
    stmt = select(MarketPrice)
    if region:
        stmt = stmt.where(MarketPrice.region.ilike(region.strip()))
    if crop:
        stmt = stmt.where(MarketPrice.crop.ilike(f"%{crop.strip()}%"))
    stmt = stmt.order_by(MarketPrice.observed_at_us.desc(), MarketPrice.crop.asc()).limit(limit)
    rows = (await db.scalars(stmt)).all()
    return [_to_out(row) for row in rows]


@router.post(
    "/prices/import",
    response_model=MarketImportResponse,
    dependencies=[Depends(require_admin)],
)
async def import_prices(
    payload: MarketImportRequest, db: AsyncSession = Depends(get_db)
) -> MarketImportResponse:
    """Upsert market observations from a verified upstream source.

    This is intentionally an operator-only endpoint. The app never invents
    prices; it displays only observations that were ingested here, together
    with their source and observation timestamp.
    """
    inserted = updated = skipped = 0
    now = now_epoch_us()
    for item in payload.prices:
        row_id = _price_id(item)
        observed_us = to_epoch_us(item.observed_at)
        existing = await db.get(MarketPrice, row_id)
        if existing is not None:
            if observed_us <= existing.observed_at_us:
                skipped += 1
                continue
            existing.crop = item.crop.strip()
            existing.variety = item.variety.strip() if item.variety else None
            existing.region = item.region.strip()
            existing.market = item.market.strip()
            existing.unit = item.unit.strip()
            existing.price_min = item.price_min
            existing.price_max = item.price_max
            existing.price_avg = item.price_avg
            existing.source = item.source.strip()
            existing.source_url = item.source_url
            existing.observed_at_us = observed_us
            existing.published_at_us = now
            updated += 1
        else:
            db.add(
                MarketPrice(
                    id=row_id,
                    crop=item.crop.strip(),
                    variety=item.variety.strip() if item.variety else None,
                    region=item.region.strip(),
                    market=item.market.strip(),
                    unit=item.unit.strip(),
                    price_min=item.price_min,
                    price_max=item.price_max,
                    price_avg=item.price_avg,
                    source=item.source.strip(),
                    source_url=item.source_url,
                    observed_at_us=observed_us,
                    published_at_us=now,
                )
            )
            inserted += 1
    await db.commit()
    if inserted + updated + skipped == 0:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail="No prices supplied")
    return MarketImportResponse(inserted=inserted, updated=updated, skipped_older=skipped)
