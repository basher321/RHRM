"""Spec 45: the old-dump reader and value mapping (no database; made-up values only)."""

from datetime import date
from pathlib import Path

from app.legacy import mapping as m
from app.legacy.dump import read_tables

DUMP = """# Host: test
CREATE TABLE `personal` (
  `emp_id` int(6) NOT NULL,
  `name_eng` varchar(100) NOT NULL,
  `dob` date NOT NULL,
  `hobby` varchar(150) NOT NULL,
  PRIMARY KEY (`emp_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8;
INSERT INTO `personal` VALUES (900001,'TEST O\\'NAME','1990-02-03','reading, music'),(900002,'',\
'0000-00-00',NULL);
CREATE TABLE `users` (
  `username` varchar(50) NOT NULL
) ENGINE=InnoDB;
INSERT INTO `users` VALUES ('never-read');
"""


def test_reader_unescapes_and_cleans(tmp_path: Path) -> None:
    f = tmp_path / "d.sql"
    f.write_text(DUMP, encoding="utf-8")
    rows = read_tables(f, ["personal"])
    assert "users" not in rows
    a, b = rows["personal"]
    assert a == {
        "emp_id": "900001",
        "name_eng": "TEST O'NAME",
        "dob": "1990-02-03",
        "hobby": "reading, music",
    }
    assert b["name_eng"] is None and b["dob"] is None and b["hobby"] is None


def test_value_mapping() -> None:
    assert (
        m.district_code("81") == "DS-81" and m.district_code("5") == "DS-05" and m.district_code("x") is None
    )
    assert m.blood("এB+") == "B+" and m.blood("Q") is None
    assert m.outsourcing_split("Security Guard (Outsourcing)") == ("Security Guard", True)
    assert m.STATUS[m.norm("Resign")] == ("resigned", None)
    assert m.pf_index("f-128") == ("F", "F-128") and m.pf_index("New") is None and m.pf_index("00") is None
    assert m.diploma_month("2023", "November") == date(2023, 11, 1) and m.diploma_month(None, "May") is None
    assert m.slug("Office Attendant (Outsourcing)") == "office_attendant_outsourcing"
    assert m.staff_category("General Manager", None) == "executive"
    assert m.staff_category("Driver", "ড্রাইভার") == "staff"
    assert m.cadre("Senior Programmer") == "ict" and m.cadre("Executive Engineer") == "engineering"


def test_education_mapping() -> None:
    assert m.exam_level("SSC", "1", "2") == "ssc"
    assert m.exam_level("BSS (Hons)", "3", "4") == "bachelor_hons"
    assert m.exam_level("BA (Pass)", "3", "2") == "bachelor_pass"
    assert m.exam_level("MBA", "4", "1") == "masters"
    assert m.passing_year("2009-2010", "2") == 2010
    assert m.passing_year("1999-00", "2") == 2000
    assert m.passing_year(None, "2013") == 2013
    assert m.passing_year(None, "2") is None  # no year in the old data: never guessed
    assert m.result("ssc", "4.75") == ("gpa", None, 475, 500)
    assert m.result("masters", "3.38") == ("cgpa", None, 338, 400)
    assert m.result("bachelor_pass", "2nd Class") == ("class", "2nd Class", None, None)
    assert m.result("ssc", "1st") == ("division", "1st", None, None)
    assert m.result("ssc", None) is None
    assert m.board_code("RAJSHAHI") == "rajshahi" and m.board_code("Jessore Board") == "jashore"
