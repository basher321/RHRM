# Disaster recovery: PostgreSQL streaming replication

The DR server keeps a read-only copy of the database a few seconds behind the primary
(asynchronous streaming replication) and a copy of the file store. All steps are done by
a DBA. Values in angle brackets are RAKUB's.

| | Primary | DR (standby) |
|---|---|---|
| Host | `<primary-ip>` | `<dr-ip>` |
| PostgreSQL | 16, same minor version | 16, same minor version |
| Data folder | `E:\pgdata` | `E:\pgdata` |

## 1. Primary settings

`postgresql.conf` (most are already set by `DEPLOYMENT_WINDOWS.md`):

```
wal_level = replica
max_wal_senders = 5
max_replication_slots = 5
wal_keep_size = 4GB
hot_standby = on
```

Replication user (as postgres; password into the standby's pgpass only):

```sql
CREATE ROLE rakub_replica WITH REPLICATION LOGIN PASSWORD '<set by the DBA>';
SELECT pg_create_physical_replication_slot('rakub_dr');
```

`pg_hba.conf`:

```
hostssl  replication  rakub_replica  <dr-ip>/32  scram-sha-256
```

Firewall: allow 5432 from `<dr-ip>` only. Reload: `SELECT pg_reload_conf();`.

## 2. Build the standby

On the DR server, with the PostgreSQL service **stopped** and an **empty** data folder
(the standby's own folder - never the primary's):

```powershell
$bin = 'C:\Program Files\PostgreSQL\16\bin'
& "$bin\pg_basebackup.exe" -h <primary-ip> -U rakub_replica -D E:\pgdata -Fp -Xs -P -R -S rakub_dr
```

`-R` writes `standby.signal` and `primary_conninfo`. Give the folder to the service
account (`icacls E:\pgdata /grant "NT AUTHORITY\NetworkService:(OI)(CI)F"` or the account
the service uses), then `Start-Service postgresql-x64-16`.

## 3. Monitoring lag

On the primary:

```sql
SELECT client_addr, state, sent_lsn, replay_lsn,
       pg_wal_lsn_diff(sent_lsn, replay_lsn) AS bytes_behind, replay_lag
  FROM pg_stat_replication;
SELECT slot_name, active, pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn) AS retained_bytes
  FROM pg_replication_slots;
```

On the standby: `SELECT pg_is_in_recovery(), now() - pg_last_xact_replay_timestamp() AS lag;`

Alert when `replay_lag` > 5 minutes or the slot is inactive for more than 15 minutes (an
inactive slot keeps WAL on the primary and can fill its disk).

## 4. File store sync

The file store (`RAKUB_FILE_STORE_DIR`) is copied to the DR server every 15 minutes by a
scheduled task on the primary:

```powershell
robocopy E:\rakub_files \\<dr-host>\rakub_files$ /E /Z /R:2 /W:10 /XF *.part /NP /LOG+:D:\RHRM_logs\robocopy_dr.log
```

`/E` copies new and changed files and never deletes on either side (do not use `/MIR`).

## 5. Planned switchover (both servers healthy)

1. Announce downtime; stop the API and web services on the primary.
2. Run a final file store sync (section 4).
3. Stop PostgreSQL on the primary (clean shutdown sends all WAL).
4. On the DR server: `SELECT pg_promote();` and check `SELECT pg_is_in_recovery();` is `false`.
5. Point the application (on the DR server, or `RAKUB_DB_DSN` of the app server) at the
   promoted database; start the services; check `/api/v1/health/ready`.
6. Rebuild the old primary as the new standby (section 2, roles reversed) before
   switching back the same way.

## 6. Failover (primary lost)

1. Confirm the primary is really down and will not come back by itself (otherwise two
   primaries would accept changes).
2. On the DR server: `SELECT pg_promote();`.
3. Start the application against it; restore `RAKUB_ENC_KEY` from the sealed copy if the
   application server was lost too.
4. Record the time of the last replayed transaction
   (`pg_last_xact_replay_timestamp()` before promotion) - changes after it are lost and
   must be re-entered.
5. When the old primary returns, do **not** start it as a primary: rebuild it as a standby
   from the new primary.

The scheduled jobs and backups must run on whichever server is the primary: register the
tasks on the DR server too but keep them disabled until a switchover.
