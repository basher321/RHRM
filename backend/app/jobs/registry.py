"""The job list and default schedules (Asia/Dhaka), spec 42 B.

The schedule here is what backend/tools/register_tasks.ps1 creates in Windows Task
Scheduler and what GET /api/v1/ops/jobs shows as the next run; change both together.
"""

import datetime as dt
from dataclasses import dataclass
from typing import Literal

from app.jobs import definitions as d
from app.logging_setup import DHAKA


@dataclass(frozen=True, slots=True)
class Schedule:
    """daily at hh:mm; monthly on `day` at hh:mm; yearly on `month`/`day`; weekly on
    `weekday` (0 = Monday ... 6 = Sunday)."""

    every: Literal["daily", "weekly", "monthly", "yearly"]
    hour: int
    minute: int
    day: int = 1
    month: int = 1
    weekday: int = 6

    def describe(self) -> str:
        at = f"{self.hour:02d}:{self.minute:02d}"
        if self.every == "daily":
            return f"daily {at}"
        if self.every == "weekly":
            return f"{('Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun')[self.weekday]} {at}"
        if self.every == "monthly":
            return f"monthly day {self.day} {at}"
        return f"yearly {self.day:02d}/{self.month:02d} {at}"

    def _matches(self, day: dt.date) -> bool:
        if self.every == "daily":
            return True
        if self.every == "weekly":
            return day.weekday() == self.weekday
        if self.every == "monthly":
            return day.day == self.day
        return day.day == self.day and day.month == self.month

    def next_after(self, now: dt.datetime) -> dt.datetime:
        """The first scheduled time after `now` (any tz), in Asia/Dhaka."""
        local = now.astimezone(DHAKA)
        day = local.date()
        for _ in range(367 * 2):
            at = dt.datetime.combine(day, dt.time(self.hour, self.minute), DHAKA)
            if at > local and self._matches(day):
                return at
            day += dt.timedelta(days=1)
        raise ValueError("no scheduled time within two years")  # pragma: no cover


@dataclass(frozen=True, slots=True)
class JobDef:
    code: str
    title: str
    schedule: Schedule
    func: d.JobFunc


JOBS: dict[str, JobDef] = {
    job.code: job
    for job in (
        JobDef(
            "refresh_current", "Refresh current employee data", Schedule("daily", 0, 30), d.refresh_current
        ),
        JobDef("prl_retirement", "PRL and retirement status", Schedule("daily", 0, 40), d.prl_retirement),
        JobDef("attendance", "Process yesterday's attendance", Schedule("daily", 1, 0), d.attendance),
        JobDef("health", "Database health check", Schedule("daily", 1, 30), d.health),
        JobDef("cleanup", "Expired report files and stale sessions", Schedule("daily", 2, 0), d.cleanup),
        JobDef(
            "leave_accrual", "Leave accrual (previous month)", Schedule("monthly", 2, 30), d.leave_accrual
        ),
        JobDef(
            "welfare_monthly", "Welfare fund monthly payments", Schedule("monthly", 2, 45), d.welfare_monthly
        ),
        JobDef("loan_interest", "Loan interest (previous month)", Schedule("monthly", 3, 0), d.loan_interest),
        JobDef("casual_year", "Casual leave for the new year", Schedule("yearly", 3, 15), d.casual_year),
        JobDef("archive", "Archive old log rows", Schedule("monthly", 4, 0), d.archive),
    )
}

# The backup tool (python -m app.backup) is scheduled too, but records hr.backup_runs.
BACKUP_RUN = Schedule("daily", 23, 30)
BACKUP_VERIFY = Schedule("weekly", 5, 0, weekday=6)
