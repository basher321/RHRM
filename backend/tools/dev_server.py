"""Development launcher used by tools/dev.ps1 (never used in production).

For each required setting that is missing from both the process environment and the
project .env files, a development-only value is supplied for this process only; nothing
is written to any file and no value is printed:

  RAKUB_DB_DSN           rakub_app on the local rakub_hr_dev (password from pgpass.conf)
  RAKUB_SESSION_SECRET   a new random value on every start (sessions end on restart)
  RAKUB_FILE_STORE_DIR   D:\\RHRM_files (created if missing)

RAKUB_ENC_KEY is never invented: without it the server runs, but NID / E-TIN cannot be
stored or shown.

Usage (from backend/):
  python tools/dev_server.py serve 127.0.0.1 8000 [--reload]
  python tools/dev_server.py set-superadmin-password
"""

import asyncio
import os
import sys
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parent.parent
REPO_DIR = BACKEND_DIR.parent


def fill_dev_defaults() -> None:
    from app import dev_defaults

    dev_defaults.fill_missing()


def serve(host: str, port: int, reload: bool = False) -> None:
    import uvicorn

    print(f"Backend on http://{host}:{port}  (check: /api/v1/health/ready, docs: /api/docs)")
    if reload:
        # The reloader runs the app in a child process, which inherits the values set
        # above (so the session secret stays the same across reloads); uvicorn then uses
        # the selector event loop on Windows, which psycopg's async driver needs.
        uvicorn.run(
            "app.main:create_app",
            factory=True,
            host=host,
            port=port,
            reload=True,
            reload_dirs=[str(BACKEND_DIR / "app")],
            access_log=False,
            log_config=None,
        )
        return
    # psycopg's async driver cannot use Windows' default Proactor event loop.
    if sys.platform == "win32":
        asyncio.set_event_loop_policy(asyncio.WindowsSelectorEventLoopPolicy())
    config = uvicorn.Config(
        "app.main:create_app", factory=True, host=host, port=port, access_log=False, log_config=None
    )
    asyncio.run(uvicorn.Server(config).serve())


def main() -> int:
    sys.path.insert(0, str(BACKEND_DIR))
    os.chdir(BACKEND_DIR)
    command = sys.argv[1] if len(sys.argv) > 1 else "serve"
    fill_dev_defaults()
    if command == "serve":
        host = sys.argv[2] if len(sys.argv) > 2 else "127.0.0.1"
        port = int(sys.argv[3]) if len(sys.argv) > 3 else 8000
        serve(host, port, reload="--reload" in sys.argv[4:])
        return 0
    if command == "set-superadmin-password":
        from app.cli import set_superadmin_password

        return set_superadmin_password()
    print(f"Unknown command '{command}'. Use serve or set-superadmin-password.", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
