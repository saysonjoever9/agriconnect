from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Request, status
from fastapi.responses import FileResponse

from app.models import User
from app.schemas import ModelInfo, ModelManifest
from app.security import get_current_user
from app.services import plant_model as pm

router = APIRouter(prefix="/models", tags=["models"])


@router.get("/manifest", response_model=ModelManifest)
async def manifest(
    request: Request, _: User = Depends(get_current_user)
) -> ModelManifest:
    base_url = str(request.base_url)
    info = pm.model_info(base_url)
    return ModelManifest(models=[ModelInfo.model_validate(info)])


@router.get("/{model_id}/file")
async def download_model(
    model_id: str, _: User = Depends(get_current_user)
) -> FileResponse:
    if model_id != pm.MODEL_ID:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Model not found")
    if not pm.model_is_verified():
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="The model file is not available on this server",
        )
    return FileResponse(
        path=pm.model_path(),
        media_type="application/octet-stream",
        filename=pm.MODEL_FILENAME,
        headers={
            "X-Model-SHA256": pm.EXPECTED_SHA256,
            "X-Model-Version": pm.MODEL_VERSION,
            "Cache-Control": "private, max-age=86400",
        },
    )
