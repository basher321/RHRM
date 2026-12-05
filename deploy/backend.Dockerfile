# RAKUB HR Payroll - backend image for Railway (spec 48). Build context: repo root.
# Used by the backend, migrate and jobs-* services (deploy/railway/*.json).
FROM python:3.12-slim-bookworm

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PLAYWRIGHT_BROWSERS_PATH=/opt/playwright \
    RAKUB_FILE_STORE_DIR=/data/files

# PostgreSQL 17 client (psql for migrations, pg_dump) from the PostgreSQL apt repository:
# Debian's own client is too old for a PostgreSQL 16+ server.
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl gnupg \
 && install -d /usr/share/postgresql-common/pgdg \
 && curl -fsSL https://www.postgresql.org/media/keys/ACCC4CF8.asc \
      -o /usr/share/postgresql-common/pgdg/apt.postgresql.org.asc \
 && echo "deb [signed-by=/usr/share/postgresql-common/pgdg/apt.postgresql.org.asc] https://apt.postgresql.org/pub/repos/apt bookworm-pgdg main" \
      > /etc/apt/sources.list.d/pgdg.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends postgresql-client-17 \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY requirements.txt /app/requirements.txt
RUN pip install -r /app/requirements.txt \
 && python -m playwright install --with-deps chromium \
 && rm -rf /var/lib/apt/lists/*

COPY backend /app/backend
COPY db /app/db
COPY deploy/run_jobs.sh deploy/railway_setup.sh deploy/first_setup.sql deploy/set_superadmin.py /app/deploy/
RUN sed -i 's/\r$//' /app/db/tools/migrate.sh /app/deploy/*.sh \
 && chmod +x /app/db/tools/migrate.sh /app/deploy/*.sh

WORKDIR /app/backend
EXPOSE 8000
# "--host ::" listens on IPv6 and IPv4 (Railway private network). The Volume is mounted
# at run time, so the file store folder is created here, not at build time.
CMD ["sh", "-c", "mkdir -p \"$RAKUB_FILE_STORE_DIR\" && exec uvicorn app.main:create_app --factory --host :: --port ${PORT:-8000} --proxy-headers --forwarded-allow-ips '*'"]
