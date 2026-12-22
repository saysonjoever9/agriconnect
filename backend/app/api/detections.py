from __future__ import annotations

from fastapi import APIRouter, Depends, File, Form, HTTPException, UploadFile, status
from starlette.concurrency import run_in_threadpool

from app.config import settings
from app.models import User
from app.schemas import AnalyzeResponse
from app.security import get_current_user
from app.services import plant_model as pm
from app.services.images import InvalidImageError, validate_image_bytes

router = APIRouter(prefix="/detections", tags=["disease-detection"])


@router.post("/analyze", response_model=AnalyzeResponse)
async def analyze_image(
    image: UploadFile = File(...),
    crop: str = Form(..., description="Crop selected by the farmer; must be supported by the model"),
    _: User = Depends(get_current_user),
) -> AnalyzeResponse:
    """Run the supported TFLite classifier in the cloud.

    The endpoint is stateless: it returns a prediction and does not create a
    record. The mobile app stores the result locally and syncs it through the
    normal idempotent sync queue, so a retried request cannot create duplicates.
    """
    data = await image.read(settings.max_upload_bytes + 1)
    try:
        validate_image_bytes(data, settings.max_upload_bytes)
    except InvalidImageError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc)) from exc
    try:
        result = await run_in_threadpool(pm.plant_model.predict, data, crop)
    except pm.InvalidCropError as exc:
        raise HTTPException(status_code=status.HTTP_422_UNPROCESSABLE_ENTITY, detail=str(exc)) from exc
    except pm.ModelUnavailableError as exc:
        raise HTTPException(status_code=status.HTTP_503_SERVICE_UNAVAILABLE, detail=str(exc)) from exc
    result.pop("thresholds", None)
    return AnalyzeResponse.model_validate(result)
