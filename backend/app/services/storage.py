from __future__ import annotations

import asyncio
import uuid
from functools import lru_cache
from pathlib import Path

from app.config import settings


class StorageError(RuntimeError):
    pass


class Storage:
    """Small storage abstraction: local disk in development, S3/MinIO in production."""

    async def save(self, key: str, data: bytes, content_type: str) -> str:
        raise NotImplementedError

    def url_for(self, key: str) -> str:
        raise NotImplementedError


class LocalStorage(Storage):
    def __init__(self, root: Path) -> None:
        self.root = root.resolve()
        self.root.mkdir(parents=True, exist_ok=True)

    def _path(self, key: str) -> Path:
        # Keys are generated server-side, but resolve() keeps traversal impossible.
        target = (self.root / key).resolve()
        if self.root not in target.parents and target != self.root:
            raise StorageError("Invalid storage key")
        return target

    async def save(self, key: str, data: bytes, content_type: str) -> str:
        path = self._path(key)

        def _write() -> None:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)

        await asyncio.to_thread(_write)
        return self.url_for(key)

    def url_for(self, key: str) -> str:
        return f"{settings.public_base_url.rstrip('/')}/uploads/{key}"


class S3Storage(Storage):
    def __init__(self) -> None:
        import boto3

        if not settings.s3_access_key or not settings.s3_secret_key:
            raise StorageError("S3 credentials are not configured")
        self.bucket = settings.s3_bucket
        self.client = boto3.client(
            "s3",
            endpoint_url=settings.s3_endpoint_url,
            aws_access_key_id=settings.s3_access_key,
            aws_secret_access_key=settings.s3_secret_key,
            region_name=settings.s3_region,
        )

    async def save(self, key: str, data: bytes, content_type: str) -> str:
        def _put() -> None:
            self.client.put_object(
                Bucket=self.bucket,
                Key=key,
                Body=data,
                ContentType=content_type,
                ServerSideEncryption="AES256",
            )

        try:
            await asyncio.to_thread(_put)
        except Exception as exc:  # pragma: no cover - depends on external service
            raise StorageError("Cloud storage upload failed") from exc
        return self.url_for(key)

    def url_for(self, key: str) -> str:
        if settings.s3_endpoint_url:
            return f"{settings.s3_endpoint_url.rstrip('/')}/{self.bucket}/{key}"
        return f"https://{self.bucket}.s3.{settings.s3_region}.amazonaws.com/{key}"


@lru_cache
def get_storage() -> Storage:
    if settings.storage_backend == "s3":
        return S3Storage()
    return LocalStorage(settings.upload_dir)


def new_image_key(user_id: str) -> str:
    return f"detections/{user_id}/{uuid.uuid4()}.jpg"
