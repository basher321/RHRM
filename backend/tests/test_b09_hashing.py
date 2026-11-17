"""b09: the hash starts with '$argon2id$'; verify is true/false and never raises; the
policy lists the right problems."""

from app.security import passwords
from app.security.passwords import check_policy, generate_temporary, hash_password, verify_password

GOOD = "Rakub2026Secure"


def test_hash_and_verify() -> None:
    hashed = hash_password(GOOD)
    assert hashed.startswith("$argon2id$")
    assert GOOD not in hashed
    assert "m=65536,t=3,p=2" in hashed
    assert hash_password(GOOD) != hashed  # salted
    assert verify_password(hashed, GOOD) is True
    assert verify_password(hashed, GOOD + "x") is False
    assert verify_password("$argon2id$not-a-real-hash", GOOD) is False
    assert verify_password("plain-text", GOOD) is False
    assert verify_password(None, GOOD) is False


def test_policy_problems() -> None:
    assert check_policy(GOOD, "karim", 10) == []
    assert check_policy("Ab1", "karim", 10) == [passwords.TOO_SHORT]
    assert check_policy("1234567890", "karim", 10) == [passwords.NO_LETTER]
    assert check_policy("abcdefghijk", "karim", 10) == [passwords.NO_DIGIT]
    assert check_policy("xxKARIM2026x", "karim", 10) == [passwords.CONTAINS_USERNAME]
    assert check_policy("karim", "karim", 10) == [
        passwords.TOO_SHORT,
        passwords.NO_DIGIT,
        passwords.CONTAINS_USERNAME,
    ]


def test_temporary_password_passes_policy() -> None:
    for _ in range(20):
        temporary = generate_temporary("karim", 10)
        assert len(temporary) == 16
        assert temporary.isalnum() and temporary.isascii()
        assert check_policy(temporary, "karim", 10) == []
