"""Scheduled jobs (spec 42 B).

    python -m app.jobs <job_code> [--date YYYY-MM-DD] [--manual]
    python -m app.jobs --list

Every job takes a PostgreSQL advisory lock named after it (held by another run ->
'skipped'), checks its job_enabled_<code> parameter (off -> 'skipped'), records the run
with hr.job_start / hr.job_finish, and does its work in its own transaction with
app.user_id = svc_scheduler. Windows Task Scheduler starts the commands (see
backend/tools/register_tasks.ps1); administrators can also start a job from
POST /api/v1/ops/jobs/{job_code}/run.
"""
