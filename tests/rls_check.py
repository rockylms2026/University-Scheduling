"""Checks the Supabase access rules against a local Postgres loaded with supabase/setup.sql.

Run: python tests/rls_check.py  (needs a local database "sched" loaded with tests/supabase_stub.sql,
then supabase/setup.sql)
"""
import json
import subprocess
import sys

DB = sys.argv[1] if len(sys.argv) > 1 else "sched"
failures = []


def psql(sql, as_email=None):
    pre = ""
    if as_email == "anon":
        pre = "set role anon;"
    elif as_email is not None:
        # Students sign in with their own login id: "student:<n>:<email>".
        sub = "00000000-0000-0000-0000-000000000001"
        if as_email.startswith("student:"):
            _, n, as_email = as_email.split(":", 2)
            sub = f"00000000-0000-0000-0000-{int(n):012d}"
        pre = (f"set role authenticated; set request.jwt.claims = '{json.dumps({'email': as_email, 'sub': sub})}';")
    r = subprocess.run(["su", "postgres", "-c", f"psql -X -q -At -v ON_ERROR_STOP=1 -d {DB}"], input=f"begin; {pre} {sql}; commit;",
                       capture_output=True, text=True)
    return r.returncode == 0, (r.stdout + r.stderr).strip()


def expect(label, ok_wanted, sql, who=None, contains=None):
    ok, out = psql(sql, who)
    good = ok == ok_wanted and (contains is None or contains in out)
    print(("PASS " if good else "FAIL ") + label + ("" if good else f"\n     -> {out[:300]}"))
    if not good:
        failures.append(label)
    return out


def one(sql):
    out = psql(sql)[1]
    return out.splitlines()[-1] if out else ""


def cls(where):
    return one(f"select id from classes where {where} order by id limit 1")


BSP = "program = 'ABPsych'"
psy_major = cls(f"{BSP} and not is_ge")
eco_major = cls("department = 'Communication' and not is_ge")
cisc_major = cls("college = 'CILS' and not is_ge")
own_ge = cls(f"{BSP} and course = 'PSYC 160'")                       # Psychology may teach it
gedept = cls(f"{BSP} and course = 'PE 101'")                         # GE Department
sed_own = cls("department = 'Secondary Education' and course = 'PSYC 160'")   # Secondary Education may teach it too
crim_psyc = cls("department = 'Criminology' and course = 'PSYC 160'")
entrep_gad = cls("department = 'Accountancy' and course = 'GAD 171'")
sed_teacher = one("select key from faculty where department = 'Secondary Education' order by key limit 1 offset 2")
eed_teacher = one("select key from faculty where department = 'Elementary Education' order by key limit 1 offset 1")
psy_teacher = one("select key from faculty where department = 'Psychology' order by key limit 1")
eco_teacher = one("select key from faculty where department = 'Communication' order by key limit 1")

ADMIN = "agbayanispencer@gmail.com"
# Every faculty member gets an account from setup (version 4). The checks below use their own staff rows.
expect("setup gives every faculty member an account", True, "select count(*) from staff where email like '%@laucv.edu' and role <> 'treasurer'", contains=one("select count(*) from faculty"))
expect("setup makes a Treasurer login", True, "select role from staff where email = 'treasurer@laucv.edu'", contains="treasurer")
expect("department chairs get the chair role", True, "select role || ' ' || department || ' ' || faculty_key from staff where email = 'rowenad@laucv.edu'", contains="chair Psychology CSBS-P1")
expect("associate deans, coordinators and teachers get theirs", True,
       "select string_agg(role, ',' order by email) from staff where email in ('marissap@laucv.edu', 'marial@laucv.edu', 'elijahs@laucv.edu', 'angelicat@laucv.edu')",
       contains="teacher,re_coordinator,ge_coordinator,associate_dean")
psql("delete from staff where email like '%@laucv.edu'")
psql("""insert into staff (email, full_name, role, college, department) values
  ('chair.psy@u.edu','Chair Psychology','chair','CSBS','Psychology'),
  ('chair.eco@u.edu','Chair Communication','chair','CSBS','Communication'),
  ('chair.sed@u.edu','Chair Secondary Education','chair','COE','Secondary Education'),
  ('chair.eed@u.edu','Chair Elementary Education','chair','COE','Elementary Education'),
  ('adean.coe@u.edu','Assoc Dean COE','associate_dean','COE',null),
  ('chair.crim@u.edu','Chair Criminology','chair','CSBS','Criminology'),
  ('chair.entrep@u.edu','Chair Accountancy','chair','CBAPA','Accountancy'),
  ('adean.cbapa@u.edu','Assoc Dean CBAPA','associate_dean','CBAPA',null),
  ('adean.css@u.edu','Assoc Dean CSBS','associate_dean','CSBS',null),
  ('adean.cisc@u.edu','Assoc Dean CILS','associate_dean','CILS',null),
  ('ge@u.edu','GE Coordinator','ge_coordinator',null,null),
  ('re@u.edu','Religious Education Coordinator','re_coordinator',null,null),
  ('dean@u.edu','Dean','dean',null,null) on conflict do nothing;
  update settings set ge_open=false where id=1;
  delete from bookings where class_id in (select id from classes where department in ('Psychology','Secondary Education','Elementary Education','Criminology','Accountancy'));
  delete from teacher_changes where class_id in (select id from classes where department in ('Psychology','Secondary Education','Elementary Education','Criminology','Accountancy'));
  delete from bookings where class_id in (select id from classes where house_dept = 'Religious Education');
  delete from teacher_changes where class_id in (select id from classes where house_dept = 'Religious Education');
  delete from ge_requests; delete from ge_decisions; delete from submissions;""")


def bk(cid, pat="M3 MWF"):
    return (f"insert into bookings (class_id, part, sem, pattern, room) values ('{cid}', 'Lec', 1, '{pat}', 'DIW 301') "
            "on conflict (class_id, part) do update set pattern = excluded.pattern")


def tc(cid, t):
    return (f"insert into teacher_changes (class_id, sem, teacher) values ('{cid}', 1, '{t}') "
            "on conflict (class_id) do update set teacher = excluded.teacher")


def book_own_ge(dept):
    return (f"insert into bookings (class_id, part, sem, pattern) select id, 'Lec', 1, 'M1 MWF' from classes "
            f"where department = '{dept}' and class_kind(id) = 'own' on conflict do nothing")


expect("anon cannot read", False, "set role anon; select count(*) from bookings")
expect("unknown account sees nothing", True, "select count(*) from bookings", "stranger@x.com", contains="0")
expect("unknown account cannot book", False, bk(psy_major), "stranger@x.com")
expect("cannot read reference data without a role", True, "select count(*) from faculty", "stranger@x.com", contains="0")

# Teaching lists and kinds
expect("Secondary Education may teach PSYC 160, Elementary Education GAD 171", True,
       "select may_teach('PSYC 160','Secondary Education') and may_teach('GAD 171','Elementary Education')", ADMIN, contains="t")
expect("kinds are right", True,
       f"select class_kind('{psy_major}')||' '||class_kind('{own_ge}')||' '||class_kind('{sed_own}')||' '||class_kind('{crim_psyc}')||' '||class_kind('{gedept}')",
       ADMIN, contains="major own own borrowed gedept")
expect("chair cannot change the teaching lists", True,
       "update ge_teachers set allowed = false where course = 'PSYC 160'; select count(*) from ge_teachers where not allowed", "chair.psy@u.edu", contains="0")

# Chairs: majors
expect("chair books own department major", True, bk(psy_major), "chair.psy@u.edu")
expect("chair cannot book another department", False, bk(eco_major), "chair.psy@u.edu")
expect("chair assigns own faculty to a major", True, tc(psy_major, psy_teacher), "chair.psy@u.edu")
expect("chair cannot assign other department faculty", False, tc(psy_major, eco_teacher), "chair.psy@u.edu")
expect("stamp records who booked", True, f"select updated_by from bookings where class_id='{psy_major}'", "chair.psy@u.edu", contains="chair.psy@u.edu")

# Own GE: a department that may teach the course, for its own sections
expect("Psychology books its own PSYC 160", True, bk(own_ge, "M2 MWF") + "; " + tc(own_ge, psy_teacher), "chair.psy@u.edu")
expect("Secondary Education books PSYC 160 for its own sections", True, bk(sed_own, "M1 MWF") + "; " + tc(sed_own, sed_teacher), "chair.sed@u.edu")
expect("own GE needs no approval", True, f"select needs_approval('{sed_own}')", ADMIN, contains="f")
expect("Psychology chair cannot book Secondary Education sections", False, bk(sed_own, "M2 MWF"), "chair.psy@u.edu")

# Borrowing: Criminology cannot teach PSYC 160, so it books it with an instructor of a submitted department
def bb(cid, d, t, pat="T1 TTh"):
    return f"select book_borrowed('{cid}', 'Lec', '{pat}', 'KAT 301', '{d}', {('null' if t is None else repr(t))})"


expect("a borrowed class cannot be booked without an instructor", False, bk(crim_psyc, "T1 TTh"), "chair.crim@u.edu")
expect("Criminology must book its own GE classes first", False, bb(crim_psyc, "Psychology", psy_teacher), "chair.crim@u.edu")
expect("Criminology books its own GE classes", True, book_own_ge("Criminology") + "; select own_ge_left('Criminology')", "chair.crim@u.edu", contains="0")
expect("cannot book from a department that does not teach it", False, bb(crim_psyc, "Accountancy", psy_teacher), "chair.crim@u.edu")
expect("cannot book from Psychology before it submits", False, bb(crim_psyc, "Psychology", psy_teacher), "chair.crim@u.edu", contains="not submitted")
expect("Psychology books its own GE classes", True, book_own_ge("Psychology") + "; select own_ge_left('Psychology')", "chair.psy@u.edu", contains="0")
psql("insert into submissions (department, college, complete) values ('Psychology','CSBS',true) on conflict do nothing")
expect("cannot book without naming an instructor", False, bb(crim_psyc, "Psychology", None), "chair.crim@u.edu")
expect("cannot name an instructor of another department", False, bb(crim_psyc, "Psychology", sed_teacher), "chair.crim@u.edu")
expect("Criminology books PSYC 160 with a Psychology instructor", True,
       bb(crim_psyc, "Psychology", psy_teacher) + f"; select class_teacher('{crim_psyc}')||' '||class_schedule('{crim_psyc}')", "chair.crim@u.edu", contains=f"{psy_teacher} Lec:T1 TTh")
expect("the instructor is held while it waits", True, f"select needs_approval('{crim_psyc}') and class_teacher('{crim_psyc}') is not null", ADMIN, contains="t")
expect("Criminology cannot change its teacher directly", False, tc(crim_psyc, psy_teacher), "chair.crim@u.edu")
expect("Secondary Education chair cannot answer for Psychology", False, f"select decide_ge('{crim_psyc}','approve')", "chair.sed@u.edu")
expect("CSBS associate dean is not the one to answer (same college)", False, f"select decide_ge('{crim_psyc}','approve')", "adean.css@u.edu")
expect("Psychology cannot swap in a Secondary Education teacher", False, f"select decide_ge('{crim_psyc}','approve',null,'{sed_teacher}')", "chair.psy@u.edu")
expect("Psychology chair approves", True,
       f"select decide_ge('{crim_psyc}','approve'); select class_teacher('{crim_psyc}')||' '||approved_by from ge_decisions where class_id='{crim_psyc}'",
       "chair.psy@u.edu", contains=f"{psy_teacher} chair.psy@u.edu")
expect("Criminology books a new time", True, bb(crim_psyc, "Psychology", psy_teacher, "T2 TTh"), "chair.crim@u.edu")
expect("Psychology rejects it with a reason", True, f"select decide_ge('{crim_psyc}','reject','Thesis defense then')", "chair.psy@u.edu", contains="rejected")
expect("the rejection released the booking and the instructor", True,
       f"select (select count(*) from bookings where class_id='{crim_psyc}')||' '||coalesce(class_teacher('{crim_psyc}'),'none')||' '||(select note from ge_decisions where class_id='{crim_psyc}')",
       ADMIN, contains="0 none Thesis defense then")
# Another college lends: Secondary Education (COE) answers through the COE associate dean
psql(book_own_ge("Secondary Education"))
psql("insert into submissions (department, college, complete) values ('Secondary Education','COE',true) on conflict do nothing")
expect("Criminology books a Secondary Education instructor instead", True, bb(crim_psyc, "Secondary Education", sed_teacher), "chair.crim@u.edu", contains="booked")
expect("the COE associate dean answers (another college)", True, f"select can_decide('{crim_psyc}')", "adean.coe@u.edu", contains="t")
expect("the Secondary Education chair does not (another college)", True, f"select can_decide('{crim_psyc}')", "chair.sed@u.edu", contains="f")
expect("Criminology releases it", True, f"select unbook_borrowed('{crim_psyc}'); select count(*) from bookings where class_id='{crim_psyc}'", "chair.crim@u.edu", contains="0")
expect("Criminology asks for an instructor without booking", True,
       f"select ask_instructor('{crim_psyc}','Psychology','Nobody free at our times'); select department from instructor_requests where class_id='{crim_psyc}'", "chair.crim@u.edu", contains="Psychology")
expect("the Psychology chair closes it", True, f"select close_instructor_request('{crim_psyc}')", "chair.psy@u.edu", contains="closed")
expect("another chair cannot close requests", False, f"select ask_instructor('{crim_psyc}','Psychology'); select close_instructor_request('{crim_psyc}')", "chair.eco@u.edu")

# Another college: Accountancy (CBAPA) books an Elementary Education (COE) instructor for GAD 171
psql(book_own_ge("Accountancy"))
psql(book_own_ge("Elementary Education"))
psql("insert into submissions (department, college, complete) values ('Elementary Education','COE',true) on conflict do nothing")
expect("Accountancy books an Elementary Education instructor", True, bb(entrep_gad, "Elementary Education", eed_teacher, "T3 TTh"), "chair.entrep@u.edu", contains="booked")
expect("the COE associate dean answers", True, f"select can_decide('{entrep_gad}')", "adean.coe@u.edu", contains="t")
expect("the Elementary Education chair does not", True, f"select can_decide('{entrep_gad}')", "chair.eed@u.edu", contains="f")
expect("requests cannot be written directly", False, f"insert into ge_requests (class_id, department, college) values ('{entrep_gad}','Psychology','CSBS')", "chair.entrep@u.edu")
expect("answers cannot be written directly", False, "update ge_decisions set approved_by='me'", "chair.eed@u.edu")

# The registrar edits the teaching lists
expect("registrar removes a department from a list", True,
       "update ge_teachers set allowed = false where course = 'GAD 171' and department = 'Elementary Education'; select may_teach('GAD 171','Elementary Education')", ADMIN, contains="f")
psql("update ge_teachers set allowed = true")

# Submitting a department schedule
expect("Psychology still has incomplete classes", True, "select dept_missing('Psychology') > 0", ADMIN, contains="t")
expect("an incomplete schedule cannot be submitted", False, "select submit_schedule('Psychology')", "chair.psy@u.edu", contains="unscheduled")
expect("another chair cannot submit Psychology", False, "select submit_schedule('Psychology')", "chair.eco@u.edu")
expect("submissions cannot be written directly", False, "insert into submissions (department, college, complete) values ('Psychology','CSBS',true)", "chair.psy@u.edu")

# Associate deans book their own college
expect("associate dean books own college major", True, bk(eco_major), "adean.css@u.edu")
expect("associate dean cannot book other college", False, bk(cisc_major), "adean.css@u.edu")

# GE Coordinator: GE Department courses, last
# PHIL 190 is a GE Department course that Political Science may also teach to its own sections.
pols_phil = cls("course = 'PHIL 190' and department = 'Political Science'")
psy_phil = cls("course = 'PHIL 190' and department = 'Psychology'")
expect("PHIL 190 of AB Political Science is its own class", True, f"select class_kind('{pols_phil}')", ADMIN, contains="own")
expect("PHIL 190 of AB Psychology stays with the GE Department", True, f"select class_kind('{psy_phil}')", ADMIN, contains="gedept")
psql("insert into staff (email, full_name, role, college, department) values ('chair.pols@u.edu','Chair Political Science','chair','CSBS','Political Science') on conflict do nothing")
expect("Political Science chair books its PHIL 190 before GE opens", True, bk(pols_phil, "M5 MWF"), "chair.pols@u.edu")
expect("GE Coordinator cannot book the Political Science PHIL 190", False, bk(pols_phil, "M6 MWF"), "ge@u.edu")
expect("Political Science chair cannot book PHIL 190 of AB Psychology", False, bk(psy_phil, "M5 MWF"), "chair.pols@u.edu")
psql(f"delete from bookings where class_id = '{pols_phil}'")
rel = cls("course = 'REL 103A' and section = 'ABPsych 1'")
expect("REL 103A is a Religious Education class", True, f"select class_kind('{rel}')", ADMIN, contains="reldept")
expect("Religious Education Coordinator blocked until opened", False, bk(rel), "re@u.edu")
expect("GE Coordinator blocked until opened", False, bk(gedept), "ge@u.edu")
expect("chair cannot open GE", True, "update settings set ge_open=true where id=1; select ge_open from settings", "chair.psy@u.edu", contains="f")
expect("chair cannot book a GE Department course", False, bk(gedept), "chair.psy@u.edu")
expect("registrar opens GE Department scheduling", True, "update settings set ge_open=true where id=1", ADMIN)
expect("GE Coordinator books GE Department course", True, bk(gedept, "M7 MWF"), "ge@u.edu")
expect("GE Department course needs no approval", True, f"select needs_approval('{gedept}')", "ge@u.edu", contains="f")
expect("GE Coordinator cannot book department-held GE", False, bk(own_ge), "ge@u.edu")
expect("GE Coordinator cannot book majors", False, bk(psy_major, "M4 MWF"), "ge@u.edu")
expect("Religious Education Coordinator books a religion class", True, bk(rel, "M8 MWF"), "re@u.edu")
expect("religion class needs no approval", True, f"select needs_approval('{rel}')", "re@u.edu", contains="f")
expect("Religious Education Coordinator picks a religion teacher", True, tc(rel, "RE-RE2"), "re@u.edu")
expect("Religious Education Coordinator cannot pick another department's teacher", False, tc(rel, "CSBS-P1"), "re@u.edu")
expect("Religious Education Coordinator cannot book GE Department courses", False, bk(gedept, "M2 MWF"), "re@u.edu")
expect("Religious Education Coordinator cannot book majors", False, bk(psy_major, "M5 MWF"), "re@u.edu")
expect("GE Coordinator cannot book religion classes", False, bk(rel, "M6 MWF"), "ge@u.edu")
expect("chair cannot book religion classes", False, bk(rel, "M6 MWF"), "chair.psy@u.edu")
expect("dean books anything", True, bk(cisc_major), "dean@u.edu")

# Admin
expect("chair cannot publish", False, "select publish_schedule()", "chair.psy@u.edu")
expect("registrar publishes", True, "select publish_schedule()", ADMIN)
expect("chair cannot add staff", False, "insert into staff (email, role) values ('x@u.edu','dean')", "chair.psy@u.edu")
expect("chair cannot raise own role", True, "update staff set role='dean' where email='chair.psy@u.edu'; select role from staff where email='chair.psy@u.edu'",
       "chair.psy@u.edu", contains="chair")
# Associate Deans teach too: their department chair may assign them, and so may they themselves.
expect("Psychology chair assigns the CSBS Associate Dean", True, tc(psy_major, "CSBS-AD"), "chair.psy@u.edu")
expect("CSBS Associate Dean assigns their own class", True, tc(psy_major, "CSBS-AD"), "adean.css@u.edu")
expect("Communication chair cannot assign the CSBS Associate Dean", False, tc(eco_major, "CSBS-AD"), "chair.eco@u.edu")
psql(f"delete from teacher_changes where class_id = '{psy_major}'")

# Specializations: typed by the Registrar or the Dean only, and nothing else of a faculty row.
fac = one("select key from faculty where department = 'Psychology' order by key limit 1")
expect("registrar types a specialization", True, f"update faculty set specialization = 'Clinical Psychology' where key = '{fac}' returning key", ADMIN, contains=fac)
expect("chair cannot type a specialization", True, f"update faculty set specialization = 'X' where key = '{fac}' returning key", "chair.psy@u.edu")
expect("the chair's change did not apply", True, f"select specialization from faculty where key = '{fac}'", contains="Clinical Psychology")
expect("nobody renames faculty from the page", False, f"update faculty set name = 'X' where key = '{fac}'", ADMIN)
expect("registrar adds staff", True, "insert into staff (email, full_name, role) values ('new@u.edu','New','dean') on conflict do nothing", ADMIN)

# Teachers: a login linked to a faculty record. They read the timetable and change nothing.
psy_fac = one("select key from faculty where department = 'Psychology' order by key limit 1 offset 3")
other_fac = one("select key from faculty where department = 'Communication' order by key limit 1 offset 1")
expect("registrar adds a teacher linked to a faculty record", True,
       f"insert into staff (email, full_name, role, faculty_key) values ('teacher.psy@u.edu','Teacher','teacher','{psy_fac}') "
       "on conflict (email) do update set role = excluded.role, faculty_key = excluded.faculty_key returning faculty_key", ADMIN, contains=psy_fac)
expect("one login per faculty record", False,
       f"insert into staff (email, full_name, role, faculty_key) values ('teacher.two@u.edu','Two','teacher','{psy_fac}')", ADMIN)
expect("teacher reads their own faculty key", True, "select my_faculty_key()", "teacher.psy@u.edu", contains=psy_fac)
expect("teacher reads the timetable", True, "select count(*) > 0 from classes", "teacher.psy@u.edu", contains="t")
expect("teacher reads only their own staff row", True, "select count(*) from staff", "teacher.psy@u.edu", contains="1")
expect("teacher does not read requests or submissions", True,
       "select (select count(*) from submissions) + (select count(*) from ge_requests) + (select count(*) from ge_decisions) + (select count(*) from instructor_requests)",
       "teacher.psy@u.edu", contains="0")
expect("chair still reads submissions", True, "select count(*) > 0 from submissions", "chair.psy@u.edu", contains="t")
expect("teacher cannot book a class", False, bk(psy_major), "teacher.psy@u.edu")
expect("teacher cannot assign a teacher", False, tc(psy_major, psy_fac), "teacher.psy@u.edu")
expect("teacher cannot remove a booking", True,
       "with d as (delete from bookings where class_id in (select id from classes where department = 'Psychology') returning 1) select count(*) from d",
       "teacher.psy@u.edu", contains="0")
expect("the teacher's delete removed nothing", True, "select count(*) > 0 from bookings where class_id in (select id from classes where department = 'Psychology')", contains="t")
expect("teacher cannot relink themselves", True,
       f"with u as (update staff set faculty_key = '{other_fac}', role = 'dean' where email = 'teacher.psy@u.edu' returning 1) select count(*) from u",
       "teacher.psy@u.edu", contains="0")
expect("the teacher's own row is unchanged", True, "select role || ' ' || faculty_key from staff where email = 'teacher.psy@u.edu'", contains=f"teacher {psy_fac}")
expect("teacher cannot submit a schedule", False, "select submit_schedule('Psychology')", "teacher.psy@u.edu")
expect("teacher cannot publish", False, "select publish_schedule()", "teacher.psy@u.edu")
expect("teacher cannot change settings", True, "with u as (update settings set ge_open = not ge_open where id = 1 returning 1) select count(*) from u",
       "teacher.psy@u.edu", contains="0")
expect("teacher cannot type a specialization", True,
       f"with u as (update faculty set specialization = 'X' where key = '{psy_fac}' returning 1) select count(*) from u", "teacher.psy@u.edu", contains="0")
expect("a chair can also be linked to a faculty record", True,
       f"update staff set faculty_key = '{other_fac}' where email = 'chair.eco@u.edu' returning faculty_key", ADMIN, contains=other_fac)
# ---------- students: sign-up, approval by the chair and then the Registrar, enrollment ----------
A, B, C, D = "student:101:ana@mail.com", "student:102:ben@mail.com", "student:103:cara@mail.com", "student:104:dan@mail.com"
UID = lambda w: f"00000000-0000-0000-0000-{int(w.split(':')[1]):012d}"
def reg(program, year, sno="null", mobile="09171234567", last="Cruz"):
    return (f"select register_student('{last}','Ana','Reyes','Female','2005-03-14','{mobile}','Tuguegarao City, Cagayan',"
            f"'{program}',{year},{sno})")
psql("delete from enrollments; delete from students")
sec = "ABPsych 3"
n_classes = one(f"select count(*) from classes where section = '{sec}'")
expect("anyone sees which sections are full before signing in", True, "select portal_info() ->> 'school_year'", "anon", contains="2026")
expect("anyone else cannot read students", False, "select count(*) from students", "anon")
expect("a student registers", True, reg("ABPsych", 3), A, contains="pending")
expect("a wrong mobile number is refused", False, reg("ABPsych", 3, mobile="12345"), B, contains="mobile")
expect("a program that does not exist is refused", False, reg("BSXYZ", 1), B, contains="program")
expect("a staff email cannot register as a student", False, reg("ABPsych", 1), "chair.psy@u.edu", contains="staff")
expect("a continuing student registers with their number", True, reg("ABPsych", 3, "'2024-00007'", last="Bautista"), B, contains="pending")
expect("a number already taken is refused", False, reg("ABPsych", 2, "'2024-00007'"), C, contains="already registered")
expect("a badly typed number is refused", False, reg("ABPsych", 2, "'24-7'"), C, contains="like 2024-00123")
expect("a student reads only their own record", True, "select count(*) || ' ' || min(last_name) from students", A, contains="1 Cruz")
expect("a student cannot approve themselves", False, "update students set status = 'approved'", A, contains="permission denied")
expect("a student cannot add a record directly", False,
       f"insert into students (user_id, email, last_name, first_name, sex, birthdate, mobile, address, program, year_level, section, college, department) "
       f"values ('{UID(D)}','dan@mail.com','X','Y','Male','2004-01-01','09171234567','X','ABPsych',1,'ABPsych 1','CSBS','Psychology')", D)
expect("a student cannot approve through the review function", False, f"select review_student('{UID(A)}','approve')", A)
expect("a student reads no timetable or staff before approval", True,
       "select (select count(*) from classes) + (select count(*) from staff) + (select count(*) from bookings)", A, contains="0")
expect("the Psychology chair sees the registrations of Psychology", True, "select count(*) from students", "chair.psy@u.edu", contains="2")
expect("the Communication chair sees none of them", True, "select count(*) from students", "chair.eco@u.edu", contains="0")
expect("the CSBS associate dean sees them", True, "select count(*) from students", "adean.css@u.edu", contains="2")
expect("the Communication chair cannot approve a Psychology student", False, f"select review_student('{UID(A)}','approve')", "chair.eco@u.edu")
expect("the associate dean does not approve registrations", False, f"select review_student('{UID(A)}','approve')", "adean.css@u.edu")
expect("the Psychology chair approves first", True, f"select review_student('{UID(A)}','approve')", "chair.psy@u.edu", contains="chair_ok")
expect("the chair cannot approve twice", False, f"select review_student('{UID(A)}','approve')", "chair.psy@u.edu", contains="Registrar")
expect("the chair cannot give the final approval", True, f"select status from students where user_id = '{UID(A)}'", contains="chair_ok")
expect("sending back needs a reason", False, f"select review_student('{UID(B)}','reject')", "chair.psy@u.edu", contains="why")
expect("the chair sends one back with a reason", True, f"select review_student('{UID(B)}','reject','Please use your full middle name')", "chair.psy@u.edu", contains="rejected")
expect("the student sees the reason", True, "select status || ': ' || note from students", B, contains="rejected: Please use your full middle name")
expect("the student corrects it and sends it again", True, reg("ABPsych", 3, "'2024-00007'", last="Bautista"), B, contains="pending")
expect("the Registrar approves and a new student gets the next number", True,
       f"select review_student('{UID(A)}','approve'); select student_no || ' ' || status from students where user_id = '{UID(A)}'", ADMIN, contains="2026-00001 approved")
expect("the approved student is enrolled in every class of the section", True,
       f"select count(*) from enrollments where user_id = '{UID(A)}'", contains=n_classes)
expect("the Registrar may approve one the chair has not seen, and a continuing student keeps their number", True,
       f"select review_student('{UID(B)}','approve'); select student_no from students where user_id = '{UID(B)}'", ADMIN, contains="2024-00007")
expect("an approved registration cannot be changed by the student", False, reg("ABPsych", 2), A, contains="already registered")
expect("a student reads their own classes only", True, "select count(*) from classes", A, contains=n_classes)
expect("a student reads their own enrollments only", True, "select count(distinct user_id) || ' ' || count(*) from enrollments", A, contains=f"1 {n_classes}")
expect("the portal gives a student their classes with instructor and chair", True,
       "select jsonb_array_length(my_portal() -> 'classes') || ' ' || (my_portal() -> 'chair' ->> 'email')", A, contains=f"{n_classes} chair.psy@u.edu")
expect("the portal gives nothing to a student who is not approved", True, "select coalesce(my_portal()::text, 'none')", C, contains="none")
expect("a student still reads no staff or bookings", True, "select (select count(*) from staff) + (select count(*) from bookings)", A, contains="0")
cls_a = one(f"select id from classes where section = '{sec}' and not is_ge order by id limit 1")
psql(f"insert into teacher_changes (class_id, sem, teacher) values ('{cls_a}', 1, '{psy_fac}') on conflict (class_id) do update set teacher = excluded.teacher")
expect("a teacher reads the students of the classes they teach", True, "select count(*) from students", "teacher.psy@u.edu", contains="2")
expect("a teacher reads the enrollments of their own classes only", True, "select count(distinct class_id) from enrollments", "teacher.psy@u.edu", contains="1")
expect("a teacher sees the size of their own class only", True, "select count(*) || ' ' || max(students) from class_sizes()", "teacher.psy@u.edu", contains="1 2")
expect("a chair sees the size of every class", True, "select count(*) from class_sizes()", "chair.eco@u.edu", contains=n_classes)
expect("a student sees no class sizes", True, "select count(*) from class_sizes()", A, contains="0")
psql(f"delete from teacher_changes where class_id = '{cls_a}'")
expect("a teacher no longer reads them once the class is given to someone else", True, "select count(*) from students", "teacher.psy@u.edu", contains="0")
expect("a teacher cannot approve registrations", False, f"select review_student('{UID(C)}','approve')", "teacher.psy@u.edu")
# A full section: 50 approved students.
psql("""insert into students (user_id, email, student_no, last_name, first_name, sex, birthdate, mobile, address, program, year_level,
  section, college, department, status) select ('00000000-0000-0000-0001-' || lpad(g::text, 12, '0'))::uuid, 'full' || g || '@mail.com',
  '2026-1' || lpad(g::text, 4, '0'), 'Full', 'S' || g, 'Male', '2006-01-01', '09170000000', 'X', 'ABC', 1, 'ABC 1', 'CSBS', 'Communication', 'approved'
  from generate_series(1, 50) g""")
expect("a full section shows as full on the sign-up form", True, "select portal_info() -> 'full'", "anon", contains="ABC 1")
expect("nobody can register for a full section", False, reg("ABC", 1), C, contains="full")
expect("another section is still open", True, reg("ABC", 2), C, contains="pending")
psql(f"update students set section = 'ABC 1', year_level = 1 where user_id = '{UID(C)}'")
expect("the Registrar cannot approve a 51st student", False, f"select review_student('{UID(C)}','approve')", ADMIN, contains="50")
# Exams: visits to the Office of the Treasurer and payments.
T = "treasurer@u.edu"
psql("insert into staff (email, full_name, role) values ('treasurer@u.edu', 'Treasurer', 'treasurer')")
D0 = "ph_today()"
# The next three days that are not Sundays (the office is closed on Sundays).
D1, D2, D3 = [f"'{d}'::date" for d in one("select string_agg(d::date::text, ' ' order by d) from (select d from generate_series(ph_today() + 1, ph_today() + 9, interval '1 day') d where extract(isodow from d) <> 7 order by d limit 3) x").split()]
# Exam dates first, then the visit days before each exam. D3 is closed for a holiday.
expect("a chair cannot set exam dates", False, "select set_exam_dates('prelim', ph_today() + 60, ph_today() + 62)", "chair.psy@u.edu")
expect("the Treasurer cannot set exam dates", False, "select set_exam_dates('prelim', ph_today() + 60, ph_today() + 62)", T)
expect("the last exam day cannot come before the first", False, "select set_exam_dates('prelim', ph_today() + 62, ph_today() + 60)", ADMIN, contains="before")
expect("the Registrar sets the dates of all three exams", True,
       "select set_exam_dates('prelim', ph_today() + 60, ph_today() + 62); select set_exam_dates('midterm', ph_today() + 100, ph_today() + 102); "
       "select set_exam_dates('finals', ph_today() + 140, ph_today() + 142); select count(*) from exam_periods where exam_start is not null", ADMIN, contains="3")
win = f"set_visit_window('prelim', {D0}, {D0} + 30, array[{D3}])"
expect("the Treasurer cannot open visit days", False, f"select {win}", T)
expect("visit days must end before the exam", False, "select set_visit_window('prelim', ph_today(), ph_today() + 61, null)", ADMIN, contains="before the first exam day")
expect("the Registrar opens the Prelim visit days, months before the exam", True,
       f"select {win}; select visit_from = ph_today() from exam_periods where period = 'prelim'", ADMIN, contains="t")
expect("and the Finals visit days", True, "select set_visit_window('finals', ph_today() + 110, ph_today() + 139, null); select count(*) from exam_periods where visit_from is not null", ADMIN, contains="2")
expect("a closed day is kept", True, f"select count(*) from visit_closed where day = {D3}", ADMIN, contains="1")
expect("a student who is not enrolled cannot book", False, f"select book_visit('prelim', {D1}, 'am')", C)
expect("a student cannot book today", False, f"select book_visit('prelim', {D0}, 'am')", A, contains="one day ahead")
expect("a student cannot book a closed day", False, f"select book_visit('prelim', {D3}, 'am')", A, contains="not open")
expect("a student cannot book the Midterm before its days open", False, f"select book_visit('midterm', {D1}, 'am')", A, contains="not open")
expect("a student cannot book a Prelim visit on a Finals day", False, "select book_visit('prelim', ph_today() + 115, 'am')", A, contains="not open")
expect("a student cannot book a Sunday", False,
       "select book_visit('prelim', (select d::date from generate_series(ph_today() + 1, ph_today() + 7, interval '1 day') d where extract(isodow from d) = 7), 'am')", A, contains="not open")
expect("an enrolled student books a morning visit for the Prelim", True,
       f"select book_visit('prelim', {D1}, 'am'); select half from visits where user_id = '{UID(A)}'", A, contains="am")
expect("the student moves their visit", True,
       f"select book_visit('prelim', {D2}, 'pm'); select (day = {D2}) || half from visits where user_id = '{UID(A)}'", A, contains="truepm")
expect("and books the Finals separately", True,
       "select book_visit('finals', (select min(d)::date from generate_series(ph_today() + 110, ph_today() + 120, interval '1 day') d where extract(isodow from d) <> 7), 'am'); "
       f"select count(*) from visits where user_id = '{UID(A)}'", A, contains="2")
expect("the portal shows three exams, each with its own visit and days", True,
       "select jsonb_array_length(my_exams() -> 'exams') || ' ' || (my_exams() -> 'exams' -> 0 ->> 'period') || ' ' || (my_exams() -> 'exams' -> 0 -> 'visit' ->> 'half') || ' ' || "
       f"(select d ->> 'pm' from jsonb_array_elements(my_exams() -> 'exams' -> 0 -> 'days') d where (d ->> 'day')::date = {D2}) || ' ' || (my_exams() -> 'exams' -> 2 -> 'visit' ->> 'half')",
       A, contains="3 prelim pm 25 am")
expect("the portal leaves out the closed day", True,
       f"select count(*) from jsonb_array_elements(my_exams() -> 'exams' -> 0 -> 'days') d where (d ->> 'day')::date = {D3}", A, contains="0")
psql(f"""insert into visits (user_id, period, day, half) select ('00000000-0000-0000-0001-' || lpad(g::text, 12, '0'))::uuid, 'prelim', {D1}, 'am'
  from generate_series(1, 25) g""")
expect("a half day takes 25 students at most", False, f"select book_visit('prelim', {D1}, 'am')", A, contains="full")
expect("the afternoon of the same day is still open", True, f"select book_visit('prelim', {D1}, 'pm')", A)
expect("a student reads only their own visits", True, "select count(*) from visits", A, contains="2")
expect("a chair reads no visits", True, "select count(*) from visits", "chair.psy@u.edu", contains="0")
expect("the Treasurer reads every visit", True, "select count(*) from visits", T, contains="27")
expect("the Treasurer reads enrolled students", True, "select count(*) > 0 from students where status = 'approved'", T, contains="t")
expect("the Treasurer reads no student who is waiting", True, "select count(*) from students where status <> 'approved'", T, contains="0")
expect("the Treasurer is not a scheduler", True, "select count(*) from ge_requests", T, contains="0")
expect("a student cannot mark themselves paid", False, f"select mark_paid('{UID(A)}', 'prelim', true)", A)
expect("a chair cannot mark payments", False, f"select mark_paid('{UID(A)}', 'prelim', true)", "chair.psy@u.edu")
expect("the Treasurer marks a student paid for the Prelim", True, f"select mark_paid('{UID(A)}', 'prelim', true); select paid_by from exam_payments", T, contains=T)
expect("the student sees they are cleared for the Prelim", True, "select (my_exams() -> 'exams' -> 0 ->> 'paid_at') is not null", A, contains="t")
expect("a student paid for the Prelim cannot book it again", False, f"select book_visit('prelim', {D2}, 'am')", A, contains="cleared")
expect("the Treasurer can mark the Finals paid in the same visit", True, f"select mark_paid('{UID(A)}', 'finals', true); select permit_no from exam_payments where period = 'finals'", T, contains="FN-")
expect("paying the Finals ahead cancels the Finals visit", True, "select count(*) from visits where user_id = auth.uid() and period = 'finals'", A, contains="0")
expect("the Treasurer takes the payments back", True,
       f"select mark_paid('{UID(A)}', 'prelim', false); select mark_paid('{UID(A)}', 'finals', false); select count(*) from exam_payments", T, contains="0")
expect("the student books the Finals again", True, "select book_visit('finals', (select min(d)::date from generate_series(ph_today() + 110, ph_today() + 120, interval '1 day') d where extract(isodow from d) <> 7), 'am')", A)
expect("a student cancels their Prelim visit", True, "select cancel_visit('prelim'); select count(*) from visits where user_id = auth.uid() and period = 'prelim'", A, contains="0")
expect("the Finals visit stays", True, "select count(*) from visits where user_id = auth.uid() and period = 'finals'", A, contains="1")
psql(f"insert into visits (user_id, period, day, half) values ('{UID(A)}', 'prelim', {D0}, 'am')")
expect("a visit today cannot be cancelled", False, "select cancel_visit('prelim')", A, contains="today")
expect("a visit today cannot be moved", False, f"select book_visit('prelim', {D2}, 'am')", A, contains="today")
psql(f"update visits set day = {D0} - 3 where user_id = '{UID(A)}' and period = 'prelim'")
expect("after a past visit the student can book again", True, f"select book_visit('prelim', {D2}, 'am'); select (day = {D2})::text from visits where user_id = auth.uid() and period = 'prelim'", A, contains="true")
expect("closing a day cancels its visits", True,
       f"select set_visit_window('prelim', {D0}, {D0} + 30, array[{D1}, {D2}]); select count(*) from visits where period = 'prelim'", ADMIN, contains="0")
# Paid in full: every exam at once, no visit needed.
expect("a chair cannot mark paid in full", False, f"select mark_paid_full('{UID(B)}', true)", "chair.psy@u.edu")
expect("the Treasurer marks the Prelim paid first", True, f"select mark_paid('{UID(A)}', 'prelim', true)", T)
expect("the Treasurer marks a student paid in full", True,
       f"select mark_paid_full('{UID(A)}', true); select string_agg(left(permit_no, 3) || full_payment, ' ' order by permit_no) from exam_payments where user_id = '{UID(A)}'", T, contains="FN-true MT-true PR-false")
expect("paying in full cancels the visits still to come", True, f"select count(*) from visits where user_id = '{UID(A)}' and day > ph_today()", ADMIN, contains="0")
expect("the student sees paid in full", True, "select (my_exams() ->> 'paid_full') || ' ' || (select count(*) from jsonb_array_elements(my_exams() -> 'exams') e where e ->> 'permit_no' is not null)", A, contains="true 3")
expect("a student paid in full cannot book", False, "select book_visit('finals', (select min(d)::date from generate_series(ph_today() + 110, ph_today() + 120, interval '1 day') d where extract(isodow from d) <> 7), 'am')", A, contains="cleared")
expect("taking back paid in full keeps the Prelim paid before it", True, f"select mark_paid_full('{UID(A)}', false); select string_agg(period, ' ') from exam_payments where user_id = '{UID(A)}'", T, contains="prelim")
expect("and then nothing is left", True, f"select mark_paid('{UID(A)}', 'prelim', false); select count(*) from exam_payments where user_id = '{UID(A)}'", T, contains="0")
# E-permits: a payment gives a permit number, and the instructor of each class signs for the students who took the exam.
klass = one(f"select class_id from enrollments where user_id = '{UID(A)}' order by class_id limit 1")
other = one(f"select class_id from enrollments where user_id = '{UID(A)}' order by class_id desc limit 1")
psql(f"insert into teacher_changes (class_id, sem, teacher) values ('{klass}', 1, '{psy_fac}') on conflict (class_id) do update set teacher = excluded.teacher")
psql(f"delete from teacher_changes where class_id = '{other}'")
expect("an instructor cannot sign a student without a permit", True, f"select sign_exam('{klass}', 'prelim', array['{UID(A)}']::uuid[])", "teacher.psy@u.edu", contains="0")
expect("a payment gives a permit number", True, f"select mark_paid('{UID(A)}', 'prelim', true); select permit_no from exam_payments where user_id = '{UID(A)}'", T, contains="PR-")
permit = one(f"select permit_no from exam_payments where user_id = '{UID(A)}'")
expect("the student sees their permit number", True, "select my_exams() -> 'exams' -> 0 ->> 'permit_no'", A, contains=permit)
expect("the instructor reads the payments of their students", True, "select count(*) from exam_payments", "teacher.psy@u.edu", contains="1")
expect("an instructor cannot sign for a class they do not teach", False, f"select sign_exam('{other}', 'prelim', array['{UID(A)}']::uuid[])", "teacher.psy@u.edu")
expect("a student cannot sign", False, f"select sign_exam('{klass}', 'prelim', array['{UID(A)}']::uuid[])", A)
expect("the instructor signs the permit", True, f"select sign_exam('{klass}', 'prelim', array['{UID(A)}']::uuid[])", "teacher.psy@u.edu", contains="1")
expect("the signature carries the instructor name", True, "select signed_name <> '' and signed_by = 'teacher.psy@u.edu' from exam_signatures", ADMIN, contains="t")
expect("the student sees the signature", True, "select jsonb_array_length(my_exams() -> 'exams' -> 0 -> 'signed')", A, contains="1")
expect("a student cannot check permits", True, f"select coalesce(verify_permit('{permit}')::text, 'none')", A, contains="none")
expect("an instructor checks a permit by its number", True,
       f"select (verify_permit('{permit.lower()}') ->> 'student_no') || ' ' || (select count(*) from jsonb_array_elements(verify_permit('{permit}') -> 'classes') c where (c ->> 'mine')::boolean)",
       "teacher.psy@u.edu", contains="2026-00001 1")
expect("a made-up permit number finds nothing", True, "select coalesce(verify_permit('PR-00000000')::text, 'none')", "teacher.psy@u.edu", contains="none")
expect("anyone with the QR code opens the permit document", True,
       f"select (permit_document('{permit.lower()}') ->> 'student_no') || ' ' || jsonb_array_length(permit_document('{permit}') -> 'courses') || ' ' || (permit_document('{permit}') ->> 'valid')",
       "anon", contains="2026-00001 8 true")
expect("the permit document holds no contact details", True,
       f"select (permit_document('{permit}') ? 'email') or (permit_document('{permit}') ? 'mobile') or (permit_document('{permit}') ? 'address')", "anon", contains="f")
expect("a made-up code opens no permit document", True, "select coalesce(permit_document('PR-00000000')::text, 'none') || coalesce(permit_document('')::text, 'none')", "anon", contains="nonenone")
expect("another instructor cannot remove the signature", False, f"select unsign_exam('{klass}', 'prelim', '{UID(A)}')", "chair.eco@u.edu")
expect("the instructor removes the signature", True, f"select unsign_exam('{klass}', 'prelim', '{UID(A)}'); select count(*) from exam_signatures", "teacher.psy@u.edu", contains="0")
psql(f"insert into exam_signatures (period, class_id, user_id, signed_by) values ('prelim', '{klass}', '{UID(A)}', 'x')")
expect("taking a payment back removes its signatures", True,
       f"select mark_paid('{UID(A)}', 'prelim', false); select count(*) from exam_signatures", T, contains="0")
# Grades: the teacher enters them as a draft and submits, the head of the teacher department approves,
# the Registrar publishes and unlocks. Students read only their own published grades.
TP = "teacher.psy@u.edu"
roster = one(f"select string_agg(e.user_id::text, ' ') from enrollments e join students s on s.user_id = e.user_id where e.class_id = '{klass}' and s.status = 'approved'").split()
rows = lambda v: "'[" + ",".join('{"user_id":"%s","value":"%s"}' % (u, v) for u in roster) + "]'::jsonb"
expect("the percentage table: 97 is 1.0, 87 is 2.0, 75 is 3.0, 74 is 5.0", True,
       "select pct_grade(97) || ' ' || pct_grade(87) || ' ' || pct_grade(74.5) || ' ' || pct_grade(74.4)", contains="1.00 2.00 3.00 5.00")
expect("a student cannot enter grades", False, f"select save_grades('{klass}', 'prelim', {rows('99')})", A)
expect("another teacher cannot enter grades", False, f"select save_grades('{klass}', 'prelim', {rows('99')})", "chair.eco@u.edu")
expect("a chair cannot enter grades", False, f"select save_grades('{klass}', 'prelim', {rows('99')})", "chair.psy@u.edu")
expect("a grade above 100 is refused", False, f"select save_grades('{klass}', 'prelim', {rows('101')})", TP, contains="0 to 100")
expect("a word other than INC or DRP is refused", False, f"select save_grades('{klass}', 'prelim', {rows('A+')})", TP, contains="0 to 100")
expect("a student of another class cannot be graded", False,
       f"select save_grades('{klass}', 'prelim', '[{{\"user_id\":\"{UID(C)}\",\"value\":\"80\"}}]'::jsonb)", TP, contains="not enrolled")
expect("the teacher saves a draft", True, f"select save_grades('{klass}', 'prelim', {rows('86.5')})", TP, contains=str(len(roster)))
expect("saving the same grades again changes nothing", True, f"select save_grades('{klass}', 'prelim', {rows('86.5')})", TP, contains="0")
expect("every change goes to the history", True, f"select count(*) from grade_log where class_id = '{klass}' and action = 'edit'", ADMIN, contains=str(len(roster)))
expect("the student cannot read a draft grade", True, f"select count(*) from grades", A, contains="0")
expect("the chair cannot read a draft grade", True, f"select count(*) from grades", "chair.psy@u.edu", contains="0")
expect("the teacher reads their draft", True, f"select count(*) from grades where class_id = '{klass}'", TP, contains=str(len(roster)))
psql(f"delete from grades where class_id = '{klass}' and user_id = '{UID(A)}'")
expect("a sheet with a blank grade cannot be submitted", False, f"select submit_grades('{klass}', 'prelim')", TP, contains="still blank")
expect("the teacher types INC for a student", True,
       f"select save_grades('{klass}', 'prelim', '[{{\"user_id\":\"{UID(A)}\",\"value\":\"inc\"}}]'::jsonb); select mark from grades where user_id = '{UID(A)}'", TP, contains="INC")
expect("another teacher cannot submit", False, f"select submit_grades('{klass}', 'prelim')", "chair.eco@u.edu")
expect("the teacher submits the Prelim", True, f"select submit_grades('{klass}', 'prelim'); select sheet_status('{klass}', 'prelim')", TP, contains="submitted")
expect("a submitted sheet cannot be edited", False, f"select save_grades('{klass}', 'prelim', {rows('90')})", TP, contains="already submitted")
expect("the teacher still reads the submitted grades", True, f"select count(*) from grades where class_id = '{klass}'", TP, contains=str(len(roster)))
expect("the chair of the teacher department reads submitted grades", True, f"select count(*) from grades where class_id = '{klass}'", "chair.psy@u.edu", contains=str(len(roster)))
expect("another chair reads none", True, "select count(*) from grades", "chair.eco@u.edu", contains="0")
expect("the student still cannot read them", True, "select count(*) from grades", A, contains="0")
expect("the Registrar cannot publish before the chair approves", False, f"select publish_grades('{klass}', 'prelim')", ADMIN, contains="not approved")
expect("another chair cannot approve", False, f"select review_grades('{klass}', 'prelim', true, null)", "chair.eco@u.edu")
expect("the teacher cannot approve", False, f"select review_grades('{klass}', 'prelim', true, null)", TP)
expect("sending back needs a note", False, f"select review_grades('{klass}', 'prelim', false, '')", "chair.psy@u.edu", contains="Write why")
expect("the chair sends the sheet back with a note", True,
       f"select review_grades('{klass}', 'prelim', false, 'Check the INC'); select status || ' ' || note from grade_sheets where class_id = '{klass}'", "chair.psy@u.edu", contains="draft Check the INC")
expect("the teacher can edit again after it is sent back", True, f"select save_grades('{klass}', 'prelim', '[{{\"user_id\":\"{UID(A)}\",\"value\":\"88\"}}]'::jsonb)", TP, contains="1")
expect("the teacher submits again", True, f"select submit_grades('{klass}', 'prelim')", TP)
expect("the chair approves", True, f"select review_grades('{klass}', 'prelim', true, null); select status from grade_sheets where class_id = '{klass}'", "chair.psy@u.edu", contains="approved")
expect("the chair cannot publish", False, f"select publish_grades('{klass}', 'prelim')", "chair.psy@u.edu")
expect("the student cannot read approved grades yet", True, "select jsonb_array_length(my_grades())", A, contains="0")
expect("the Registrar publishes", True, f"select publish_grades(null, null)", ADMIN, contains="1")
expect("the student reads their own published grade", True,
       "select (my_grades() -> 0 ->> 'score') || ' ' || (my_grades() -> 0 ->> 'grade') || ' ' || (select count(*) from grades)", A, contains="88.00 1.75 1")
expect("a classmate reads only their own grade", True, "select jsonb_array_length(my_grades()) || ' ' || (select count(*) from grades where user_id <> auth.uid())", B, contains="1 0")
expect("a student of another class reads none", True, "select jsonb_array_length(my_grades()) || ' ' || (select count(*) from grades)", C, contains="0 0")
expect("the teacher sees the class sheet with the history", True,
       f"select jsonb_array_length(grade_sheet('{klass}') -> 'students') || ' ' || (grade_sheet('{klass}') -> 'sheets' -> 'prelim' ->> 'status') || ' ' || ((grade_sheet('{klass}') -> 'log') @> '[{{\"action\":\"publish\"}}]')",
       TP, contains=f"{len(roster)} published true")
expect("another chair cannot open the class sheet", True, f"select coalesce(grade_sheet('{klass}')::text, 'none')", "chair.eco@u.edu", contains="none")
expect("a student cannot open the class sheet", True, f"select coalesce(grade_sheet('{klass}')::text, 'none')", A, contains="none")
expect("the chair sees the class in the grade queue", True, f"select grade_queue() @> '[{{\"class_id\":\"{klass}\"}}]'", "chair.psy@u.edu", contains="t")
expect("another chair does not", True, f"select grade_queue() @> '[{{\"class_id\":\"{klass}\"}}]'", "chair.eco@u.edu", contains="f")
expect("nobody writes grades directly", False, f"insert into grades (class_id, term, user_id, score) values ('{klass}', 'midterm', '{UID(A)}', 99)", TP)
expect("nobody changes a sheet directly", False, "update grade_sheets set status = 'draft'", "chair.psy@u.edu")
expect("the chair cannot unlock", False, f"select unlock_grades('{klass}', 'prelim', 'Typo')", "chair.psy@u.edu")
expect("the teacher cannot unlock", False, f"select unlock_grades('{klass}', 'prelim', 'Typo')", TP)
expect("unlocking needs a reason", False, f"select unlock_grades('{klass}', 'prelim', ' ')", ADMIN, contains="Write why")
expect("only the Registrar unlocks", True, f"select unlock_grades('{klass}', 'prelim', 'Wrong grade for Cruz'); select sheet_status('{klass}', 'prelim')", ADMIN, contains="draft")
expect("an unlocked grade is hidden from the student again", True, "select jsonb_array_length(my_grades())", A, contains="0")
expect("the history keeps every step", True,
       f"select string_agg(action, ',' order by id) from grade_log where class_id = '{klass}' and action <> 'edit'", ADMIN, contains="submit,return,submit,approve,publish,unlock")
# Change of program: the Registrar makes the student inactive.
expect("a chair cannot make a student inactive", False, f"select deactivate_student('{UID(A)}')", "chair.psy@u.edu")
expect("the Registrar makes a student inactive after a change of program", True,
       f"select deactivate_student('{UID(A)}','Shifted to AB Communication'); select status || ' ' || (select count(*) from enrollments where user_id = '{UID(A)}') from students where user_id = '{UID(A)}'",
       ADMIN, contains="inactive 0")
expect("the record of an inactive student stays", True, f"select student_no from students where user_id = '{UID(A)}'", ADMIN, contains="2026-00001")
expect("an inactive student cannot register again", False, reg("ABC", 2), A, contains="already registered")
expect("an inactive student reads no classes", True, "select count(*) from classes", A, contains="0")
expect("the setup version is recorded", True, "select schema_version >= 11 from settings", contains="t")

print(f"\n{len(failures)} failed" if failures else "\nAll access rules behave as intended.")
sys.exit(1 if failures else 0)
