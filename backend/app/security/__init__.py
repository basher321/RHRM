"""Sign-in, sessions and access checks (spec 31).

passwords - argon2id hashing and the password policy
sessions  - session tokens, their SHA-256 hashes, the session cookie and DB calls
csrf      - CSRF tokens and the check for cookie-authenticated writes
deps      - FastAPI dependencies: current user, password-change gate, require(), field_access
"""
