"""Checks that the data files match the college loading plans."""

from scheduler.model import load_university
from scheduler.solver import build_meetings, time_options
from scheduler.validate import faculty_load_summary, validate

UNI = load_university()


def test_no_data_errors():
    errors = [i.message for i in validate(UNI) if i.level == "error"]
    assert errors == []


def test_counts():
    assert len(UNI.faculty) == 82             # CSBS 20, CILS 10, CBAPA 12, COE 20 (each with its Associate Dean), GE 14, RE 6
    ads = [f for f in UNI.faculty.values() if f.designation == "Associate Dean"]
    assert len(ads) == 4 and all(f.max_lu == 6 and f.class_cap == 2 and f.course_cap == 1 and f.prep_cap == 1 for f in ads)
    assert not any("GE Handler" in f.designation or "GE handler" in f.designation for f in UNI.faculty.values())
    assert len(UNI.programs) == 12
    assert {p.college for p in UNI.programs.values()} == {"CSBS", "CILS", "CBAPA", "COE"}
    # Campus Space Plan (final): 54 classrooms, 17 + 6 + 15 + 13 plus 3 shared overflow rooms
    rooms = {c: len(UNI.campus.pool(f"classrooms:{c}")) for c in ("CSBS", "CILS", "CBAPA", "COE")}
    assert rooms == {"CSBS": 17, "CILS": 6, "CBAPA": 15, "COE": 13}
    assert len(UNI.campus.pool("shared")) == 3
    assert set(UNI.campus.buildings) == {"DIW", "MAL", "KAT", "SIN", "LIW", "LIN", "SIP", "TIY", "YAM", "DUN", "GAB", "TAN"}
    assert [r.name for r in UNI.campus.rooms if r.pool == "lab:cisc_computer_lab"] == ["SIN 108", "SIN 201", "SIN 301"]
    assert all(len({d for d, _, _ in o.intervals}) == 2 for o in time_options(UNI, "double"))   # REL 403: two days


def test_loads_match_plan_summaries():
    # (faculty, semester) -> LU. The plans' loads, kept for the one section per year level that remains
    # (December 2026: Section B, track and major groups, and the removed programs dropped).
    expected = {
        ("CSBS-P5", 1): 12, ("CSBS-L4", 1): 12, ("CILS-T3", 1): 13, ("CILS-B4", 2): 18,
        ("CBAPA-B4", 1): 1, ("COE-S13", 1): 12, ("COE-S4", 1): 15,   # SEE 403 (TTL 2) counts as a lecture
        ("GE-G13", 1): 16, ("GE-G19", 2): 15,
    }
    for (key, sem), lu in expected.items():
        assert faculty_load_summary(UNI, sem)[key]["lu"] == lu, key


def test_time_frame_patterns():
    assert len([o for o in time_options(UNI, "lecture") if not o.exception]) == 8 + 5   # M1-M8 MWF, T1-T5 TTh
    assert len([o for o in time_options(UNI, "lab") if not o.exception]) == 4 * 3 + 3 * 2
    for o in time_options(UNI, "lecture") + time_options(UNI, "pe"):
        for day, start, end in o.intervals:   # nothing runs through lunch
            lunch = (690, 750) if day in ("Mon", "Wed", "Fri") else (720, 810)
            assert end <= lunch[0] or start >= lunch[1], o.label


def test_one_section_per_year_level():
    """December 2026: every program runs one block section a year, with no track or major groups."""
    assert len(UNI.sections) == 4 * len(UNI.programs)
    assert not any(s.track for s in UNI.sections.values())
    assert all(b == [""] for p in UNI.programs.values() for b in p.blocks.values())
    assert {"BSBA 3", "ABPsych 3", "BSEd-F 4"} <= set(UNI.sections)
    # Finance is the only BSBA major: its courses are part of the curriculum
    assert "FM 301" in [c for c, _ in UNI.programs["BSBA"].curriculum[(3, 1)]]
    assert not any(c.startswith(("MKT ", "BAN ")) for c in UNI.courses)


def test_every_class_has_meetings():
    for sem in (1, 2):
        ids = {m.klass.id for m in build_meetings(UNI.classes_for(sem))}
        for k in UNI.classes_for(sem):
            if k.course.kind != "field" or k.faculty:
                assert k.id in ids, (k.course.code, k.section.name)


def test_organization_chart_matches_faculty():
    """data/organization.yaml points only at real faculty, every college has its Associate Dean, and every GE
    Department teacher sits in one area."""
    import yaml
    from scheduler.model import DATA_DIR
    org = yaml.safe_load((DATA_DIR / "organization.yaml").read_text())
    keys = set(UNI.faculty)
    for code, unit in org["colleges"].items():
        f = UNI.faculty[unit["associate_dean"]["faculty"]]
        assert f.college == code and f.designation == "Associate Dean"
    assert UNI.faculty[org["ge"]["coordinator"]["faculty"]].college == "GE"
    in_areas = [k for a in org["ge"]["areas"] for k in a["faculty"]]
    ge = {k for k, f in UNI.faculty.items() if f.college == "GE"} - {org["ge"]["coordinator"]["faculty"]}
    assert sorted(in_areas) == sorted(ge)
    referenced = [s["faculty"] for u in org["support_units"] for s in u["staff"] if "faculty" in s]
    assert set(referenced) <= keys and set(org["faculty_emails"]) == keys
    assert "123456" not in (DATA_DIR / "organization.yaml").read_text()   # no passwords in the chart


def test_faculty_degrees_and_specializations():
    """Every faculty member has a highest degree; everyone from the loading plans also has a specialization."""
    # The Religious Education plan lists no degrees or specializations.
    plans = [f for f in UNI.faculty.values() if f.department != "Religious Education"]
    assert all(f.degree for f in plans)
    missing = [f.name for f in plans if not f.specialization and f.designation != "Associate Dean"]
    assert not missing, missing
    assert UNI.faculty["CSBS-R4"].specialization == "Criminalistics, photography, ballistics, questioned documents"


def test_religion_and_one_section_programs():
    """Every program takes the religion sequence; the final plans (four colleges) are in place."""
    rel = {"1-1": "REL 103A", "1-2": "REL 103B", "2-1": "REL 203A", "2-2": "REL 203B", "3-1": "REL 303A", "3-2": "REL 303B", "4-1": "REL 403"}
    for p in UNI.programs.values():
        for key, code in rel.items():
            y, s = map(int, key.split("-"))
            assert code in [c for c, _ in p.curriculum[(y, s)]], (p.code, code)
    assert UNI.courses["REL 403"].kind == "double" and UNI.courses["REL 103A"].kind == "uni"
    assert "ABC 2" in UNI.sections and "ABC 2A" not in UNI.sections
    for closed in ("BSCS", "ABEcon", "BSEntrep", "BSTHM", "ABPA", "BSSW", "BSEd-SS", "BSP"):
        assert closed not in UNI.programs
    assert UNI.programs["ABPsych"].name == "Bachelor of Arts in Psychology"
    assert UNI.programs["ABPS"].name == "Bachelor of Arts in Political Science"
    assert sorted(p for p in UNI.programs if p.startswith("BSEd")) == ["BSEd-E", "BSEd-F", "BSEd-M"]
    # MATH 350 is taught by Secondary Education and is not in the Education curricula
    assert UNI.courses["MATH 350"].housed_by == "Dept. of Secondary Education (COE)"
    assert not any(c == "MATH 350" for p in UNI.programs.values() if p.college == "COE" for v in p.curriculum.values() for c, _ in v)
    assert UNI.faculty["CSBS-R1"].name == "Dr. Ian P. Bonilla" and UNI.faculty["CSBS-R1"].designation == "Department Chair"
    assert UNI.faculty["CILS-AD"].department == "Information Technology"
    assert UNI.courses["PHIL 190"].also_taught_by == ("Political Science",)
    re = [f for f in UNI.faculty.values() if f.department == "Religious Education"]
    assert len(re) == 6 and UNI.faculty["RE-RE1"].max_lu == 15
    # class ids come from the semester, course and section, so they survive curriculum changes
    assert UNI.classes[1][0].id.startswith("S1-") and any(k.id == "S1-REL403-ABPsych4" for k in UNI.classes[1])
