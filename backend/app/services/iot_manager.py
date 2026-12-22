from __future__ import annotations

import asyncio
from collections import defaultdict
from typing import Any

from fastapi import WebSocket


class IoTConnectionManager:
    """In-process WebSocket fan-out for real-time sensor updates.

    This works for a single API worker. Running multiple workers requires a
    shared pub/sub layer (for example Redis); see docs/ARCHITECTURE.md.
    """

    def __init__(self) -> None:
        self._connections: dict[str, set[WebSocket]] = defaultdict(set)
        self._lock = asyncio.Lock()

    async def connect(self, user_id: str, websocket: WebSocket) -> None:
        async with self._lock:
            self._connections[user_id].add(websocket)

    async def disconnect(self, user_id: str, websocket: WebSocket) -> None:
        async with self._lock:
            sockets = self._connections.get(user_id)
            if sockets is not None:
                sockets.discard(websocket)
                if not sockets:
                    self._connections.pop(user_id, None)

    async def broadcast(self, user_id: str, message: dict[str, Any]) -> None:
        async with self._lock:
            sockets = list(self._connections.get(user_id, ()))
        stale: list[WebSocket] = []
        for socket in sockets:
            try:
                await socket.send_json(message)
            except Exception:  # noqa: BLE001 - a broken socket must not block others
                stale.append(socket)
        if stale:
            async with self._lock:
                for socket in stale:
                    self._connections.get(user_id, set()).discard(socket)

    def connection_count(self, user_id: str | None = None) -> int:
        if user_id is not None:
            return len(self._connections.get(user_id, ()))
        return sum(len(v) for v in self._connections.values())


iot_manager = IoTConnectionManager()
