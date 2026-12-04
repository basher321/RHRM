# Deploying RAKUB HRMS on Windows Server

Step-by-step installation of the production server: PostgreSQL, the API (FastAPI under
uvicorn as a Windows service), the web front end, and IIS as the HTTPS reverse proxy.
Values in angle brackets (`<...>`) are chosen by RAKUB IT. Never put passwords in this
document, in the code or in `.env`: they go into `pgpass.conf` or the service
configuration that only administrators can read.

## 1. Server prerequisites

- Windows Server 2019 or 2022, 8+ CPU cores, 32 GB RAM, SSD storage (database on its own
  volume, e.g. `E:`; backups on another disk or a network share).
- Time zone set to **(UTC+06:00) Dhaka**. The scheduled tasks use local time.
- Windows updates applied; antivirus exclusions for the PostgreSQL data folder.
- Installed software:
  - PostgreSQL 16 (EDB installer), with the command-line tools.
  - Python 3.12 (64-bit, "for all users").
  - Node.js 22 LTS (to build the front end).
  - IIS with the roles: Web Server, URL Rewrite 2.1, Application Request Routing 3.0,
    Windows Authentication (only if SSO `iis_windows` is used).
  - WinSW (or NSSM) to run the API and the front end as Windows services.
- A Windows service account, e.g. `RAKUB\svc_hrms`, with "Log on as a service" and "Log on
  as a batch job" rights. The services and scheduled tasks run as this account.

## 2. PostgreSQL 16

Install to `C:\Program Files\PostgreSQL\16`, data folder `E:\pgdata`, port 5432, locale
`English, United States` with UTF8 encoding.

Tuning for 6,000+ employees and 60 years of history (`E:\pgdata\postgresql.conf`; a
32 GB server dedicated to the database and the API):

| Setting | Value | Why |
|---|---|---|
| `shared_buffers` | `8GB` | about 25% of RAM |
| `effective_cache_size` | `20GB` | what the OS caches |
| `work_mem` | `32MB` | sorts in reports and payroll |
| `maintenance_work_mem` | `1GB` | vacuum and index builds |
| `max_connections` | `100` | 4 API workers x pool 20 + jobs + admin |
| `wal_level` | `replica` | needed for the DR replica |
| `max_wal_senders` | `5` | replication |
| `wal_keep_size` | `4GB` | lets the standby catch up |
| `checkpoint_timeout` | `15min` | |
| `max_wal_size` | `8GB` | |
| `random_page_cost` | `1.1` | SSD |
| `autovacuum_vacuum_scale_factor` | `0.05` | large log tables vacuum earlier |
| `autovacuum_analyze_scale_factor` | `0.02` | |
| `autovacuum_max_workers` | `4` | |
| `log_min_duration_statement` | `1000` | log statements slower than 1 s |
| `timezone` | `Asia/Dhaka` | |
| `listen_addresses` | `'localhost,<server-ip>'` | only what is needed |
| `ssl` | `on` | with RAKUB's certificate for connections from other hosts |

`pg_hba.conf`: allow `127.0.0.1/32` (scram-sha-256) for the application, the DR server's
address for `replication`, and the administrators' workstation addresses only.

Restart the service: `Restart-Service postgresql-x64-16`.

## 3. Database bootstrap and migrations

1. Copy the application to `D:\RHRM` (the release folder).
2. A DBA runs the one-time superuser scripts in `db\bootstrap\` (roles `rakub_owner`,
   `rakub_app`, `rakub_report`, the database). The production database name is chosen
   by RAKUB (e.g. `rakub_hr`).
3. Passwords for `rakub_owner` and `rakub_app` go into `pgpass.conf` of the service
   account: `%APPDATA%\postgresql\pgpass.conf` of `RAKUB\svc_hrms`, readable only by it:
   ```
   localhost:5432:rakub_hr:rakub_app:<password>
   localhost:5432:rakub_hr:rakub_owner:<password>
   ```
4. Apply the migrations and the starter data (not the sample data):
   ```powershell
   powershell -ExecutionPolicy Bypass -File db\tools\migrate.ps1 -Seed
   ```
   (`migrate.ps1` targets the database named in the script; the production copy of the
   script must name the production database.)
5. Set the superadmin password once: `python -m app.cli set-superadmin-password`.

## 4. Python environment

```powershell
cd D:\RHRM
py -3.12 -m venv .venv
.venv\Scripts\python.exe -m pip install -r requirements.txt
.venv\Scripts\python.exe -m playwright install chromium
```

For an offline server, copy `.venv`'s wheel cache and the `ms-playwright` folder from a
machine with internet (`%LOCALAPPDATA%\ms-playwright`) into the service account's profile.

## 5. Settings and secrets

Settings are environment variables with the prefix `RAKUB_`, set as **system**
environment variables or in `D:\RHRM\.env` (readable only by administrators and the
service account). See `backend\README.md` sections 3, 9 and 10 for the full list.
Minimum for production:

| Variable | Example |
|---|---|
| `RAKUB_ENV` | `production` |
| `RAKUB_DB_DSN` | `postgresql://rakub_app@localhost:5432/rakub_hr` (password from pgpass) |
| `RAKUB_ENC_KEY` | 32+ random characters - **keep a sealed copy offline**; data encrypted with it cannot be read without it |
| `RAKUB_SESSION_SECRET` | 32+ random characters |
| `RAKUB_FILE_STORE_DIR` | `E:\rakub_files` (outside the web root) |
| `RAKUB_CORS_ORIGINS` | `["https://hrms.rakub.org.bd"]` |
| `RAKUB_LOG_DIR` | `D:\RHRM_logs` |
| `RAKUB_BACKUP_DIR` | `F:\rakub_backups` |
| `RAKUB_BACKUP_DB_DSN` | `postgresql://rakub_owner@localhost:5432/rakub_hr` |

Generate secrets with
`.venv\Scripts\python.exe -c "import secrets; print(secrets.token_urlsafe(48))"`.

## 6. The API as a Windows service

The API listens on `127.0.0.1:8000` only; IIS is the only way in. With WinSW, create
`D:\RHRM\service\rakub-api.xml`:

```xml
<service>
  <id>rakub-api</id>
  <name>RAKUB HRMS API</name>
  <executable>D:\RHRM\.venv\Scripts\python.exe</executable>
  <arguments>-m uvicorn app.main:create_app --factory --host 127.0.0.1 --port 8000 --workers 4 --proxy-headers --forwarded-allow-ips 127.0.0.1</arguments>
  <workingdirectory>D:\RHRM\backend</workingdirectory>
  <serviceaccount><username>RAKUB\svc_hrms</username><allowservicelogon>true</allowservicelogon></serviceaccount>
  <onfailure action="restart" delay="10 sec"/>
  <log mode="roll-by-size"><sizeThreshold>10240</sizeThreshold><keepFiles>8</keepFiles></log>
</service>
```

Install and start: `rakub-api.exe install` then `Start-Service rakub-api`.
The front end (Next.js, `npm ci && npm run build` in `frontend\`) runs the same way as a
second service (`node node_modules\next\dist\bin\next start -p 3000 -H 127.0.0.1`).

## 7. IIS reverse proxy with HTTPS

1. Import RAKUB's certificate (PFX) into *Local Computer > Personal*.
2. Create a site `RAKUB HRMS` with a binding **https, port 443**, host name
   `hrms.rakub.org.bd`, the certificate, "Require Server Name Indication" on. Add an http
   binding on port 80 only for the redirect.
3. Enable the ARR proxy: *Server > Application Request Routing Cache > Server Proxy
   Settings > Enable proxy*, and "Preserve client IP in the following header:
   X-Forwarded-For".
4. Allow server variables (*URL Rewrite > View Server Variables*): `HTTP_X_FORWARDED_PROTO`,
   and for SSO `HTTP_X_REMOTE_USER`, `HTTP_X_SSO_PROXY_SECRET`.
5. `web.config` of the site:

```xml
<configuration>
  <system.webServer>
    <rewrite>
      <rules>
        <rule name="HTTP to HTTPS" stopProcessing="true">
          <match url="(.*)" />
          <conditions><add input="{HTTPS}" pattern="off" /></conditions>
          <action type="Redirect" url="https://{HTTP_HOST}/{R:1}" redirectType="Permanent" />
        </rule>
        <rule name="API" stopProcessing="true">
          <match url="^api/(.*)" />
          <serverVariables><set name="HTTP_X_FORWARDED_PROTO" value="https" /></serverVariables>
          <action type="Rewrite" url="http://127.0.0.1:8000/api/{R:1}" />
        </rule>
        <rule name="Front end" stopProcessing="true">
          <match url="(.*)" />
          <serverVariables><set name="HTTP_X_FORWARDED_PROTO" value="https" /></serverVariables>
          <action type="Rewrite" url="http://127.0.0.1:3000/{R:1}" />
        </rule>
      </rules>
    </rewrite>
    <security>
      <!-- 15 MB: uploads are at most 10 MB plus form overhead -->
      <requestFiltering><requestLimits maxAllowedContentLength="15728640" /></requestFiltering>
    </security>
    <httpProtocol>
      <customHeaders>
        <add name="Strict-Transport-Security" value="max-age=31536000" />
        <add name="X-Content-Type-Options" value="nosniff" />
      </customHeaders>
    </httpProtocol>
  </system.webServer>
</configuration>
```

The API answers 400 `https_required` to any request that did not come through HTTPS
(`X-Forwarded-Proto`), so a mistake in the proxy rules is visible at once.

## 8. Firewall

- Inbound **443** (and 80 for the redirect) from RAKUB's network.
- Inbound **5432** only from the DR server and the administrators' addresses.
- Nothing else inbound; 8000 and 3000 stay on 127.0.0.1.
- Outbound: SMTP server, the domain controllers (636) for SSO `ldap`, the DR server.

## 9. Scheduled tasks

```powershell
powershell -ExecutionPolicy Bypass -File backend\tools\register_tasks.ps1 -RunAsUser RAKUB\svc_hrms
```

The script lists the 12 tasks (10 jobs, nightly backup, weekly verification) and asks
before creating them. Check the next day in the Backup page or `GET /api/v1/ops/jobs`.

## 10. Monitoring and logs

- `GET https://hrms.rakub.org.bd/api/v1/health/ready` answers 200 when the database is
  reachable and every migration is applied, 503 otherwise. Poll it every minute from
  RAKUB's monitoring tool.
- Application logs: `RAKUB_LOG_DIR\rakub.log` (JSON lines, rotated daily, 30 days kept;
  secrets and long numbers are masked). Service wrapper logs: `D:\RHRM\service\`.
- PostgreSQL logs: `E:\pgdata\log\`.
- IIS logs: `C:\inetpub\logs\LogFiles\`.
- Failed jobs and backups show as `failed` on the Backup page; the `health` job fails
  when any `hr.database_health()` check fails.

## 11. Upgrade procedure

1. Announce a maintenance window.
2. Run a manual backup and check it verified:
   `powershell -ExecutionPolicy Bypass -File backend\tools\backup_now.ps1`.
3. Stop the services: `Stop-Service rakub-web, rakub-api`.
4. Replace the release folder with the new version (keep `.env`).
5. `pip install -r requirements.txt` if requirements changed; `npm ci && npm run build`
   in `frontend\` if the front end changed.
6. Apply migrations: `powershell -ExecutionPolicy Bypass -File db\tools\migrate.ps1`
   (add `-Seed` when the release notes say so).
7. Start the services and check `/api/v1/health/ready` answers 200 and a test sign-in works.

**Rollback**: the application folder can be put back at once. The database is never
restored over the live one by these tools: when a migration must be undone, a DBA restores
the pre-upgrade backup into a separate database (see `BACKUP_RESTORE.md`), checks it, and
only then switches the application to it during a new maintenance window.
