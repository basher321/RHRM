"""b451: Settings > Data Upload > Old HR system database. Upload starts a check (dry run,
nothing saved) in the background; the state shows counts and problems; the problem report
downloads; a file that is not the old dump fails; import is refused before a finished
check; organisation create is needed as well as employee_records create.
Only the check runs here (made-up values): an import would really save."""

from app.legacy.jobs import LegacyJobs
from tests.conftest import AuthEnv
from tests.test_b35_list_search import hr_headers

URL = "/api/v1/admin/legacy-import"

COLUMNS = (
    "emp_id name_eng name_ban father_name mother_name sp_name gender dob religion nationality marital"
    " bloodgroup homedistrict mobile_pr email_pr emergency_contact designation official_desig"
    " status_employee date_joinbank date_jobconfirm date_present date_retirement postingplace"
    " PrPostingBr PrPostingLoc prPostingZone PersonalFileNo pfno account_salary QuotaAvailed"
    " FreedomFighterSelf"
).split()


def dump(columns: list[str], values: list[str]) -> bytes:
    cols = ",\n".join(f"  `{c}` varchar(100) DEFAULT NULL" for c in columns)
    return (
        f"# Host: test\nCREATE TABLE `personal` (\n{cols}\n) ENGINE=InnoDB DEFAULT CHARSET=utf8;\n"
        f"INSERT INTO `personal` VALUES ({','.join(values)});\n"
    ).encode()


# A made-up person with only a number and a name: the check reports the missing fields.
DUMP = dump(COLUMNS, ["'990451'", "'B451 TEST PERSON'"] + ["NULL"] * (len(COLUMNS) - 2))


async def test_legacy_upload_check(auth_env: AuthEnv) -> None:
    client = auth_env.client
    only_staff = await hr_headers(auth_env, "b451_staff", {"employee_records": ("view", "create")})
    r = await client.post(URL, files={"file": ("id.sql", DUMP, "application/sql")}, headers=only_staff)
    assert r.status_code == 403, r.text

    hr = await hr_headers(
        auth_env, "b451_hr", {"employee_records": ("view", "create"), "organisation": ("view", "create")}
    )
    r = await client.post(URL, files={"file": ("id.sql", DUMP, "application/sql")}, headers=hr)
    assert r.status_code == 202, r.text
    job_id = r.json()["job_id"]
    assert r.json()["state"] == "checking" and r.json()["size"] == len(DUMP)

    r = await client.post(f"{URL}/{job_id}/commit", headers=hr)
    assert r.status_code == 409, r.text  # check still running

    jobs: LegacyJobs = auth_env.app.state.legacy_jobs
    jobs.wait()
    r = await client.get(f"{URL}/{job_id}", headers=hr)
    assert r.status_code == 200, r.text
    state = r.json()
    assert state["state"] == "checked", state
    assert not state["committed"] and state["problems"] >= 1
    assert "legacy_import_problems.csv" in state["reports"]
    assert any(s["table"] == "personal" for s in state["summary"])

    r = await client.get(f"{URL}/{job_id}/files/legacy_import_problems.csv", headers=hr)
    assert r.status_code == 200 and r.text.startswith("legacy_table,"), r.text
    assert "990451" in r.text

    r = await client.get(f"{URL}/{job_id}", headers=only_staff)
    assert r.status_code == 403

    r = await client.post(URL, files={"file": ("x.sql", b"SELECT 1;\n", "application/sql")}, headers=hr)
    assert r.status_code == 202, r.text
    jobs.wait()
    bad = r.json()["job_id"]
    r = await client.get(f"{URL}/{bad}", headers=hr)
    assert r.json()["state"] == "failed" and "not the old HR system" in r.json()["error"]
    r = await client.post(f"{URL}/{bad}/commit", headers=hr)
    assert r.status_code == 409

    short = dump(["emp_id", "name_eng"], ["'990452'", "'B451 SHORT'"])
    r = await client.post(URL, files={"file": ("y.sql", short, "application/sql")}, headers=hr)
    assert r.status_code == 202, r.text
    jobs.wait()
    r = await client.get(f"{URL}/{r.json()['job_id']}", headers=hr)
    assert r.json()["state"] == "failed" and "lacks the old system's column" in r.json()["error"]
