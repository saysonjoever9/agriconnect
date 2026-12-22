"""Server-side implementation of the idempotent sync protocol.

Conflict policy is last-writer-wins with an explicit tie-break in favour of the
server. A client update whose ``updated_at`` is older than the stored row is
never applied; the server returns its newer record so the client can preserve
the local edit as a conflict copy and merge safely.
"""

from __future__ import annotations

from typing import Any

from pydantic import ValidationError
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import (
    Crop,
    Detection,
    Farm,
    FarmActivity,
    Reminder,
    SyncChange,
    SyncOperation,
)
from app.schemas import PAYLOAD_MODELS, SyncOperationIn, SyncResult
from app.timeutils import from_epoch_us, now_epoch_us, to_epoch_us

ENTITY_MODELS: dict[str, type] = {
    "farm": Farm,
    "crop": Crop,
    "activity": FarmActivity,
    "reminder": Reminder,
    "detection": Detection,
}


class SyncOpError(Exception):
    def __init__(self, message: str, *, retryable: bool = False) -> None:
        super().__init__(message)
        self.message = message
        self.retryable = retryable


def iso_us(value_us: int | None) -> str | None:
    if value_us is None:
        return None
    dt = from_epoch_us(value_us)
    return dt.isoformat().replace("+00:00", "Z") if dt else None


def serialize_entity(entity_type: str, row: Any) -> dict[str, Any]:
    if entity_type == "farm":
        return {
            "id": row.id,
            "name": row.name,
            "location": row.location,
            "latitude": row.latitude,
            "longitude": row.longitude,
            "size_hectares": row.size_hectares,
            "notes": row.notes,
            "created_at": iso_us(row.created_at_us),
            "updated_at": iso_us(row.updated_at_us),
            "deleted": row.deleted,
        }
    if entity_type == "crop":
        return {
            "id": row.id,
            "farm_id": row.farm_id,
            "name": row.name,
            "variety": row.variety,
            "area_hectares": row.area_hectares,
            "planted_on": row.planted_on,
            "expected_harvest_on": row.expected_harvest_on,
            "status": row.status,
            "notes": row.notes,
            "created_at": iso_us(row.created_at_us),
            "updated_at": iso_us(row.updated_at_us),
            "deleted": row.deleted,
        }
    if entity_type == "activity":
        return {
            "id": row.id,
            "farm_id": row.farm_id,
            "crop_id": row.crop_id,
            "type": row.type,
            "title": row.title,
            "notes": row.notes,
            "performed_at": iso_us(row.performed_at_us),
            "created_at": iso_us(row.created_at_us),
            "updated_at": iso_us(row.updated_at_us),
            "deleted": row.deleted,
        }
    if entity_type == "reminder":
        return {
            "id": row.id,
            "farm_id": row.farm_id,
            "title": row.title,
            "notes": row.notes,
            "due_at": iso_us(row.due_at_us),
            "completed": row.completed,
            "completed_at": iso_us(row.completed_at_us),
            "created_at": iso_us(row.created_at_us),
            "updated_at": iso_us(row.updated_at_us),
            "deleted": row.deleted,
        }
    if entity_type == "detection":
        return {
            "id": row.id,
            "farm_id": row.farm_id,
            "crop_selected": row.crop_selected,
            "crop_predicted": row.crop_predicted,
            "disease_key": row.disease_key,
            "disease_name": row.disease_name,
            "confidence": row.confidence,
            "uncertain": row.uncertain,
            "source": row.source,
            "model_version": row.model_version,
            "image_url": row.image_url,
            "notes": row.notes,
            "captured_at": iso_us(row.captured_at_us),
            "created_at": iso_us(row.created_at_us),
            "updated_at": iso_us(row.updated_at_us),
            "deleted": row.deleted,
        }
    raise SyncOpError(f"Unsupported entity type: {entity_type}")


async def _require_owned(
    db: AsyncSession,
    model: type,
    row_id: str | None,
    user_id: str,
    label: str,
    *,
    required: bool = True,
) -> Any | None:
    if row_id is None:
        if required:
            raise SyncOpError(f"{label} is required")
        return None
    row = await db.get(model, row_id)
    if row is None:
        raise SyncOpError(f"Related {label.lower()} has not been synced yet", retryable=True)
    if row.user_id != user_id:
        raise SyncOpError(f"Related {label.lower()} is not accessible", retryable=False)
    return row


async def _validate_references(
    db: AsyncSession, entity_type: str, data: Any, user_id: str
) -> None:
    if entity_type == "crop":
        await _require_owned(db, Farm, str(data.farm_id), user_id, "Farm")
    elif entity_type == "activity":
        await _require_owned(db, Farm, str(data.farm_id), user_id, "Farm")
        if data.crop_id is not None:
            crop = await _require_owned(db, Crop, str(data.crop_id), user_id, "Crop")
            if crop is not None and crop.farm_id != str(data.farm_id):
                raise SyncOpError("Crop does not belong to the selected farm")
    elif entity_type == "reminder" and data.farm_id is not None:
        await _require_owned(db, Farm, str(data.farm_id), user_id, "Farm")
    elif entity_type == "detection" and data.farm_id is not None:
        await _require_owned(db, Farm, str(data.farm_id), user_id, "Farm")


def _apply_fields(row: Any, entity_type: str, data: Any) -> None:
    if entity_type == "farm":
        row.name = data.name
        row.location = data.location
        row.latitude = data.latitude
        row.longitude = data.longitude
        row.size_hectares = data.size_hectares
        row.notes = data.notes
    elif entity_type == "crop":
        row.farm_id = str(data.farm_id)
        row.name = data.name
        row.variety = data.variety
        row.area_hectares = data.area_hectares
        row.planted_on = data.planted_on.isoformat() if data.planted_on else None
        row.expected_harvest_on = (
            data.expected_harvest_on.isoformat() if data.expected_harvest_on else None
        )
        row.status = data.status
        row.notes = data.notes
    elif entity_type == "activity":
        row.farm_id = str(data.farm_id)
        row.crop_id = str(data.crop_id) if data.crop_id else None
        row.type = data.type
        row.title = data.title
        row.notes = data.notes
        row.performed_at_us = to_epoch_us(data.performed_at)
    elif entity_type == "reminder":
        row.farm_id = str(data.farm_id) if data.farm_id else None
        row.title = data.title
        row.notes = data.notes
        row.due_at_us = to_epoch_us(data.due_at)
        row.completed = data.completed
        row.completed_at_us = (
            to_epoch_us(data.completed_at) if data.completed_at else None
        )
    elif entity_type == "detection":
        row.farm_id = str(data.farm_id) if data.farm_id else None
        row.crop_selected = data.crop_selected
        row.crop_predicted = data.crop_predicted
        row.disease_key = data.disease_key
        row.disease_name = data.disease_name
        row.confidence = float(data.confidence)
        row.uncertain = bool(data.uncertain)
        row.source = data.source
        row.model_version = data.model_version
        row.image_url = data.image_url
        row.notes = data.notes
        row.captured_at_us = to_epoch_us(data.captured_at)


def _result(
    op: SyncOperationIn,
    status: str,
    *,
    server_record: dict[str, Any] | None = None,
    error: str | None = None,
    retryable: bool = False,
    already_processed: bool = False,
) -> SyncResult:
    return SyncResult(
        operation_id=str(op.operation_id),
        entity_type=op.entity_type,
        entity_id=str(op.entity_id),
        status=status,  # type: ignore[arg-type]
        server_record=server_record,
        error=error,
        retryable=retryable,
        already_processed=already_processed,
    )


def _record_operation(db: AsyncSession, user_id: str, result: SyncResult) -> None:
    db.add(
        SyncOperation(
            operation_id=result.operation_id,
            user_id=user_id,
            result=result.model_dump(mode="json"),
            processed_at_us=now_epoch_us(),
        )
    )


async def process_operation(
    db: AsyncSession, user_id: str, op: SyncOperationIn
) -> SyncResult:
    """Apply one operation. The caller commits (or rolls back on retryable errors)."""
    op_id = str(op.operation_id)
    entity_id = str(op.entity_id)

    existing_op = await db.get(SyncOperation, op_id)
    if existing_op is not None:
        if existing_op.user_id != user_id:
            return _result(op, "rejected", error="Operation id is not accessible")
        stored = dict(existing_op.result)
        stored["already_processed"] = True
        return SyncResult.model_validate(stored)

    model = ENTITY_MODELS.get(op.entity_type)
    if model is None:
        return _result(op, "rejected", error="Unsupported entity type")

    row = await db.get(model, entity_id)
    if row is not None and row.user_id != user_id:
        return _result(op, "rejected", error="Record is not accessible")

    incoming_us = to_epoch_us(op.updated_at)
    validated = None
    if op.operation == "upsert":
        payload_model = PAYLOAD_MODELS[op.entity_type]
        try:
            validated = payload_model.model_validate(op.data)
        except ValidationError as exc:
            first = exc.errors()[0]
            location = ".".join(str(part) for part in first.get("loc", ()))
            return _result(
                op,
                "rejected",
                error=f"Invalid {op.entity_type} data ({location}): {first.get('msg')}",
            )
        if validated.id_str != entity_id:
            return _result(op, "rejected", error="Payload id does not match entity_id")
        if to_epoch_us(validated.updated_at) != incoming_us:
            return _result(
                op, "rejected", error="Payload updated_at does not match operation"
            )

    if row is not None and incoming_us < row.updated_at_us:
        result = _result(
            op,
            "conflict",
            server_record=serialize_entity(op.entity_type, row),
            error="The server has a newer version of this record",
        )
        _record_operation(db, user_id, result)
        return result

    if row is None and op.operation == "delete":
        result = _result(op, "applied")
        _record_operation(db, user_id, result)
        return result

    if op.operation == "delete":
        row.deleted = True
        row.updated_at_us = incoming_us
    else:
        await _validate_references(db, op.entity_type, validated, user_id)
        if row is None:
            row = model(
                id=entity_id,
                user_id=user_id,
                created_at_us=to_epoch_us(validated.created_at),
                updated_at_us=incoming_us,
                deleted=False,
            )
            db.add(row)
        _apply_fields(row, op.entity_type, validated)
        row.updated_at_us = incoming_us
        row.deleted = False

    await db.flush()
    db.add(
        SyncChange(
            user_id=user_id,
            entity_type=op.entity_type,
            entity_id=entity_id,
            changed_at_us=now_epoch_us(),
        )
    )
    await db.flush()
    result = _result(
        op, "applied", server_record=serialize_entity(op.entity_type, row)
    )
    _record_operation(db, user_id, result)
    return result
