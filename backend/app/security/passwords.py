"""Password hashing (argon2id) and the password policy.

Plain passwords are never logged, stored or returned: only their argon2id hashes reach
the database. Hashing and verifying take about 0.1 s of CPU on purpose; routers call
them through a thread pool so the event loop is not blocked.

The policy's minimum length comes from hr.system_parameters (password_min_length); the
caller passes it in. Problems are returned as stable codes the frontend can translate.
"""

import functools
import secrets
import string

from argon2 import PasswordHasher, Type
from argon2.exceptions import InvalidHashError, VerificationError

# Defaults match Settings (spec 31 B); create_app and the CLI call configure().
_hasher = PasswordHasher(time_cost=3, memory_cost=65536, parallelism=2, type=Type.ID)

TOO_SHORT = "too_short"
NO_LETTER = "no_letter"
NO_DIGIT = "no_digit"
CONTAINS_USERNAME = "contains_username"

DESCRIPTIONS = {
    TOO_SHORT: "is shorter than {min_length} characters",
    NO_LETTER: "has no letter",
    NO_DIGIT: "has no digit",
    CONTAINS_USERNAME: "contains the username",
}


def configure(time_cost: int, memory_cost: int, parallelism: int) -> None:
    """Uses these argon2id parameters for every new hash (memory_cost in KiB)."""
    global _hasher
    _hasher = PasswordHasher(
        time_cost=time_cost, memory_cost=memory_cost, parallelism=parallelism, type=Type.ID
    )
    _dummy_hash.cache_clear()
    # Built now, at startup, so the first sign-in of an unknown user costs no extra hash.
    _dummy_hash()


@functools.cache
def _dummy_hash() -> str:
    """A hash of a random value with the current parameters, verified against when there
    is no real hash, so a missing user costs the same time as a wrong password."""
    return _hasher.hash(secrets.token_urlsafe(32))


def hash_password(plain: str) -> str:
    """'$argon2id$...' for plain."""
    return _hasher.hash(plain)


def verify_password(password_hash: str | None, plain: str) -> bool:
    """True when plain matches password_hash. Never raises on a mismatch or a malformed
    hash. With no hash, verifies against a dummy hash (same cost) and returns False."""
    if not password_hash:
        try:
            _hasher.verify(_dummy_hash(), plain)
        except VerificationError:
            pass
        return False
    try:
        return _hasher.verify(password_hash, plain)
    except (VerificationError, InvalidHashError):
        return False


def check_policy(plain: str, username: str, min_length: int) -> list[str]:
    """The policy problems of plain, as codes (empty list = acceptable)."""
    problems: list[str] = []
    if len(plain) < min_length:
        problems.append(TOO_SHORT)
    if not any(ch.isalpha() for ch in plain):
        problems.append(NO_LETTER)
    if not any(ch.isdigit() for ch in plain):
        problems.append(NO_DIGIT)
    name = username.strip().casefold()
    if name and name in plain.casefold():
        problems.append(CONTAINS_USERNAME)
    return problems


def describe(problem: str, min_length: int) -> str:
    """A short English description of a policy problem code (for the CLI)."""
    return DESCRIPTIONS.get(problem, problem).format(min_length=min_length)


def generate_temporary(username: str, min_length: int, length: int = 16) -> str:
    """A random password of letters and digits that passes the policy."""
    alphabet = string.ascii_letters + string.digits
    size = max(length, min_length)
    while True:
        candidate = "".join(secrets.choice(alphabet) for _ in range(size))
        if not check_policy(candidate, username, min_length):
            return candidate
