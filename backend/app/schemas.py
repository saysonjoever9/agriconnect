from __future__ import annotations

from datetime import date, datetime, timezone
from typing import Any, Literal
from uuid import UUID

from pydantic import BaseModel, ConfigDict, EmailStr, Field, field_validator, model_validator


def _aware_utc(value: datetime | None) -> datetime | None:
    if value is None:
        return None
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def _uuid_str(value: UUID | str) -> str:
    return str(UUID(str(value)))


# --------------------------------------------------------------------------- Auth


class RegisterRequest(BaseModel):
    email: EmailStr
    password: str = Field(min_length=8, max_length=72)
    full_name: str = Field(min_length=2, max_length=100)
    region: str | None = Field(default=None, max_length=80)


class LoginRequest(BaseModel):
    email: EmailStr
    password: str = Field(min_length=1, max_length=72)


class RefreshRequest(BaseModel):
    refresh_token: str = Field(min_length=20)


class LogoutRequest(BaseModel):
    refresh_token: str = Field(min_length=20)


class UserOut(BaseModel):
    id: str
    email: str
    full_name: str
    region: str | None = None
    created_at: datetime


class TokenPair(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    expires_in: int
    user: UserOut


# --------------------------------------------------------------------------- Sync payloads


class _PayloadBase(BaseModel):
    model_config = ConfigDict(extra="ignore")

    id: UUID
    created_at: datetime
    updated_at: datetime

    @field_validator("created_at", "updated_at")
    @classmethod
    def _utc(cls, value: datetime) -> datetime:
        return _aware_utc(value)  # type: ignore[return-value]

    @property
    def id_str(self) -> str:
        return str(self.id)


class FarmData(_PayloadBase):
    name: str = Field(min_length=1, max_length=120)
    location: str | None = Field(default=None, max_length=255)
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)
    size_hectares: float | None = Field(default=None, ge=0, le=100_000)
    notes: str | None = Field(default=None, max_length=5000)


class CropData(_PayloadBase):
    farm_id: UUID
    name: str = Field(min_length=1, max_length=120)
    variety: str | None = Field(default=None, max_length=120)
    area_hectares: float | None = Field(default=None, ge=0, le=100_000)
    planted_on: date | None = None
    expected_harvest_on: date | None = None
    status: str = Field(default="growing", max_length=32)
    notes: str | None = Field(default=None, max_length=5000)


class ActivityData(_PayloadBase):
    farm_id: UUID
    crop_id: UUID | None = None
    type: str = Field(min_length=1, max_length=40)
    title: str = Field(min_length=1, max_length=160)
    notes: str | None = Field(default=None, max_length=5000)
    performed_at: datetime

    @field_validator("performed_at")
    @classmethod
    def _utc_performed(cls, value: datetime) -> datetime:
        return _aware_utc(value)  # type: ignore[return-value]


class ReminderData(_PayloadBase):
    farm_id: UUID | None = None
    title: str = Field(min_length=1, max_length=160)
    notes: str | None = Field(default=None, max_length=5000)
    due_at: datetime
    completed: bool = False
    completed_at: datetime | None = None

    @field_validator("due_at", "completed_at")
    @classmethod
    def _utc_fields(cls, value: datetime | None) -> datetime | None:
        return _aware_utc(value)


class DetectionData(_PayloadBase):
    farm_id: UUID | None = None
    crop_selected: str | None = Field(default=None, max_length=80)
    crop_predicted: str | None = Field(default=None, max_length=80)
    disease_key: str = Field(min_length=1, max_length=120)
    disease_name: str = Field(min_length=1, max_length=160)
    confidence: float = Field(ge=0, le=1)
    uncertain: bool = False
    source: Literal["on_device", "cloud"]
    model_version: str | None = Field(default=None, max_length=80)
    image_url: str | None = Field(default=None, max_length=500)
    notes: str | None = Field(default=None, max_length=5000)
    captured_at: datetime

    @field_validator("captured_at")
    @classmethod
    def _utc_captured(cls, value: datetime) -> datetime:
        return _aware_utc(value)  # type: ignore[return-value]


PAYLOAD_MODELS: dict[str, type[_PayloadBase]] = {
    "farm": FarmData,
    "crop": CropData,
    "activity": ActivityData,
    "reminder": ReminderData,
    "detection": DetectionData,
}
EntityType = Literal["farm", "crop", "activity", "reminder", "detection"]


class SyncOperationIn(BaseModel):
    operation_id: UUID
    entity_type: EntityType
    entity_id: UUID
    operation: Literal["upsert", "delete"]
    updated_at: datetime
    data: dict[str, Any] | None = None

    @field_validator("updated_at")
    @classmethod
    def _utc_updated(cls, value: datetime) -> datetime:
        return _aware_utc(value)  # type: ignore[return-value]

    @model_validator(mode="after")
    def _validate_data(self) -> SyncOperationIn:
        if self.operation == "upsert" and self.data is None:
            raise ValueError("data is required for upsert operations")
        return self


class SyncPushRequest(BaseModel):
    device_id: str = Field(min_length=4, max_length=120)
    operations: list[SyncOperationIn] = Field(max_length=100)


class SyncResult(BaseModel):
    operation_id: str
    entity_type: str
    entity_id: str
    status: Literal["applied", "conflict", "rejected", "duplicate"]
    server_record: dict[str, Any] | None = None
    error: str | None = None
    retryable: bool = False
    already_processed: bool = False


class SyncPushResponse(BaseModel):
    results: list[SyncResult]
    server_time: datetime


class SyncPullChange(BaseModel):
    entity_type: str
    record: dict[str, Any]


class SyncPullResponse(BaseModel):
    changes: list[SyncPullChange]
    cursor: int
    has_more: bool
    server_time: datetime


# --------------------------------------------------------------------------- Uploads / AI


class UploadResponse(BaseModel):
    url: str
    key: str
    bytes: int


class ModelInfo(BaseModel):
    id: str
    name: str
    version: str
    crops: list[str]
    classes_count: int
    size_bytes: int
    sha256: str
    license: str
    download_url: str
    available: bool


class ModelManifest(BaseModel):
    models: list[ModelInfo]


class AnalyzeResponse(BaseModel):
    crop_selected: str | None
    crop_predicted: str
    disease_key: str
    disease_name: str
    confidence: float
    uncertain: bool
    uncertain_reason: str | None = None
    top3: list[dict[str, Any]]
    model_version: str
    source: str = "cloud"


# --------------------------------------------------------------------------- IoT


class IoTDeviceCreate(BaseModel):
    farm_id: UUID
    name: str = Field(min_length=1, max_length=120)


class IoTDeviceOut(BaseModel):
    id: str
    farm_id: str
    name: str
    api_key: str | None = None
    last_seen_at: datetime | None = None
    created_at: datetime


class IoTReadingIn(BaseModel):
    temperature_c: float | None = Field(default=None, ge=-40, le=85)
    humidity_pct: float | None = Field(default=None, ge=0, le=100)
    soil_moisture_pct: float | None = Field(default=None, ge=0, le=100)
    light_lux: float | None = Field(default=None, ge=0, le=200_000)
    recorded_at: datetime | None = None

    @field_validator("recorded_at")
    @classmethod
    def _utc_recorded(cls, value: datetime | None) -> datetime | None:
        return _aware_utc(value)

    @model_validator(mode="after")
    def _at_least_one(self) -> IoTReadingIn:
        if all(
            v is None
            for v in (
                self.temperature_c,
                self.humidity_pct,
                self.soil_moisture_pct,
                self.light_lux,
            )
        ):
            raise ValueError("At least one sensor value is required")
        return self


class IoTReadingOut(BaseModel):
    id: int
    device_id: str
    device_name: str | None = None
    farm_id: str
    temperature_c: float | None
    humidity_pct: float | None
    soil_moisture_pct: float | None
    light_lux: float | None
    recorded_at: datetime
    received_at: datetime


# --------------------------------------------------------------------------- Market


class MarketPriceIn(BaseModel):
    crop: str = Field(min_length=1, max_length=80)
    variety: str | None = Field(default=None, max_length=80)
    region: str = Field(min_length=1, max_length=80)
    market: str = Field(min_length=1, max_length=160)
    unit: str = Field(default="kg", max_length=40)
    price_min: float = Field(ge=0)
    price_max: float = Field(ge=0)
    price_avg: float = Field(ge=0)
    source: str = Field(min_length=1, max_length=160)
    source_url: str | None = Field(default=None, max_length=500)
    observed_at: datetime

    @field_validator("observed_at")
    @classmethod
    def _utc_observed(cls, value: datetime) -> datetime:
        return _aware_utc(value)  # type: ignore[return-value]

    @model_validator(mode="after")
    def _price_order(self) -> MarketPriceIn:
        if self.price_min > self.price_max:
            raise ValueError("price_min must not exceed price_max")
        if not (self.price_min <= self.price_avg <= self.price_max):
            raise ValueError("price_avg must be between price_min and price_max")
        return self


class MarketPriceOut(BaseModel):
    id: str
    crop: str
    variety: str | None
    region: str
    market: str
    unit: str
    price_min: float
    price_max: float
    price_avg: float
    source: str
    source_url: str | None
    observed_at: datetime
    published_at: datetime


class MarketImportRequest(BaseModel):
    prices: list[MarketPriceIn] = Field(min_length=1, max_length=5000)


class MarketImportResponse(BaseModel):
    inserted: int
    updated: int
    skipped_older: int


# --------------------------------------------------------------------------- Notifications / assistant


class NotificationCreate(BaseModel):
    user_id: UUID | None = None
    user_email: EmailStr | None = None
    title: str = Field(min_length=1, max_length=160)
    body: str = Field(min_length=1, max_length=2000)
    category: str = Field(default="general", max_length=40)
    data: dict[str, Any] | None = None

    @model_validator(mode="after")
    def _target(self) -> NotificationCreate:
        if (self.user_id is None) == (self.user_email is None):
            raise ValueError("Provide exactly one of user_id or user_email")
        return self


class NotificationOut(BaseModel):
    id: str
    title: str
    body: str
    category: str
    read: bool
    data: dict[str, Any] | None
    created_at: datetime


class DeviceTokenIn(BaseModel):
    token: str = Field(min_length=20, max_length=400)
    platform: Literal["android", "ios"]


class ChatMessage(BaseModel):
    role: Literal["user", "assistant"]
    content: str = Field(min_length=1, max_length=6000)


class ChatRequest(BaseModel):
    message: str = Field(min_length=2, max_length=2000)
    farm_context: str | None = Field(default=None, max_length=1000)
    history: list[ChatMessage] = Field(default_factory=list, max_length=10)


class ChatSource(BaseModel):
    title: str
    kind: Literal["guide", "disease"]


class ChatResponse(BaseModel):
    answer: str
    provider: Literal["openai", "knowledge_base"]
    sources: list[ChatSource]
    disclaimer: str
    model: str | None = None
