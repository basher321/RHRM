#!/usr/bin/env bash
# Runs one group of the spec 42 scheduled jobs (spec 48, Railway cron services).
#
#   deploy/run_jobs.sh daily | monthly | yearly
#
# Jobs run one after another in the order of backend/app/jobs/registry.py. A failed job
# does not stop the others; the script exits 1 if any job failed. The health check runs
# only when RAKUB_BACKUP_DB_DSN (rakub_owner) is set.
set -u

case "${1:-}" in
  daily)
    jobs=(refresh_current prl_retirement attendance cleanup)
    if [ -n "${RAKUB_BACKUP_DB_DSN:-}" ]; then jobs+=(health); fi
    ;;
  monthly) jobs=(leave_accrual welfare_monthly loan_interest archive) ;;
  yearly)  jobs=(casual_year) ;;
  *) echo "usage: run_jobs.sh daily|monthly|yearly" >&2; exit 2 ;;
esac

cd /app/backend
failed=0
for job in "${jobs[@]}"; do
  echo "RUN      $job"
  if python -m app.jobs "$job"; then
    echo "DONE     $job"
  else
    echo "FAILED   $job"
    failed=1
  fi
done
exit "$failed"
