from __future__ import annotations

import secrets
import uuid
from datetime import datetime, timedelta

import bcrypt
import jwt
from fastapi import Depends, Header, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import settings
from app.database import get_db
from app.models import RefreshToken, User
from app.schemas import TokenPair, UserOut
from app.timeutils import from_epoch_us, now_epoch_us, to_epoch_us, utcnow

bearer_scheme = HTTPBearer(auto_error=False)


class AuthError(HTTPException):
    def __init__(self, detail: str = "Could not validate credentials") -> None:
        super().__init__(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=detail,
            headers={"WWW-Authenticate": "Bearer"},
        )


def hash_password(password: str) -> str:
    if len(password.encode("utf-8")) > 72:
        raise ValueError("Password must be 72 bytes or fewer")
    return bcrypt.hashpw(password.encode("utf-8"), bcrypt.gensalt(rounds=12)).decode("utf-8")


def verify_password(password: str, password_hash: str) -> bool:
    try:
        return bcrypt.checkpw(password.encode("utf-8"), password_hash.encode("utf-8"))
    except ValueError:
        return False


def _encode_token(
    user_id: str,
    token_type: str,
    expires_delta: timedelta,
    jti: str | None = None,
) -> tuple[str, str, datetime]:
    now = utcnow()
    expires_at = now + expires_delta
    token_jti = jti or str(uuid.uuid4())
    payload = {
        "sub": user_id,
        "type": token_type,
        "jti": token_jti,
        "iat": int(now.timestamp()),
        "exp": int(expires_at.timestamp()),
    }
    token = jwt.encode(payload, settings.jwt_secret, algorithm=settings.jwt_algorithm)
    return token, token_jti, expires_at


def decode_token(token: str, expected_type: str) -> dict:
    try:
        payload = jwt.decode(
            token, settings.jwt_secret, algorithms=[settings.jwt_algorithm]
        )
    except jwt.ExpiredSignatureError as exc:
        raise AuthError("Token has expired") from exc
    except jwt.PyJWTError as exc:
        raise AuthError() from exc
    if payload.get("type") != expected_type or not payload.get("sub"):
        raise AuthError()
    return payload


def create_access_token(user_id: str) -> tuple[str, int]:
    token, _, _ = _encode_token(
        user_id, "access", timedelta(minutes=settings.access_token_minutes)
    )
    return token, settings.access_token_minutes * 60


async def issue_refresh_token(db: AsyncSession, user_id: str) -> str:
    expires_delta = timedelta(days=settings.refresh_token_days)
    token, jti, expires_at = _encode_token(user_id, "refresh", expires_delta)
    db.add(
        RefreshToken(
            jti=jti,
            user_id=user_id,
            expires_at_us=to_epoch_us(expires_at),
            revoked=False,
            created_at_us=now_epoch_us(),
        )
    )
    return token


def user_to_out(user: User) -> UserOut:
    return UserOut(
        id=user.id,
        email=user.email,
        full_name=user.full_name,
        region=user.region,
        created_at=from_epoch_us(user.created_at_us),  # type: ignore[arg-type]
    )


async def issue_token_pair(db: AsyncSession, user: User) -> TokenPair:
    access, expires_in = create_access_token(user.id)
    refresh = await issue_refresh_token(db, user.id)
    return TokenPair(
        access_token=access,
        refresh_token=refresh,
        expires_in=expires_in,
        user=user_to_out(user),
    )


async def get_current_user(
    credentials: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
    db: AsyncSession = Depends(get_db),
) -> User:
    if credentials is None or credentials.scheme.lower() != "bearer":
        raise AuthError("Authentication required")
    payload = decode_token(credentials.credentials, "access")
    user = await db.get(User, payload["sub"])
    if user is None:
        raise AuthError()
    return user


async def require_admin(
    x_admin_key: str | None = Header(default=None, alias="X-Admin-Key"),
) -> None:
    if not settings.admin_api_key:
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Administrative API is not configured",
        )
    if not x_admin_key or not secrets.compare_digest(x_admin_key, settings.admin_api_key):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid administrative API key",
        )


async def get_user_from_access_token(db: AsyncSession, token: str) -> User | None:
    try:
        payload = decode_token(token, "access")
    except AuthError:
        return None
    return await db.get(User, payload["sub"])


async def revoke_refresh_token(db: AsyncSession, token: str) -> None:
    try:
        payload = decode_token(token, "refresh")
    except AuthError:
        return
    row = await db.get(RefreshToken, payload.get("jti", ""))
    if row is not None:
        row.revoked = True


async def rotate_refresh_token(db: AsyncSession, token: str) -> tuple[User, TokenPair]:
    payload = decode_token(token, "refresh")
    row = await db.get(RefreshToken, payload.get("jti", ""))
    if row is None or row.revoked or row.user_id != payload["sub"]:
        raise AuthError("Refresh token is invalid or has been revoked")
    if row.expires_at_us <= now_epoch_us():
        row.revoked = True
        raise AuthError("Refresh token has expired")
    user = await db.get(User, payload["sub"])
    if user is None:
        raise AuthError()
    row.revoked = True
    pair = await issue_token_pair(db, user)
    return user, pair


__all__ = [
    "AuthError",
    "create_access_token",
    "decode_token",
    "get_current_user",
    "get_user_from_access_token",
    "hash_password",
    "issue_token_pair",
    "require_admin",
    "revoke_refresh_token",
    "rotate_refresh_token",
    "user_to_out",
    "verify_password",
]
