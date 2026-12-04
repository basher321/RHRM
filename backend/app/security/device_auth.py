"""Attendance device authentication (spec 36 B).

A device sends its own key in the X-Device-Key header. Only the key's SHA-256 hash is
stored (hr.attendance_devices.api_key_hash); hr.resolve_device_key finds the active device
for a hash. Each device may send at most RATE_LIMIT requests per WINDOW_S seconds; the
counter is kept in memory per process.
"""

import hashlib
import secrets
import time
import uuid
from collections import defaultdict, deque
from typing import Any

from psycopg import AsyncConnection

from app.db import fetch_one, fetch_val, set_user
from app.errors import AppError

KEY_LENGTH = 40
RATE_LIMIT = 60
WINDOW_S = 60.0
_hits: dict[str, deque[float]] = defaultdict(deque)


def key_hash(key: str) -> str:
    """The SHA-256 hex digest stored for a device key."""
    return hashlib.sha256(key.encode("utf-8")).hexdigest()


def new_key() -> str:
    """A new random 40-character device key (URL-safe characters)."""
    return secrets.token_urlsafe(30)[:KEY_LENGTH]


async def rotate_key(conn: AsyncConnection[Any], device_id: uuid.UUID) -> str:
    """Stores the hash of a new key with hr.set_device_key and returns the key (once)."""
    key = new_key()
    await conn.execute("SELECT hr.set_device_key(%s, %s)", (device_id, key_hash(key)))
    return key


async def resolve_device(conn: AsyncConnection[Any], key: str) -> uuid.UUID | None:
    """The id of the active device for this key, or None (hr.resolve_device_key runs as
    the owner, so this works before any user is set)."""
    return await fetch_val(conn, "SELECT hr.resolve_device_key(%s)", (key_hash(key),))


async def act_as_gateway(conn: AsyncConnection[Any], device_id: uuid.UUID) -> dict[str, Any]:
    """Sets app.user_id to the 'svc_attendance' service account for the rest of the
    transaction and returns the device (id, device_code, device_kind)."""
    service_user = await fetch_val(conn, "SELECT user_id FROM hr.get_login_user('svc_attendance')")
    if service_user is None:
        raise AppError(500, "not_configured", "The attendance service account is missing (run the seed).")
    await set_user(conn, service_user)
    device = await fetch_one(
        conn, "SELECT id, device_code, device_kind FROM hr.attendance_devices WHERE id = %s", (device_id,)
    )
    if device is None:
        raise AppError(500, "not_configured", "The attendance service account cannot see this device.")
    return device


def allow_request(device_id: str) -> bool:
    """True when the device is still under its per-minute limit (and counts this request)."""
    now = time.monotonic()
    q = _hits[device_id]
    while q and now - q[0] > WINDOW_S:
        q.popleft()
    if len(q) >= RATE_LIMIT:
        return False
    q.append(now)
    return True
