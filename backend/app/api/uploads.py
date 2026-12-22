from __future__ import annotations

from fastapi import APIRouter, Depends, File, HTTPException, UploadFile, status

from app.config import settings
from app.models import User
from app.schemas import UploadResponse
from app.security import get_current_user
from app.services.images import InvalidImageError, validate_image_bytes
from app.services.storage import StorageError, get_storage, new_image_key

router = APIRouter(prefix="/uploads", tags=["uploads"])

_MIME_BY_FORMAT = {"JPEG": "image/jpeg", "PNG": "image/png", "WEBP": "image/webp"}


@router.post("/detection-image", response_model=UploadResponse)
async def upload_detection_image(
    image: UploadFile = File(...),
    user: User = Depends(get_current_user),
) -> UploadResponse:
    data = await image.read(settings.max_upload_bytes + 1)
    try:
        _, _, fmt = validate_image_bytes(data, settings.max_upload_bytes)
    except InvalidImageError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc)) from exc

    key = new_image_key(user.id)
    try:
        url = await get_storage().save(key, data, _MIME_BY_FORMAT.get(fmt, "image/jpeg"))
    except StorageError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc
    return UploadResponse(url=url, key=key, bytes=len(data))
