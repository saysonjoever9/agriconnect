from __future__ import annotations

from functools import lru_cache
from pathlib import Path
from typing import Literal

from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Runtime configuration loaded from environment variables / .env."""

    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
        case_sensitive=False,
    )

    app_name: str = "AgriConnect AI API"
    environment: Literal["development", "test", "production"] = "development"
    api_v1_prefix: str = "/api/v1"
    database_url: str = "sqlite+aiosqlite:///./agriconnect.db"
    auto_create_tables: bool = True

    jwt_secret: str = "development-only-change-me-please-32chars"
    access_token_minutes: int = 30
    refresh_token_days: int = 30
    jwt_algorithm: str = "HS256"

    cors_origins: list[str] = Field(
        default_factory=lambda: ["http://localhost:3000", "http://localhost:8080"]
    )
    public_base_url: str = "http://localhost:8000"

    upload_dir: Path = Path("./uploads")
    max_upload_bytes: int = 8 * 1024 * 1024
    storage_backend: Literal["local", "s3"] = "local"
    s3_endpoint_url: str | None = None
    s3_bucket: str = "agriconnect"
    s3_access_key: str | None = None
    s3_secret_key: str | None = None
    s3_region: str = "us-east-1"

    model_dir: Path = Path("./models")
    weather_base_url: str = "https://api.open-meteo.com/v1/forecast"
    weather_cache_minutes: int = 30

    openai_api_key: str | None = None
    openai_base_url: str = "https://api.openai.com/v1"
    openai_model: str = "gpt-4o-mini"

    admin_api_key: str | None = None
    firebase_credentials_path: str | None = None

    @field_validator("cors_origins", mode="before")
    @classmethod
    def parse_cors(cls, value: object) -> object:
        if isinstance(value, str):
            raw = value.strip()
            if not raw:
                return []
            if raw.startswith("["):
                return value
            return [item.strip() for item in raw.split(",") if item.strip()]
        return value

    @field_validator("environment")
    @classmethod
    def validate_production_secret(cls, value: str, info):
        if value == "production":
            secret = info.data.get("jwt_secret", "")
            if not secret or secret.startswith("development") or len(secret) < 32:
                raise ValueError("JWT_SECRET must be a strong value in production")
        return value

    @property
    def is_production(self) -> bool:
        return self.environment == "production"


@lru_cache
def get_settings() -> Settings:
    return Settings()


settings = get_settings()
