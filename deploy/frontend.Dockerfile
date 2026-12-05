# RAKUB HR Payroll - frontend image for Railway (spec 48). Build context: repo root.
FROM node:22-slim

ENV NEXT_TELEMETRY_DISABLED=1
WORKDIR /app

COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci

COPY frontend/ ./
# next.config.ts reads RAKUB_BACKEND_URL when it builds the /api rewrite, so it must be
# known at build time. Railway passes the service variable of the same name.
ARG RAKUB_BACKEND_URL
ENV RAKUB_BACKEND_URL=${RAKUB_BACKEND_URL}
RUN npm run build

ENV NODE_ENV=production
EXPOSE 3000
CMD ["sh", "-c", "exec npx next start -H 0.0.0.0 -p ${PORT:-3000}"]
