-- Class Scheduling: run this once in the Supabase SQL Editor (it is safe to run again).
-- Class Scheduling: database schema, roles, and access rules for Supabase.
--
-- Who can do what (enforced here, in the database, not only in the page):
--   registrar, dean    everything, manage staff and GE teaching lists, publish, open GE Department scheduling
--   chair              major classes of their own department, with their own faculty.
--                      GE classes of their own sections that their department may teach, with their own faculty.
--                      Other GE classes of their own sections: they book the time together with a free instructor
--                      of a department that may teach the course and has submitted (book_borrowed), and the
--                      lending department approves, swaps the instructor, or rejects (which removes the booking).
--   associate_dean     the classes of the sections of their own college (as a chair would),
--                      and approves requests to departments of their college from other colleges
--   ge_coordinator     courses of the GE Department, once the Registrar or Dean opens them, with no approval
--   re_coordinator     religion courses of the Religious Education Department, opened together with the GE
--                      Department, with its own faculty and no approval
--   teacher            schedules nothing. Sees the classes given to their own faculty record (staff.faculty_key)
--                      and the students enrolled in them
-- Students are not staff. They sign up on the student portal, and the chair and then the Registrar approve them.
-- Everyone with a role can read the whole timetable, because conflict checks need it. Teachers do not read
-- the staff list (beyond their own row) or the requests, answers and submissions between departments.
--
-- GE teaching lists (ge_teachers): the departments that may teach each GE course. A department
-- teaches a GE course for its own sections when it is on the list for that course. Otherwise the
-- section asks one of the departments on the list (a request). The asked department answers
-- through its chair when both are in the same college, or through the associate dean of its college
-- otherwise, and picks the teacher from its own faculty. A department may ask, or answer requests,
-- only after every GE class of its own sections that it may teach is booked.

-- ---------- reference data (loaded by seed.sql, read-only to users) ----------
create table if not exists public.faculty (
  key        text primary key,
  name       text not null,
  college    text not null,          -- CSBS, CILS, CBAPA, COE, GE, RE
  department text not null,
  rank       text,
  designation text,
  max_lu     int not null default 24
);
-- What each instructor specializes in, typed on the Faculty Profiles page by the Registrar or the Dean.
alter table public.faculty add column if not exists specialization text;
-- Highest degree and licenses, from the loading plans.
alter table public.faculty add column if not exists degree text;

create table if not exists public.classes (
  id           text primary key,     -- e.g. S1-PSYC101-BSP1A (semester, course, section)
  sem          int  not null,
  course       text not null,
  section      text not null,
  program      text not null,
  college      text not null,        -- college of the section
  department   text not null,        -- department of the section program
  is_ge        boolean not null,
  plan_teacher text references public.faculty(key),
  house_dept   text,                 -- GE only: the department in housed_by
  house_college text
);
alter table public.classes add column if not exists house_dept text;
alter table public.classes add column if not exists house_college text;

-- The departments that may teach each GE course. allowed false keeps a removal when setup runs again.
create table if not exists public.ge_teachers (
  course     text not null,
  department text not null,
  college    text not null,
  allowed    boolean not null default true,
  primary key (course, department)
);

-- ---------- people ----------
create table if not exists public.staff (
  email      text primary key check (email = lower(email)),
  full_name  text not null default '',
  role       text not null,
  college    text,                   -- associate deans and chairs
  department text,                   -- chairs
  updated_at timestamptz not null default now(),
  check (role <> 'associate_dean' or college is not null),
  check (role <> 'chair' or (college is not null and department is not null))
);
alter table public.staff drop constraint if exists staff_role_check;
alter table public.staff add constraint staff_role_check
  check (role in ('registrar', 'dean', 'associate_dean', 'chair', 'ge_coordinator', 're_coordinator', 'teacher', 'treasurer'));
-- The faculty record of the person behind this login: a teacher sees the classes of this record
-- (My Classes), and so does a chair or dean who also teaches. One login per faculty record.
alter table public.staff add column if not exists faculty_key text references public.faculty(key) on delete set null;
create unique index if not exists staff_faculty_key_unique on public.staff (faculty_key) where faculty_key is not null;

-- ---------- the schedule ----------
create table if not exists public.bookings (
  class_id   text not null references public.classes(id) on delete cascade,
  part       text not null,          -- Lec, Lab, PE, NSTP, Supervision
  sem        int  not null,
  pattern    text not null,          -- a time option label, e.g. "M1 MWF", "LC Wed"
  room       text,
  updated_by text default (auth.jwt() ->> 'email'),
  updated_at timestamptz not null default now(),
  primary key (class_id, part)
);

-- A teacher different from the loading plan (teacher null = no teacher yet).
create table if not exists public.teacher_changes (
  class_id   text primary key references public.classes(id) on delete cascade,
  sem        int  not null,
  teacher    text references public.faculty(key),
  updated_by text default (auth.jwt() ->> 'email'),
  updated_at timestamptz not null default now()
);

-- Earlier designs, replaced by ge_requests.
drop table if exists public.ge_approvals cascade;
drop table if exists public.ge_holders cascade;
drop function if exists public.hand_to_house(text, boolean);
drop function if exists public.holder_dept_of(text);
drop function if exists public.holder_college_of(text);
drop function if exists public.decide_ge(text, text, text);
drop function if exists public.needs_adean(text);
alter table public.classes drop column if exists holder_dept;
alter table public.classes drop column if exists holder_college;

-- The department a section asked to teach one of its GE classes.
create table if not exists public.ge_requests (
  class_id     text primary key references public.classes(id) on delete cascade,
  department   text not null,
  college      text not null,
  requested_by text,
  requested_at timestamptz not null default now()
);

-- The answer of the asked department, for one department, schedule, and teacher.
create table if not exists public.ge_decisions (
  class_id    text primary key references public.classes(id) on delete cascade,
  schedule    text not null default '',  -- the bookings decided on, e.g. "Lec:M1 MWF"
  teacher     text references public.faculty(key),
  approved_by text,
  approved_at timestamptz,
  rejected_by text,
  rejected_at timestamptz,
  note        text
);
alter table public.ge_decisions add column if not exists department text;

-- A department telling everyone that it has finished scheduling its sections.
create table if not exists public.submissions (
  department   text primary key,
  college      text not null,
  submitted_by text,
  submitted_at timestamptz not null default now(),
  complete     boolean not null,
  missing      int not null default 0,      -- classes still incomplete when submitted
  missing_list jsonb not null default '[]',  -- what the page listed, for others to see
  reason       text                          -- why it was submitted incomplete
);

create table if not exists public.settings (
  id             int primary key default 1 check (id = 1),
  ge_open        boolean not null default false,   -- departments schedule first, then the GE Department
  published_at   timestamptz,
  published_by   text,
  updated_at     timestamptz not null default now()
);
insert into public.settings (id) values (1) on conflict do nothing;
-- The version of this setup last run. The page compares it with the version it expects and asks the
-- Registrar to run setup.sql again when the database is older. Set as the last step of setup.sql.
alter table public.settings add column if not exists schema_version int not null default 0;

-- ---------- students (the student portal) ----------
-- A student makes a login on the student portal and registers (register_student). The chair of the program
-- department checks the registration first, then the Registrar approves it (review_student). Approval gives
-- the student a student number and enrolls them in every class of their section: one section per program
-- and year level, 50 students at most. When the Registrar changes the program of a student, the student is
-- made inactive (deactivate_student): the record stays and the login no longer opens the portal.
create table if not exists public.students (
  user_id     uuid primary key,            -- the login of the student
  email       text not null unique check (email = lower(email)),
  student_no  text unique check (student_no ~ '^[0-9]{4}-[0-9]{5}$'),
  last_name   text not null,
  first_name  text not null,
  middle_name text not null default '',
  sex         text not null check (sex in ('Male', 'Female')),
  birthdate   date not null,
  mobile      text not null,
  address     text not null,
  program     text not null,
  year_level  int  not null check (year_level between 1 and 4),
  section     text not null,               -- e.g. ABPsych 3
  college     text not null,
  department  text not null,
  status      text not null default 'pending' check (status in ('pending', 'chair_ok', 'approved', 'rejected', 'inactive')),
  note        text,                        -- why a registration was sent back, or why the student is inactive
  chair_by    text,
  chair_at    timestamptz,
  approved_by text,
  approved_at timestamptz,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists students_section on public.students (section);
-- The classes a student takes this semester (every class of their section).
create table if not exists public.enrollments (
  user_id  uuid not null references public.students(user_id) on delete cascade,
  class_id text not null references public.classes(id) on delete cascade,
  primary key (user_id, class_id)
);
create index if not exists enrollments_class on public.enrollments (class_id);
-- The school year that starts this year, e.g. 2026 for 2026-2027. New student numbers start with it.
alter table public.settings add column if not exists school_year int not null default 2026;

-- ---------- helpers ----------
create or replace function public.my_staff() returns public.staff
language sql stable security definer set search_path = public set jit = off as $$
  select * from public.staff where email = lower(coalesce(auth.jwt() ->> 'email', ''))
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce((public.my_staff()).role in ('registrar', 'dean'), false)
$$;

create or replace function public.has_role() returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select (public.my_staff()).email is not null
$$;

-- Someone who takes part in scheduling: any role but teacher and treasurer.
create or replace function public.is_scheduler() returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce((public.my_staff()).role not in ('teacher', 'treasurer'), false)
$$;

-- The faculty record of the signed-in person, if their login is linked to one.
create or replace function public.my_faculty_key() returns text
language sql stable security definer set search_path = public set jit = off as $$
  select (public.my_staff()).faculty_key
$$;

create or replace function public.class_teacher(cid text) returns text
language sql stable security definer set search_path = public set jit = off as $$
  select case when tc.class_id is not null then tc.teacher else c.plan_teacher end
  from public.classes c left join public.teacher_changes tc on tc.class_id = c.id
  where c.id = cid
$$;

create or replace function public.class_schedule(cid text) returns text
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(string_agg(part || ':' || pattern, ' ' order by part), '') from public.bookings where class_id = cid
$$;

-- May department d teach GE course code?
create or replace function public.may_teach(code text, d text) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select exists (select 1 from public.ge_teachers g where g.course = code and g.department = d and g.allowed)
$$;

-- What kind of class: major, gedept (a GE Department course), own (a GE course the department of the
-- section may teach), or borrowed (a GE course the section must ask another department for).
create or replace function public.class_kind(cid text) returns text
language sql stable security definer set search_path = public set jit = off as $$
  select case when not c.is_ge then 'major'
              when c.house_dept = 'Religious Education' then 'reldept'
              when (c.house_dept is null or c.house_dept = 'General Education') and not public.may_teach(c.course, c.department) then 'gedept'
              when public.may_teach(c.course, c.department) then 'own'
              else 'borrowed' end
  from public.classes c where c.id = cid
$$;

-- How many GE classes of the sections of department d, that d may teach, are not booked yet?
create or replace function public.own_ge_left(d text) returns int
language sql stable security definer set search_path = public set jit = off as $$
  select count(*)::int from public.classes c
  where c.department = d and c.is_ge and c.house_dept is distinct from 'Religious Education'
    and public.may_teach(c.course, d)
    and not exists (select 1 from public.bookings b where b.class_id = c.id)
$$;

-- The department asked to teach a class, and its college.
create or replace function public.request_dept(cid text) returns text
language sql stable security definer set search_path = public set jit = off as $$
  select department from public.ge_requests where class_id = cid
$$;
create or replace function public.request_college(cid text) returns text
language sql stable security definer set search_path = public set jit = off as $$
  select college from public.ge_requests where class_id = cid
$$;

-- May the signed-in person book the time and room of this class?
create or replace function public.can_edit_class(cid text) returns boolean
language plpgsql stable security definer set search_path = public set jit = off as $$
declare
  me public.staff := public.my_staff();
  c  public.classes;
  kind text := public.class_kind(cid);
  ge_is_open boolean;
  mine boolean;
begin
  if me.email is null or kind is null then return false; end if;
  if me.role in ('registrar', 'dean') then return true; end if;
  select * into c from public.classes where id = cid;
  if kind = 'gedept' then
    select ge_open into ge_is_open from public.settings where id = 1;
    return me.role = 'ge_coordinator' and coalesce(ge_is_open, false);
  end if;
  if kind = 'reldept' then
    select ge_open into ge_is_open from public.settings where id = 1;
    return me.role = 're_coordinator' and coalesce(ge_is_open, false);
  end if;
  if kind = 'borrowed' then return false; end if;      -- booked only with an instructor, through book_borrowed()
  return (me.role = 'associate_dean' and c.college = me.college) or (me.role = 'chair' and c.department = me.department);
end $$;

-- May the signed-in person book (or release) this borrowed GE class for its section? The section
-- department must have booked every GE class it teaches for its own sections first.
create or replace function public.can_request(cid text) returns boolean
language plpgsql stable security definer set search_path = public set jit = off as $$
declare
  me public.staff := public.my_staff();
  c  public.classes;
begin
  if me.email is null or public.class_kind(cid) is distinct from 'borrowed' then return false; end if;
  if me.role in ('registrar', 'dean') then return true; end if;
  select * into c from public.classes where id = cid;
  return ((me.role = 'associate_dean' and c.college = me.college) or (me.role = 'chair' and c.department = me.department))
     and public.own_ge_left(c.department) = 0;
end $$;

-- May the signed-in person answer the request for this class (approve, reject, pick the teacher)?
create or replace function public.can_decide(cid text) returns boolean
language plpgsql stable security definer set search_path = public set jit = off as $$
declare
  me public.staff := public.my_staff();
  c  public.classes;
  d  text := public.request_dept(cid);
  dc text := public.request_college(cid);
begin
  if me.email is null or d is null or public.class_kind(cid) <> 'borrowed' then return false; end if;
  if me.role in ('registrar', 'dean') then return true; end if;
  if public.own_ge_left(d) > 0 then return false; end if;
  select * into c from public.classes where id = cid;
  if dc = c.college then return me.role = 'chair' and me.department = d; end if;
  return me.role = 'associate_dean' and me.college = dc;
end $$;

-- May the signed-in person give this class to teacher t (t null means no teacher yet)?
-- A borrowed class gets its teacher from the asked department.
create or replace function public.can_assign(cid text, t text) returns boolean
language plpgsql stable security definer set search_path = public set jit = off as $$
declare
  me public.staff := public.my_staff();
  c  public.classes;
  kind text := public.class_kind(cid);
  f  public.faculty;
begin
  if me.email is null or kind is null then return false; end if;
  if me.role in ('registrar', 'dean') then return true; end if;
  select * into f from public.faculty where key = t;
  if kind = 'borrowed' then
    if t is not null and f.department is distinct from public.request_dept(cid) then return false; end if;
    return public.can_decide(cid);
  end if;
  if not public.can_edit_class(cid) then return false; end if;
  if t is null then return true; end if;
  if me.role = 're_coordinator' then return f.department = 'Religious Education'; end if;
  if me.role <> 'chair' then return true; end if;
  return f.department = me.department;
end $$;

-- Does this class wait for an answer? Only borrowed GE classes do.
create or replace function public.needs_approval(cid text) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(public.class_kind(cid) = 'borrowed', false)
$$;

-- Book a borrowed GE class: its time and room together with instructor t of department d, which may
-- teach the course and has submitted its schedule. The booking holds the instructor at once and
-- waits for the lending department to approve. Any earlier answer is cleared.
drop function if exists public.request_ge(text, text);
drop function if exists public.request_ge(text, text, text);
create or replace function public.book_borrowed(cid text, meeting text, slot text, place text, d text, t text) returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare
  c  public.classes;
  dc text;
begin
  if (public.my_staff()).email is null then raise exception 'Your account has no role yet'; end if;
  if not public.can_request(cid) then
    raise exception 'Book every GE class your department teaches for its own sections first, or this class is not yours';
  end if;
  select * into c from public.classes where id = cid;
  if not public.may_teach(c.course, d) then raise exception 'The % department does not teach %', d, c.course; end if;
  if not exists (select 1 from public.submissions s where s.department = d) then
    raise exception 'The % department has not submitted its schedule yet', d;
  end if;
  if t is null or not exists (select 1 from public.faculty f where f.key = t and f.department = d) then
    raise exception 'Choose an instructor of the % department', d;
  end if;
  select college into dc from public.ge_teachers where course = c.course and department = d;
  insert into public.bookings (class_id, part, sem, pattern, room) values (cid, meeting, c.sem, slot, place)
    on conflict (class_id, part) do update set pattern = excluded.pattern, room = excluded.room;
  insert into public.ge_requests (class_id, department, college, requested_by) values (cid, d, dc, (public.my_staff()).email)
    on conflict (class_id) do update set department = excluded.department, college = excluded.college,
      requested_by = excluded.requested_by, requested_at = now();
  delete from public.ge_decisions where class_id = cid;
  insert into public.teacher_changes (class_id, sem, teacher) values (cid, c.sem, t)
    on conflict (class_id) do update set teacher = excluded.teacher;
  delete from public.instructor_requests where class_id = cid;
  return 'booked';
end $$;

-- Release a borrowed GE class: its booking, request, answer, and instructor.
create or replace function public.unbook_borrowed(cid text) returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
begin
  if not public.can_request(cid) then raise exception 'This class is not yours to release'; end if;
  delete from public.bookings where class_id = cid;
  delete from public.ge_requests where class_id = cid;
  delete from public.ge_decisions where class_id = cid;
  delete from public.teacher_changes where class_id = cid;
  return 'released';
end $$;

-- When no instructor is available: ask department d (and the Registrar) for one, without booking.
create table if not exists public.instructor_requests (
  class_id     text primary key references public.classes(id) on delete cascade,
  department   text not null,
  college      text not null,
  note         text,
  requested_by text,
  requested_at timestamptz not null default now()
);
create or replace function public.ask_instructor(cid text, d text, note text default null) returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare
  c  public.classes;
  dc text;
begin
  if not public.can_request(cid) then raise exception 'This class is not yours to ask for'; end if;
  select * into c from public.classes where id = cid;
  if not public.may_teach(c.course, d) then raise exception 'The % department does not teach %', d, c.course; end if;
  select college into dc from public.ge_teachers where course = c.course and department = d;
  insert into public.instructor_requests (class_id, department, college, note, requested_by)
    values (cid, d, dc, ask_instructor.note, (public.my_staff()).email)
    on conflict (class_id) do update set department = excluded.department, college = excluded.college,
      note = excluded.note, requested_by = excluded.requested_by, requested_at = now();
  return 'asked';
end $$;
-- Close an instructor request: the asking section, the asked department, or the Registrar.
create or replace function public.close_instructor_request(cid text) returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare
  me public.staff := public.my_staff();
  r  public.instructor_requests;
begin
  select * into r from public.instructor_requests where class_id = cid;
  if not found then return 'none'; end if;
  if not (public.is_admin() or public.can_request(cid) or (me.role = 'chair' and me.department = r.department)
          or (me.role = 'associate_dean' and me.college = r.college)) then
    raise exception 'Not allowed';
  end if;
  delete from public.instructor_requests where class_id = cid;
  return 'closed';
end $$;

-- Answer a request: approve (naming the teacher), reject (with a reason), or reopen (ask again).
create or replace function public.decide_ge(cid text, decision text, note text default null, teacher text default null)
returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare
  me public.staff := public.my_staff();
  c  public.classes;
  d  text := public.request_dept(cid);
  sched text := public.class_schedule(cid);
  t text;
begin
  if me.email is null then raise exception 'Your account has no role yet'; end if;
  if not public.needs_approval(cid) then raise exception 'This class does not need approval'; end if;
  if d is null then raise exception 'No department has been asked yet'; end if;
  select * into c from public.classes where id = cid;
  if decision = 'reopen' then
    if not (public.can_request(cid) or public.can_decide(cid)) then raise exception 'Not allowed'; end if;
    delete from public.ge_decisions where class_id = cid;
    return 'reopened';
  end if;
  if not public.can_decide(cid) then
    if public.own_ge_left(d) > 0 then raise exception 'The % department must book its own GE classes first', d; end if;
    if public.request_college(cid) = c.college then raise exception 'Only the % chair can answer this', d; end if;
    raise exception 'Only the % associate dean can answer this', public.request_college(cid);
  end if;
  if sched = '' then raise exception 'The class has no booked time yet'; end if;
  if decision = 'approve' then
    if decide_ge.teacher is not null then
      if not exists (select 1 from public.faculty f where f.key = decide_ge.teacher and f.department = d) and not public.is_admin() then
        raise exception 'Choose a teacher from the % department', d;
      end if;
      if decide_ge.teacher is distinct from c.plan_teacher then
        insert into public.teacher_changes (class_id, sem, teacher) values (cid, c.sem, decide_ge.teacher)
          on conflict (class_id) do update set teacher = excluded.teacher;
      else
        delete from public.teacher_changes where class_id = cid;
      end if;
    end if;
    t := public.class_teacher(cid);
    if t is null then raise exception 'Choose the teacher before approving'; end if;
    insert into public.ge_decisions (class_id, department, schedule, teacher, approved_by, approved_at, note)
      values (cid, d, sched, t, me.email, now(), decide_ge.note)
      on conflict (class_id) do update set department = excluded.department, schedule = excluded.schedule, teacher = excluded.teacher,
        approved_by = excluded.approved_by, approved_at = excluded.approved_at,
        rejected_by = null, rejected_at = null, note = excluded.note;
    return 'approved';
  elsif decision = 'reject' then
    insert into public.ge_decisions (class_id, department, schedule, teacher, rejected_by, rejected_at, note)
      values (cid, d, sched, public.class_teacher(cid), me.email, now(), decide_ge.note)
      on conflict (class_id) do update set department = excluded.department, schedule = excluded.schedule, teacher = excluded.teacher,
        rejected_by = excluded.rejected_by, rejected_at = excluded.rejected_at,
        approved_by = null, approved_at = null, note = excluded.note;
    -- A rejection releases the booking and the held instructor. The answer stays, so the section sees why.
    delete from public.bookings where class_id = cid;
    delete from public.ge_requests where class_id = cid;
    delete from public.teacher_changes where class_id = cid;
    return 'rejected';
  end if;
  raise exception 'Unknown decision %', decision;
end $$;

-- The part of department d that it does itself, still incomplete: its major classes and the GE classes
-- it teaches, with no time or no teacher. Borrowed GE classes are booked after the lending departments
-- submit, so they do not count, and neither do GE Department courses.
create or replace function public.dept_missing(d text) returns int
language sql stable security definer set search_path = public set jit = off as $$
  select count(*)::int from public.classes c
  where c.department = d and public.class_kind(c.id) in ('major', 'own')
    and (not exists (select 1 from public.bookings b where b.class_id = c.id) or public.class_teacher(c.id) is null)
$$;

-- Submit the schedule of department d. Every class must be complete first.
create or replace function public.submit_schedule(d text, reason text default null, missing_list jsonb default '[]')
returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare
  me public.staff := public.my_staff();
  dc text;
  left_n int := public.dept_missing(d);
  listed int := coalesce(jsonb_array_length(missing_list), 0);
begin
  if me.email is null then raise exception 'Your account has no role yet'; end if;
  select distinct college into dc from public.classes where department = d;
  if dc is null then raise exception 'Unknown department %', d; end if;
  if not (public.is_admin() or (me.role = 'chair' and me.department = d) or (me.role = 'associate_dean' and me.college = dc)) then
    raise exception 'Only the % chair can submit this schedule', d;
  end if;
  if left_n > 0 or listed > 0 then
    raise exception 'You have % unscheduled or incomplete classes. Finish them before submitting', greatest(left_n, listed);
  end if;
  insert into public.submissions (department, college, submitted_by, submitted_at, complete, missing, missing_list, reason)
    values (d, dc, me.email, now(), left_n = 0 and listed = 0, greatest(left_n, listed), coalesce(missing_list, '[]'),
            nullif(btrim(submit_schedule.reason), ''))
    on conflict (department) do update set college = excluded.college, submitted_by = excluded.submitted_by,
      submitted_at = excluded.submitted_at, complete = excluded.complete, missing = excluded.missing,
      missing_list = excluded.missing_list, reason = excluded.reason;
  return case when left_n = 0 and listed = 0 then 'complete' else 'incomplete' end;
end $$;

-- Publish the schedule (registrar and dean only).
create or replace function public.publish_schedule() returns timestamptz
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare stamp timestamptz := now();
begin
  if not public.is_admin() then raise exception 'Only the Dean or the Registrar can publish'; end if;
  update public.settings set published_at = stamp, published_by = (public.my_staff()).email, updated_at = stamp where id = 1;
  return stamp;
end $$;

-- Keep updated_by / updated_at honest.
create or replace function public.stamp_row() returns trigger
language plpgsql security definer set search_path = public set jit = off as $$
begin
  new.updated_at := now();
  if tg_table_name in ('bookings', 'teacher_changes') then new.updated_by := lower(auth.jwt() ->> 'email'); end if;
  return new;
end $$;
drop trigger if exists stamp_bookings on public.bookings;
create trigger stamp_bookings before insert or update on public.bookings for each row execute function public.stamp_row();
drop trigger if exists stamp_teacher_changes on public.teacher_changes;
create trigger stamp_teacher_changes before insert or update on public.teacher_changes for each row execute function public.stamp_row();

-- ---------- students: helpers and the only ways to write ----------
-- The student record of the signed-in login, if any.
create or replace function public.my_student() returns public.students
language sql stable security definer set search_path = public set jit = off as $$
  select * from public.students where user_id = auth.uid()
$$;

-- Offices that see students: the Registrar and the Dean all, an associate dean those of their college,
-- a chair those of their department.
create or replace function public.office_sees(col text, dep text) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(case (public.my_staff()).role
    when 'registrar' then true when 'dean' then true
    when 'associate_dean' then (public.my_staff()).college = col
    when 'chair' then (public.my_staff()).department = dep
    else false end, false)
$$;

create or replace function public.office_sees_student(uid uuid) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce((select public.office_sees(s.college, s.department) from public.students s where s.user_id = uid), false)
$$;

-- The signed-in person teaches this class (their login is linked to the faculty record that has it).
create or replace function public.teaches(cid text) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select public.my_faculty_key() is not null and public.class_teacher(cid) is not distinct from public.my_faculty_key()
$$;

create or replace function public.teaches_student(uid uuid) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select exists (select 1 from public.enrollments e where e.user_id = uid and public.teaches(e.class_id))
$$;

-- Approved students of a section. A section takes 50 at most.
create or replace function public.section_taken(sec text) returns int
language sql stable security definer set search_path = public set jit = off as $$
  select count(*)::int from public.students where section = sec and status = 'approved'
$$;

-- What the sign-up form needs before anyone signs in: the school year, the semester, and the full sections.
create or replace function public.portal_info() returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  select jsonb_build_object(
    'school_year', (select school_year from public.settings where id = 1),
    'semester', (select min(sem) from public.classes),
    'full', coalesce((select jsonb_agg(section order by section) from (select section from public.students
      where status = 'approved' group by section having count(*) >= 50) f), '[]'::jsonb))
$$;

-- How many students each class has. Anyone who schedules sees every class, and a teacher their own classes.
create or replace function public.class_sizes() returns table (class_id text, students int)
language sql stable security definer set search_path = public set jit = off as $$
  select e.class_id, count(*)::int from public.enrollments e
  where public.is_scheduler() or public.teaches(e.class_id)
  group by e.class_id
$$;

-- Everything the Student Portal shows an approved student about this semester: their classes with the
-- booked times and rooms, each instructor, whether the schedule is published, and their department chair.
create or replace function public.my_portal() returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  select jsonb_build_object(
    'published_at', (select published_at from public.settings where id = 1),
    'classes', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'course', c.course, 'section', c.section,
        'teacher', f.name,
        'bookings', coalesce((select jsonb_agg(jsonb_build_object('part', b.part, 'pattern', b.pattern, 'room', b.room))
          from public.bookings b where b.class_id = c.id), '[]'::jsonb)) order by c.course)
      from public.enrollments e join public.classes c on c.id = e.class_id
      left join public.faculty f on f.key = public.class_teacher(c.id)
      where e.user_id = s.user_id), '[]'::jsonb),
    'chair', (select jsonb_build_object('name', coalesce(nullif(x.full_name, ''), x.email), 'email', x.email)
      from public.staff x where x.role = 'chair' and x.department = s.department
      order by (x.faculty_key is null), x.email limit 1))
  from public.students s where s.user_id = auth.uid() and s.status = 'approved'
$$;

-- A student registers, or corrects a registration that is waiting or was sent back.
create or replace function public.register_student(p_last text, p_first text, p_middle text, p_sex text, p_birthdate date,
  p_mobile text, p_address text, p_program text, p_year int, p_student_no text default null) returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare
  uid  uuid := auth.uid();
  em   text := lower(coalesce(auth.jwt() ->> 'email', ''));
  old  public.students;
  c    public.classes;
  sno  text := nullif(btrim(coalesce(p_student_no, '')), '');
  mob  text := regexp_replace(coalesce(p_mobile, ''), '[^0-9+]', '', 'g');
begin
  if uid is null or em = '' then raise exception 'Please sign in first.'; end if;
  if exists (select 1 from public.staff where email = em) then
    raise exception 'This email belongs to a staff account. Please register with another email.';
  end if;
  select * into old from public.students where user_id = uid;
  if found and old.status in ('approved', 'inactive') then
    raise exception 'This account is already registered. Please contact the Office of the University Registrar.';
  end if;
  if btrim(coalesce(p_last, '')) = '' or btrim(coalesce(p_first, '')) = '' then raise exception 'Please type your last name and first name.'; end if;
  if p_sex is null or p_sex not in ('Male', 'Female') then raise exception 'Please choose Male or Female.'; end if;
  if p_birthdate is null or p_birthdate > current_date - interval '14 years' or p_birthdate < date '1940-01-01' then
    raise exception 'Please check your birthdate.';
  end if;
  if mob !~ '^(09[0-9]{9}|[+]639[0-9]{9})$' then raise exception 'Please type a mobile number like 09171234567.'; end if;
  if btrim(coalesce(p_address, '')) = '' then raise exception 'Please type your home address.'; end if;
  select * into c from public.classes where program = p_program and section = p_program || ' ' || p_year limit 1;
  if not found then raise exception 'Please choose your program and year level.'; end if;
  if public.section_taken(c.section) >= 50 then
    raise exception 'That section is full. Please contact the Office of the University Registrar.';
  end if;
  if sno is not null then
    if sno !~ '^[0-9]{4}-[0-9]{5}$' then raise exception 'Type the student number like 2024-00123, or leave it blank if you are new.'; end if;
    if exists (select 1 from public.students where student_no = sno and user_id <> uid) then
      raise exception 'That student number is already registered. Please contact the Office of the University Registrar.';
    end if;
  end if;
  insert into public.students (user_id, email, student_no, last_name, first_name, middle_name, sex, birthdate, mobile, address,
      program, year_level, section, college, department, status, note, chair_by, chair_at)
    values (uid, em, sno, btrim(p_last), btrim(p_first), btrim(coalesce(p_middle, '')), p_sex, p_birthdate, mob, btrim(p_address),
      p_program, p_year, c.section, c.college, c.department, 'pending', null, null, null)
    on conflict (user_id) do update set email = excluded.email, student_no = excluded.student_no, last_name = excluded.last_name,
      first_name = excluded.first_name, middle_name = excluded.middle_name, sex = excluded.sex, birthdate = excluded.birthdate,
      mobile = excluded.mobile, address = excluded.address, program = excluded.program, year_level = excluded.year_level,
      section = excluded.section, college = excluded.college, department = excluded.department,
      status = 'pending', note = null, chair_by = null, chair_at = null, updated_at = now();
  return 'pending';
end $$;

-- Approve or send back a registration. The chair of the department approves first (chair_ok), then the
-- Registrar approves (approved). The Registrar may also approve one that the chair has not seen yet.
-- Final approval gives a new student the next student number of the school year and enrolls the student
-- in every class of their section.
create or replace function public.review_student(uid uuid, decision text, note text default null, p_student_no text default null)
returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
declare
  me  public.staff := public.my_staff();
  s   public.students;
  y   int;
  sno text := nullif(btrim(coalesce(p_student_no, '')), '');
begin
  select * into s from public.students where user_id = uid for update;
  if not found then raise exception 'No such registration.'; end if;
  if s.status not in ('pending', 'chair_ok') then raise exception 'This registration was already decided.'; end if;
  if decision not in ('approve', 'reject') then raise exception 'Unknown decision.'; end if;
  if me.role = 'chair' and me.department = s.department then
    if s.status <> 'pending' then raise exception 'You already approved this registration. It now waits for the Registrar.'; end if;
    if decision = 'reject' then
      if btrim(coalesce(review_student.note, '')) = '' then raise exception 'Please write why it is sent back.'; end if;
      update public.students set status = 'rejected', note = btrim(review_student.note), updated_at = now() where user_id = uid;
      return 'rejected';
    end if;
    update public.students set status = 'chair_ok', chair_by = me.email, chair_at = now(), updated_at = now() where user_id = uid;
    return 'chair_ok';
  end if;
  if me.role is distinct from 'registrar' then raise exception 'Only the chair of the department or the Registrar can decide.'; end if;
  if decision = 'reject' then
    if btrim(coalesce(review_student.note, '')) = '' then raise exception 'Please write why it is sent back.'; end if;
    update public.students set status = 'rejected', note = btrim(review_student.note), updated_at = now() where user_id = uid;
    return 'rejected';
  end if;
  if public.section_taken(s.section) >= 50 then raise exception 'Section % already has 50 students.', s.section; end if;
  sno := coalesce(sno, s.student_no);
  if sno is null then
    select school_year into y from public.settings where id = 1;
    select y || '-' || lpad((coalesce(max(substr(student_no, 6)::int), 0) + 1)::text, 5, '0') into sno
      from public.students where student_no like y || '-%';
  elsif sno !~ '^[0-9]{4}-[0-9]{5}$' then raise exception 'Type the student number like 2024-00123.';
  elsif exists (select 1 from public.students where student_no = sno and user_id <> uid) then
    raise exception 'Student number % belongs to another student.', sno;
  end if;
  update public.students set status = 'approved', student_no = sno, note = null, approved_by = me.email, approved_at = now(),
    updated_at = now() where user_id = uid;
  insert into public.enrollments (user_id, class_id) select uid, c.id from public.classes c where c.section = s.section
    on conflict do nothing;
  return 'approved';
end $$;

-- The Registrar changed the program of a student: the student becomes inactive and leaves the classes of
-- this semester. The record stays.
create or replace function public.deactivate_student(uid uuid, note text default null) returns text
language plpgsql volatile security definer set search_path = public set jit = off as $$
begin
  if (public.my_staff()).role is distinct from 'registrar' then raise exception 'Only the Registrar can do this.'; end if;
  update public.students set status = 'inactive', note = nullif(btrim(coalesce(deactivate_student.note, '')), ''), updated_at = now()
    where user_id = uid and status = 'approved';
  if not found then raise exception 'Only an enrolled student can be made inactive.'; end if;
  delete from public.enrollments where user_id = uid;
  return 'inactive';
end $$;

-- ---------- exams and visits to the Office of the Treasurer ----------
-- Before the Prelim, the Midterm and the Finals a student settles their account at the Office of the Treasurer.
-- The Registrar sets the dates of each exam before the semester starts, and the visit days before each exam.
-- To avoid a long line a student books a visit for each exam: 25 in the morning and 25 in the afternoon of each day.
-- A student who pays in full is cleared for every exam at once and books no visit.
create table if not exists public.exam_periods (
  period     text primary key check (period in ('prelim', 'midterm', 'finals')),
  exam_start date,
  exam_end   date,
  updated_by text,
  updated_at timestamptz not null default now(),
  check (exam_start is null or exam_end is null or exam_end >= exam_start)
);
-- Version 11: the Finals too.
alter table public.exam_periods drop constraint if exists exam_periods_period_check;
alter table public.exam_periods add constraint exam_periods_period_check check (period in ('prelim', 'midterm', 'finals'));
insert into public.exam_periods (period) values ('prelim'), ('midterm'), ('finals') on conflict (period) do nothing;
-- The visit days before each exam (version 11). Version 8 had one window for every exam, kept in settings.
alter table public.exam_periods add column if not exists visit_from date;
alter table public.exam_periods add column if not exists visit_until date;
-- Version 8: one visit for both exams. The visit days of each exam (version 6) give way to one window.
drop table if exists public.visit_bookings;
drop table if exists public.visit_days;
drop function if exists public.set_exam_period(text, date, date, date[]);
drop function if exists public.visit_slots(text);
drop function if exists public.book_visit(text, date, text);
drop function if exists public.cancel_visit(text);
alter table public.settings add column if not exists visit_from date;
alter table public.settings add column if not exists visit_until date;
-- Version 11: the single window of version 8 becomes the visit days of the Prelim.
update public.exam_periods e set visit_from = st.visit_from, visit_until = least(st.visit_until, e.exam_start - 1)
  from public.settings st where st.id = 1 and e.period = 'prelim' and e.visit_from is null and st.visit_from is not null
    and (e.exam_start is null or st.visit_from < e.exam_start);
-- Days in the window when the office is closed, such as holidays. Sundays are always closed.
create table if not exists public.visit_closed (
  day date primary key
);
-- Version 11: one visit for each exam. The single visit of version 8 is cleared, so students book again.
do $$ begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'visits')
     and not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'visits' and column_name = 'period') then
    drop table public.visits;
  end if;
end $$;
create table if not exists public.visits (
  user_id   uuid not null references public.students(user_id) on delete cascade,
  period    text not null references public.exam_periods(period) on delete cascade,
  day       date not null,
  half      text not null check (half in ('am', 'pm')),
  booked_at timestamptz not null default now(),
  primary key (user_id, period)
);
create index if not exists visits_day on public.visits (day, half);
create table if not exists public.exam_payments (
  user_id uuid not null references public.students(user_id) on delete cascade,
  period  text not null references public.exam_periods(period) on delete cascade,
  paid_by text,
  paid_at timestamptz not null default now(),
  primary key (user_id, period)
);
-- Paid in full: one payment clears every exam (version 11).
alter table public.exam_payments add column if not exists full_payment boolean not null default false;

-- The e-permit: a payment gives the student a permit number, for example PR-7K2Q9XWD (Prelim) or MT-... (Midterm).
-- The number is random, so it cannot be guessed. The QR code on the permit carries it.
alter table public.exam_payments add column if not exists permit_no text;
update public.exam_payments set permit_no = upper(case period when 'prelim' then 'PR-' when 'midterm' then 'MT-' else 'FN-' end
  || substr(md5(random()::text || user_id::text || clock_timestamp()::text), 1, 8)) where permit_no is null;
create unique index if not exists exam_payments_permit on public.exam_payments (permit_no);
-- An instructor signs the permit of each student who took the exam of their class.
create table if not exists public.exam_signatures (
  period      text not null references public.exam_periods(period) on delete cascade,
  class_id    text not null references public.classes(id) on delete cascade,
  user_id     uuid not null references public.students(user_id) on delete cascade,
  signed_by   text not null,
  signed_name text not null default '',
  signed_at   timestamptz not null default now(),
  primary key (period, class_id, user_id)
);

-- Today in the Philippines (the database clock runs on UTC).
create or replace function public.ph_today() returns date
language sql stable as $$ select (now() at time zone 'Asia/Manila')::date $$;

create or replace function public.is_treasurer() returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce((public.my_staff()).role = 'treasurer', false)
$$;

-- The Treasurer and the Registrar see the visits and mark payments.
create or replace function public.can_mark_paid() returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce((public.my_staff()).role in ('treasurer', 'registrar'), false)
$$;

-- A day the office takes visits for an exam: inside the visit days of that exam, not a Sunday, not closed.
drop function if exists public.visit_open(date);
create or replace function public.visit_open(p_period text, d date) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(d between e.visit_from and e.visit_until, false) and extract(isodow from d) <> 7
    and not exists (select 1 from public.visit_closed c where c.day = d)
  from public.exam_periods e where e.period = p_period
$$;

-- The Registrar sets the first and the last day of the Prelim, the Midterm or the Finals.
create or replace function public.set_exam_dates(p_period text, p_start date, p_end date) returns void
language plpgsql security definer set search_path = public set jit = off as $$
begin
  if not coalesce((public.my_staff()).role = 'registrar', false) then raise exception 'Only the Registrar sets exam dates.'; end if;
  if p_period not in ('prelim', 'midterm', 'finals') then raise exception 'Unknown exam.'; end if;
  if (p_start is null) <> (p_end is null) then raise exception 'Type both the first and the last day of the exam.'; end if;
  if p_end < p_start then raise exception 'The last exam day is before the first.'; end if;
  update public.exam_periods set exam_start = p_start, exam_end = p_end, updated_by = (public.my_staff()).email, updated_at = now()
  where period = p_period;
end $$;

-- The Registrar opens the visit days before an exam and marks the days the office is closed in them.
-- Visits booked on a day that is no longer open are cancelled.
drop function if exists public.set_visit_window(date, date, date[]);
create or replace function public.set_visit_window(p_period text, p_from date, p_until date, p_closed date[]) returns int
language plpgsql security definer set search_path = public set jit = off as $$
declare n int; e public.exam_periods;
begin
  if not coalesce((public.my_staff()).role = 'registrar', false) then raise exception 'Only the Registrar opens visit days.'; end if;
  if p_period not in ('prelim', 'midterm', 'finals') then raise exception 'Unknown exam.'; end if;
  if (p_from is null) <> (p_until is null) then raise exception 'Type both the first and the last visit day.'; end if;
  if p_until < p_from then raise exception 'The last visit day is before the first.'; end if;
  select * into e from public.exam_periods where period = p_period;
  if p_until is not null and e.exam_start is not null and p_until >= e.exam_start then
    raise exception 'The visit days must end before the first exam day.';
  end if;
  -- The closed days inside the old and the new visit days of this exam are replaced.
  delete from public.visit_closed c where (c.day between e.visit_from and e.visit_until) or (c.day between p_from and p_until);
  update public.exam_periods set visit_from = p_from, visit_until = p_until where period = p_period;
  insert into public.visit_closed (day) select distinct x from unnest(coalesce(p_closed, '{}'::date[])) x
  where x between p_from and p_until on conflict (day) do nothing;
  delete from public.visits v where v.day >= public.ph_today() and not public.visit_open(v.period, v.day);
  get diagnostics n = row_count;
  return n;
end $$;

-- A student books, or moves, their visit for an exam, up to the day before. After a visit day has passed they can book again.
-- The 25 seats of each morning and afternoon are shared by every exam.
drop function if exists public.book_visit(date, text);
create or replace function public.book_visit(p_period text, p_day date, p_half text) returns void
language plpgsql security definer set search_path = public set jit = off as $$
declare s public.students; old public.visits; taken int;
begin
  select * into s from public.students where user_id = auth.uid();
  if s.user_id is null or s.status <> 'approved' then raise exception 'Only enrolled students can book a visit.'; end if;
  if p_period not in ('prelim', 'midterm', 'finals') then raise exception 'Unknown exam.'; end if;
  if exists (select 1 from public.exam_payments p where p.user_id = s.user_id and p.period = p_period) then
    raise exception 'You are already cleared for this exam.';
  end if;
  if p_half is null or p_half not in ('am', 'pm') then raise exception 'Choose the morning or the afternoon.'; end if;
  if not public.visit_open(p_period, p_day) then raise exception 'That day is not open for visits.'; end if;
  if p_day <= public.ph_today() then raise exception 'Book at least one day ahead.'; end if;
  select * into old from public.visits v where v.user_id = s.user_id and v.period = p_period;
  if old.user_id is not null and old.day = public.ph_today() then
    raise exception 'Your visit is today, so it can no longer be changed.';
  end if;
  perform pg_advisory_xact_lock(hashtext('visit ' || p_day::text || ' ' || p_half));
  select count(distinct v.user_id) into taken from public.visits v where v.day = p_day and v.half = p_half and v.user_id <> s.user_id;
  if taken >= 25 then raise exception 'That time is full. Please choose another.'; end if;
  insert into public.visits (user_id, period, day, half) values (s.user_id, p_period, p_day, p_half)
  on conflict (user_id, period) do update set day = excluded.day, half = excluded.half, booked_at = now();
end $$;

drop function if exists public.cancel_visit();
create or replace function public.cancel_visit(p_period text) returns void
language plpgsql security definer set search_path = public set jit = off as $$
declare old public.visits;
begin
  select * into old from public.visits v where v.user_id = auth.uid() and v.period = p_period;
  if old.user_id is null then return; end if;
  if old.day <= public.ph_today() then raise exception 'Your visit is today or has passed, so it can no longer be cancelled.'; end if;
  delete from public.visits v where v.user_id = auth.uid() and v.period = p_period;
end $$;

-- The Treasurer (or the Registrar) marks a student as paid for an exam, or takes it back.
-- A visit booked for a later day for that exam is no longer needed, so it is cancelled.
create or replace function public.mark_paid(p_uid uuid, p_period text, p_paid boolean) returns void
language plpgsql security definer set search_path = public set jit = off as $$
begin
  if not public.can_mark_paid() then raise exception 'Only the Treasurer or the Registrar marks payments.'; end if;
  if p_period not in ('prelim', 'midterm', 'finals') then raise exception 'Unknown exam.'; end if;
  if not exists (select 1 from public.students s where s.user_id = p_uid and s.status = 'approved') then
    raise exception 'This student is not enrolled.';
  end if;
  if p_paid then
    insert into public.exam_payments (user_id, period, paid_by, permit_no) values (p_uid, p_period, (public.my_staff()).email,
      upper(case p_period when 'prelim' then 'PR-' when 'midterm' then 'MT-' else 'FN-' end || substr(md5(random()::text || p_uid::text || clock_timestamp()::text), 1, 8)))
    on conflict (user_id, period) do nothing;
    delete from public.visits v where v.user_id = p_uid and v.period = p_period and v.day > public.ph_today();
  else
    delete from public.exam_payments p where p.user_id = p_uid and p.period = p_period;
    delete from public.exam_signatures x where x.user_id = p_uid and x.period = p_period;
  end if;
end $$;

-- Paid in full: the Treasurer clears the student for every exam at once, each with its own permit number.
-- An exam paid for earlier keeps its own payment.
-- Taking it back removes only the payments made in full, and their signatures.
create or replace function public.mark_paid_full(p_uid uuid, p_paid boolean) returns int
language plpgsql security definer set search_path = public set jit = off as $$
declare n int;
begin
  if not public.can_mark_paid() then raise exception 'Only the Treasurer or the Registrar marks payments.'; end if;
  if not exists (select 1 from public.students s where s.user_id = p_uid and s.status = 'approved') then
    raise exception 'This student is not enrolled.';
  end if;
  if p_paid then
    insert into public.exam_payments (user_id, period, paid_by, permit_no, full_payment)
    select p_uid, e.period, (public.my_staff()).email,
      upper(case e.period when 'prelim' then 'PR-' when 'midterm' then 'MT-' else 'FN-' end || substr(md5(random()::text || p_uid::text || e.period || clock_timestamp()::text), 1, 8)), true
    from public.exam_periods e
    on conflict (user_id, period) do nothing;
    get diagnostics n = row_count;
    delete from public.visits v where v.user_id = p_uid and v.day > public.ph_today();
  else
    delete from public.exam_signatures x where x.user_id = p_uid
      and x.period in (select p.period from public.exam_payments p where p.user_id = p_uid and p.full_payment);
    delete from public.exam_payments p where p.user_id = p_uid and p.full_payment;
    get diagnostics n = row_count;
  end if;
  return n;
end $$;

-- An instructor signs for the students of their class who took the exam. Only students with a permit can be signed.
create or replace function public.sign_exam(p_class text, p_period text, p_users uuid[]) returns int
language plpgsql security definer set search_path = public set jit = off as $$
declare n int;
begin
  if not public.teaches(p_class) then raise exception 'You can sign only for the classes you teach.'; end if;
  if p_period not in ('prelim', 'midterm', 'finals') then raise exception 'Unknown exam.'; end if;
  insert into public.exam_signatures (period, class_id, user_id, signed_by, signed_name)
  select p_period, p_class, u, lower(auth.jwt() ->> 'email'), coalesce((select f.name from public.faculty f where f.key = public.my_faculty_key()), '')
  from unnest(coalesce(p_users, '{}'::uuid[])) u
  where exists (select 1 from public.enrollments e where e.user_id = u and e.class_id = p_class)
    and exists (select 1 from public.exam_payments p where p.user_id = u and p.period = p_period)
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.unsign_exam(p_class text, p_period text, p_user uuid) returns void
language plpgsql security definer set search_path = public set jit = off as $$
begin
  if not public.teaches(p_class) then raise exception 'You can change only the classes you teach.'; end if;
  delete from public.exam_signatures x where x.class_id = p_class and x.period = p_period and x.user_id = p_user;
end $$;

-- What staff see when they scan the QR code of a permit: whose permit it is, and the signature of each subject.
create or replace function public.verify_permit(p_code text) returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  select jsonb_build_object('permit_no', p.permit_no, 'period', p.period, 'paid_at', p.paid_at, 'user_id', s.user_id,
    'name', s.last_name || ', ' || s.first_name || coalesce(' ' || nullif(s.middle_name, ''), ''), 'student_no', s.student_no,
    'program', s.program, 'year_level', s.year_level, 'section', s.section, 'status', s.status,
    'classes', coalesce((select jsonb_agg(jsonb_build_object('class_id', c.id, 'course', c.course, 'teacher', f.name,
        'mine', public.teaches(c.id), 'signed_name', x.signed_name, 'signed_at', x.signed_at) order by c.course)
      from public.enrollments e join public.classes c on c.id = e.class_id
      left join public.faculty f on f.key = public.class_teacher(c.id)
      left join public.exam_signatures x on x.class_id = c.id and x.user_id = s.user_id and x.period = p.period
      where e.user_id = s.user_id), '[]'::jsonb))
  from public.exam_payments p join public.students s on s.user_id = p.user_id
  where public.has_role() and p.permit_no = upper(trim(p_code))
$$;

-- The permit document that the QR code opens: a clearance with the student and their courses.
-- Anyone with the permit number can open it, without signing in, so it holds no contact details.
create or replace function public.permit_document(p_code text) returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  select jsonb_build_object('permit_no', p.permit_no, 'period', p.period, 'paid_at', p.paid_at,
    'exam_start', ep.exam_start, 'exam_end', ep.exam_end, 'valid', s.status = 'approved',
    'name', s.last_name || ', ' || s.first_name || coalesce(' ' || nullif(s.middle_name, ''), ''), 'student_no', s.student_no,
    'program', s.program, 'year_level', s.year_level, 'section', s.section,
    'courses', coalesce((select jsonb_agg(c.course order by c.course)
      from public.enrollments e join public.classes c on c.id = e.class_id where e.user_id = s.user_id), '[]'::jsonb))
  from public.exam_payments p join public.students s on s.user_id = p.user_id
  left join public.exam_periods ep on ep.period = p.period
  where length(trim(coalesce(p_code, ''))) >= 11 and p.permit_no = upper(trim(p_code))
$$;

-- What the Student Portal shows about the exams: the dates, the payment and permit of each exam, the visit,
-- and the open visit days from tomorrow on with the seats left.
drop function if exists public.my_exams();
create or replace function public.my_exams() returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  -- Seats taken on each day still to come, counted once for every day in one pass.
  with taken as (
    select v.day, count(distinct v.user_id) filter (where v.half = 'am') as am, count(distinct v.user_id) filter (where v.half = 'pm') as pm
    from public.visits v where v.day > public.ph_today() and v.user_id <> auth.uid() group by v.day)
  select jsonb_build_object(
    'paid_full', exists (select 1 from public.exam_payments p where p.user_id = s.user_id and p.full_payment),
    'exams', coalesce((select jsonb_agg(jsonb_build_object(
        'period', e.period, 'exam_start', e.exam_start, 'exam_end', e.exam_end,
        'paid_at', p.paid_at, 'permit_no', p.permit_no, 'full', coalesce(p.full_payment, false),
        'signed', coalesce((select jsonb_agg(jsonb_build_object('class_id', x.class_id, 'name', x.signed_name, 'at', x.signed_at))
          from public.exam_signatures x where x.user_id = s.user_id and x.period = e.period), '[]'::jsonb),
        'visit', (select jsonb_build_object('day', v.day, 'half', v.half) from public.visits v where v.user_id = s.user_id and v.period = e.period),
        'window', case when e.visit_from is not null then jsonb_build_object('from', e.visit_from, 'until', e.visit_until) end,
        'days', coalesce((select jsonb_agg(jsonb_build_object('day', d::date, 'am', 25 - coalesce(t.am, 0), 'pm', 25 - coalesce(t.pm, 0)) order by d)
          from generate_series(greatest(e.visit_from, public.ph_today() + 1), e.visit_until, interval '1 day') d
          left join taken t on t.day = d::date
          where public.visit_open(e.period, d::date)), '[]'::jsonb))
      order by array_position(array['prelim', 'midterm', 'finals'], e.period))
      from public.exam_periods e left join public.exam_payments p on p.user_id = s.user_id and p.period = e.period), '[]'::jsonb))
  from public.students s
  where s.user_id = auth.uid() and s.status = 'approved'
$$;

-- ---------- grades ----------
-- Each class has a grade sheet for the Prelim, the Midterm and the Finals. The teacher types percentages
-- while the sheet is a draft, then submits it. The head of the teacher department approves it (the chair, or
-- the GE or RE coordinator), and the Registrar publishes it so the students see it. Only the Registrar unlocks
-- a sheet to fix it. Every change and every step is kept in grade_log.
create table if not exists public.grade_sheets (
  class_id     text not null references public.classes(id) on delete cascade,
  term         text not null check (term in ('prelim', 'midterm', 'finals')),
  status       text not null default 'draft' check (status in ('draft', 'submitted', 'approved', 'published')),
  submitted_by text, submitted_at timestamptz,
  approved_by  text, approved_at  timestamptz,
  published_by text, published_at timestamptz,
  note         text,
  updated_at   timestamptz not null default now(),
  primary key (class_id, term)
);
create table if not exists public.grades (
  class_id   text not null references public.classes(id) on delete cascade,
  term       text not null check (term in ('prelim', 'midterm', 'finals')),
  user_id    uuid not null references public.students(user_id) on delete cascade,
  score      numeric(5, 2) check (score between 0 and 100),
  mark       text check (mark in ('INC', 'DRP')),
  updated_by text,
  updated_at timestamptz not null default now(),
  check (score is null or mark is null),
  primary key (class_id, term, user_id)
);
create index if not exists grades_user on public.grades (user_id);
create table if not exists public.grade_log (
  id       bigserial primary key,
  class_id text not null references public.classes(id) on delete cascade,
  term     text not null,
  user_id  uuid,
  action   text not null,
  detail   text,
  by_email text,
  by_name  text,
  at       timestamptz not null default now()
);
create index if not exists grade_log_class on public.grade_log (class_id, term);

-- The grade equivalent of a percentage: 97 and up is 1.0, 75 is 3.0 (passing), below 75 is 5.0.
create or replace function public.pct_grade(p numeric) returns numeric
language sql immutable set search_path = public set jit = off as $$
  select case when p is null then null
    when round(p) >= 97 then 1.00 when round(p) >= 94 then 1.25 when round(p) >= 91 then 1.50
    when round(p) >= 88 then 1.75 when round(p) >= 85 then 2.00 when round(p) >= 82 then 2.25
    when round(p) >= 79 then 2.50 when round(p) >= 76 then 2.75 when round(p) >= 75 then 3.00 else 5.00 end
$$;
-- The department of the teacher of a class: its head approves the grades.
create or replace function public.grade_dept(cid text) returns text
language sql stable security definer set search_path = public set jit = off as $$
  select f.department from public.faculty f where f.key = public.class_teacher(cid)
$$;
create or replace function public.can_approve_grades(cid text) returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(case st.role
    when 'chair' then st.department = public.grade_dept(cid)
    when 'ge_coordinator' then public.grade_dept(cid) = 'General Education'
    when 're_coordinator' then public.grade_dept(cid) = 'Religious Education'
    else false end, false)
  from (select (public.my_staff()).*) st
$$;
create or replace function public.is_registrar() returns boolean
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce((public.my_staff()).role = 'registrar', false)
$$;
create or replace function public.sheet_status(cid text, t text) returns text
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce((select status from public.grade_sheets where class_id = cid and term = t), 'draft')
$$;
create or replace function public.log_grade(cid text, t text, uid uuid, act text, det text) returns void
language sql security definer set search_path = public set jit = off as $$
  insert into public.grade_log (class_id, term, user_id, action, detail, by_email, by_name)
  values (cid, t, uid, act, det, (public.my_staff()).email,
    coalesce((select f.name from public.faculty f where f.key = (public.my_staff()).faculty_key), nullif((public.my_staff()).full_name, '')))
$$;

-- The teacher saves grades while the sheet is a draft. Each row is {"user_id": ..., "value": "87" or "INC" or "DRP" or ""}.
create or replace function public.save_grades(p_class text, p_term text, p_rows jsonb) returns int
language plpgsql security definer set search_path = public set jit = off as $$
declare r jsonb; v text; sc numeric; mk text; old public.grades; n int := 0; uid uuid;
begin
  if not public.teaches(p_class) then raise exception 'Only the teacher of this class enters its grades.'; end if;
  if p_term not in ('prelim', 'midterm', 'finals') then raise exception 'Unknown grading term.'; end if;
  if public.sheet_status(p_class, p_term) <> 'draft' then raise exception 'These grades are already submitted. Ask the Registrar to unlock them.'; end if;
  for r in select * from jsonb_array_elements(coalesce(p_rows, '[]'::jsonb)) loop
    uid := (r ->> 'user_id')::uuid;
    if not exists (select 1 from public.enrollments e join public.students s on s.user_id = e.user_id
                   where e.class_id = p_class and e.user_id = uid and s.status = 'approved') then
      raise exception 'A student in the list is not enrolled in this class.';
    end if;
    v := upper(trim(coalesce(r ->> 'value', '')));
    sc := null; mk := null;
    if v in ('INC', 'DRP') then mk := v;
    elsif v <> '' then
      if v !~ '^[0-9]{1,3}(\.[0-9]{1,2})?$' or v::numeric > 100 then raise exception 'Type a percentage from 0 to 100, or INC or DRP.'; end if;
      sc := v::numeric;
    end if;
    select * into old from public.grades g where g.class_id = p_class and g.term = p_term and g.user_id = uid;
    if old.user_id is not null and old.score is not distinct from sc and old.mark is not distinct from mk then continue; end if;
    if sc is null and mk is null then
      delete from public.grades g where g.class_id = p_class and g.term = p_term and g.user_id = uid;
    else
      insert into public.grades (class_id, term, user_id, score, mark, updated_by) values (p_class, p_term, uid, sc, mk, (public.my_staff()).email)
      on conflict (class_id, term, user_id) do update set score = excluded.score, mark = excluded.mark, updated_by = excluded.updated_by, updated_at = now();
    end if;
    perform public.log_grade(p_class, p_term, uid, 'edit',
      coalesce(old.mark, old.score::text, 'blank') || ' to ' || coalesce(mk, sc::text, 'blank'));
    n := n + 1;
  end loop;
  return n;
end $$;

-- The teacher submits a complete sheet for approval.
create or replace function public.submit_grades(p_class text, p_term text) returns void
language plpgsql security definer set search_path = public set jit = off as $$
declare missing int;
begin
  if not public.teaches(p_class) then raise exception 'Only the teacher of this class submits its grades.'; end if;
  if public.sheet_status(p_class, p_term) <> 'draft' then raise exception 'These grades are already submitted.'; end if;
  select count(*) into missing from public.enrollments e join public.students s on s.user_id = e.user_id
    where e.class_id = p_class and s.status = 'approved'
      and not exists (select 1 from public.grades g where g.class_id = p_class and g.term = p_term and g.user_id = e.user_id);
  if missing > 0 then raise exception 'Every student needs a grade, INC or DRP before you submit. % still blank.', missing; end if;
  if not exists (select 1 from public.enrollments e where e.class_id = p_class) then raise exception 'This class has no students yet.'; end if;
  insert into public.grade_sheets (class_id, term, status, submitted_by, submitted_at, note)
  values (p_class, p_term, 'submitted', (public.my_staff()).email, now(), null)
  on conflict (class_id, term) do update set status = 'submitted', submitted_by = excluded.submitted_by, submitted_at = now(),
    approved_by = null, approved_at = null, published_by = null, published_at = null, note = null, updated_at = now();
  perform public.log_grade(p_class, p_term, null, 'submit', null);
end $$;

-- The head of the teacher department approves, or sends the sheet back to the teacher with a note.
create or replace function public.review_grades(p_class text, p_term text, p_approve boolean, p_note text) returns void
language plpgsql security definer set search_path = public set jit = off as $$
begin
  if not public.can_approve_grades(p_class) then raise exception 'Only the head of the teacher department approves these grades.'; end if;
  if public.sheet_status(p_class, p_term) <> 'submitted' then raise exception 'These grades are not waiting for approval.'; end if;
  if not p_approve and nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Write why the grades are sent back.'; end if;
  update public.grade_sheets set status = case when p_approve then 'approved' else 'draft' end,
    approved_by = case when p_approve then (public.my_staff()).email end, approved_at = case when p_approve then now() end,
    note = case when p_approve then null else trim(p_note) end, updated_at = now()
  where class_id = p_class and term = p_term;
  perform public.log_grade(p_class, p_term, null, case when p_approve then 'approve' else 'return' end, nullif(trim(coalesce(p_note, '')), ''));
end $$;

-- The Registrar publishes approved sheets, so the students see them. Returns how many were published.
create or replace function public.publish_grades(p_class text, p_term text) returns int
language plpgsql security definer set search_path = public set jit = off as $$
declare x record; n int := 0;
begin
  if not public.is_registrar() then raise exception 'Only the Registrar publishes grades.'; end if;
  for x in select class_id, term from public.grade_sheets
           where status = 'approved' and (p_class is null or class_id = p_class) and (p_term is null or term = p_term) loop
    update public.grade_sheets set status = 'published', published_by = (public.my_staff()).email, published_at = now(), updated_at = now()
    where class_id = x.class_id and term = x.term;
    perform public.log_grade(x.class_id, x.term, null, 'publish', null);
    n := n + 1;
  end loop;
  if p_class is not null and n = 0 then raise exception 'These grades are not approved yet.'; end if;
  return n;
end $$;

-- Only the Registrar unlocks a sheet, back to a draft, so the teacher can fix it.
create or replace function public.unlock_grades(p_class text, p_term text, p_note text) returns void
language plpgsql security definer set search_path = public set jit = off as $$
begin
  if not public.is_registrar() then raise exception 'Only the Registrar unlocks grades.'; end if;
  if public.sheet_status(p_class, p_term) = 'draft' then raise exception 'These grades are not locked.'; end if;
  if nullif(trim(coalesce(p_note, '')), '') is null then raise exception 'Write why the grades are unlocked.'; end if;
  update public.grade_sheets set status = 'draft', submitted_by = null, submitted_at = null, approved_by = null, approved_at = null,
    published_by = null, published_at = null, note = trim(p_note), updated_at = now()
  where class_id = p_class and term = p_term;
  perform public.log_grade(p_class, p_term, null, 'unlock', trim(p_note));
end $$;

-- One class: its students, the three grade sheets and the history. For the teacher, the approver and the Registrar.
-- Draft grades show to the teacher only.
create or replace function public.grade_sheet(p_class text) returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  select jsonb_build_object('class_id', c.id, 'course', c.course, 'section', c.section,
    'teacher', (select f.name from public.faculty f where f.key = public.class_teacher(c.id)),
    'department', public.grade_dept(c.id), 'mine', public.teaches(c.id), 'can_approve', public.can_approve_grades(c.id),
    'registrar', public.is_registrar(),
    'sheets', (select jsonb_object_agg(t, jsonb_build_object('status', coalesce(gs.status, 'draft'), 'note', gs.note,
        'submitted_at', gs.submitted_at, 'approved_at', gs.approved_at, 'approved_by', gs.approved_by, 'published_at', gs.published_at))
      from unnest(array['prelim', 'midterm', 'finals']) t left join public.grade_sheets gs on gs.class_id = c.id and gs.term = t),
    'students', coalesce((select jsonb_agg(jsonb_build_object('user_id', s.user_id, 'student_no', s.student_no,
        'name', s.last_name || ', ' || s.first_name || coalesce(' ' || nullif(s.middle_name, ''), ''), 'program', s.program, 'section', s.section,
        'grades', coalesce((select jsonb_object_agg(g.term, jsonb_build_object('score', g.score, 'mark', g.mark))
          from public.grades g where g.class_id = c.id and g.user_id = s.user_id
            and (public.teaches(c.id) or public.sheet_status(c.id, g.term) <> 'draft')), '{}'::jsonb))
        order by s.last_name, s.first_name)
      from public.enrollments e join public.students s on s.user_id = e.user_id where e.class_id = c.id and s.status = 'approved'), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(jsonb_build_object('term', l.term, 'action', l.action, 'detail', l.detail, 'by', coalesce(l.by_name, l.by_email),
        'at', l.at, 'student', (select s.last_name || ', ' || s.first_name from public.students s where s.user_id = l.user_id)) order by l.at desc, l.id desc)
      from public.grade_log l where l.class_id = c.id), '[]'::jsonb))
  from public.classes c
  where c.id = p_class and (public.teaches(c.id) or public.can_approve_grades(c.id) or public.is_admin())
$$;

-- The sheets an approver or the Registrar works on: every class in their scope, with the status of each term.
create or replace function public.grade_queue() returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(jsonb_agg(jsonb_build_object('class_id', c.id, 'course', c.course, 'section', c.section,
      'teacher', (select f.name from public.faculty f where f.key = public.class_teacher(c.id)), 'department', public.grade_dept(c.id),
      'students', (select count(*) from public.enrollments e where e.class_id = c.id),
      'sheets', (select jsonb_object_agg(t, jsonb_build_object('status', coalesce(gs.status, 'draft'), 'at', coalesce(gs.published_at, gs.approved_at, gs.submitted_at)))
        from unnest(array['prelim', 'midterm', 'finals']) t left join public.grade_sheets gs on gs.class_id = c.id and gs.term = t))
    order by c.course, c.section), '[]'::jsonb)
  from public.classes c
  where c.sem = (select min(sem) from public.classes)
    and (public.is_admin() or public.can_approve_grades(c.id))
$$;

-- What the student sees: their published grades.
create or replace function public.my_grades() returns jsonb
language sql stable security definer set search_path = public set jit = off as $$
  select coalesce(jsonb_agg(jsonb_build_object('class_id', g.class_id, 'term', g.term, 'score', g.score, 'mark', g.mark,
      'grade', public.pct_grade(g.score), 'published_at', gs.published_at)), '[]'::jsonb)
  from public.grades g join public.grade_sheets gs on gs.class_id = g.class_id and gs.term = g.term and gs.status = 'published'
  where g.user_id = auth.uid()
    and exists (select 1 from public.students s where s.user_id = auth.uid() and s.status = 'approved')
$$;

alter table public.grade_sheets enable row level security;
alter table public.grades       enable row level security;
alter table public.grade_log    enable row level security;
drop policy if exists read_grade_sheets on public.grade_sheets;
create policy read_grade_sheets on public.grade_sheets for select to authenticated using (true);
-- A teacher reads the grades of their own classes. The head of the department and the Registrar read them once submitted.
-- A student reads only their own published grades. Nobody writes them except through the functions above.
drop policy if exists read_grades on public.grades;
create policy read_grades on public.grades for select to authenticated using (
  public.teaches(class_id)
  or (public.sheet_status(class_id, term) <> 'draft' and (public.can_approve_grades(class_id) or public.is_admin()))
  or (user_id = auth.uid() and public.sheet_status(class_id, term) = 'published'));
drop policy if exists read_grade_log on public.grade_log;
create policy read_grade_log on public.grade_log for select to authenticated using (
  public.teaches(class_id) or public.can_approve_grades(class_id) or public.is_admin());
grant select on public.grade_sheets, public.grades, public.grade_log to authenticated;
grant execute on function public.pct_grade(numeric), public.grade_dept(text), public.can_approve_grades(text), public.is_registrar(),
  public.sheet_status(text, text), public.save_grades(text, text, jsonb), public.submit_grades(text, text),
  public.review_grades(text, text, boolean, text), public.publish_grades(text, text), public.unlock_grades(text, text, text),
  public.grade_sheet(text), public.grade_queue(), public.my_grades() to authenticated;
revoke execute on function public.log_grade(text, text, uuid, text, text) from public, anon, authenticated;

-- ---------- row level security ----------
alter table public.faculty         enable row level security;
alter table public.classes         enable row level security;
alter table public.ge_teachers     enable row level security;
alter table public.staff           enable row level security;
alter table public.bookings        enable row level security;
alter table public.teacher_changes enable row level security;
alter table public.ge_requests     enable row level security;
alter table public.ge_decisions    enable row level security;
alter table public.settings        enable row level security;
alter table public.submissions     enable row level security;
alter table public.instructor_requests enable row level security;
alter table public.students        enable row level security;
alter table public.enrollments     enable row level security;
alter table public.exam_periods    enable row level security;
alter table public.visit_closed    enable row level security;
alter table public.visits          enable row level security;
alter table public.exam_payments   enable row level security;
alter table public.exam_signatures enable row level security;

drop policy if exists read_faculty on public.faculty;
create policy read_faculty on public.faculty for select to authenticated using (public.has_role());
drop policy if exists edit_faculty on public.faculty;
create policy edit_faculty on public.faculty for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists read_classes on public.classes;
create policy read_classes on public.classes for select to authenticated using (public.has_role());

drop policy if exists read_ge_teachers on public.ge_teachers;
create policy read_ge_teachers on public.ge_teachers for select to authenticated using (public.has_role());
drop policy if exists admin_ge_teachers on public.ge_teachers;
create policy admin_ge_teachers on public.ge_teachers for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists read_staff on public.staff;
create policy read_staff on public.staff for select to authenticated
  using (public.is_admin() or email = lower(auth.jwt() ->> 'email') or public.is_scheduler());
drop policy if exists admin_staff on public.staff;
create policy admin_staff on public.staff for all to authenticated using (public.is_admin()) with check (public.is_admin());

drop policy if exists read_bookings on public.bookings;
create policy read_bookings on public.bookings for select to authenticated using (public.has_role());
drop policy if exists add_bookings on public.bookings;
create policy add_bookings on public.bookings for insert to authenticated with check (public.can_edit_class(class_id));
drop policy if exists change_bookings on public.bookings;
create policy change_bookings on public.bookings for update to authenticated
  using (public.can_edit_class(class_id)) with check (public.can_edit_class(class_id));
drop policy if exists remove_bookings on public.bookings;
create policy remove_bookings on public.bookings for delete to authenticated using (public.can_edit_class(class_id));

drop policy if exists read_teacher_changes on public.teacher_changes;
create policy read_teacher_changes on public.teacher_changes for select to authenticated using (public.has_role());
drop policy if exists add_teacher_changes on public.teacher_changes;
create policy add_teacher_changes on public.teacher_changes for insert to authenticated with check (public.can_assign(class_id, teacher));
drop policy if exists change_teacher_changes on public.teacher_changes;
create policy change_teacher_changes on public.teacher_changes for update to authenticated
  using (public.can_assign(class_id, null)) with check (public.can_assign(class_id, teacher));
drop policy if exists remove_teacher_changes on public.teacher_changes;
create policy remove_teacher_changes on public.teacher_changes for delete to authenticated using (public.can_assign(class_id, null));

-- Requests and answers are written only through request_ge() and decide_ge().
drop policy if exists read_ge_requests on public.ge_requests;
create policy read_ge_requests on public.ge_requests for select to authenticated using (public.is_scheduler());
drop policy if exists read_ge_decisions on public.ge_decisions;
create policy read_ge_decisions on public.ge_decisions for select to authenticated using (public.is_scheduler());

-- Instructor requests are written only through ask_instructor() and close_instructor_request().
drop policy if exists read_instructor_requests on public.instructor_requests;
create policy read_instructor_requests on public.instructor_requests for select to authenticated using (public.is_scheduler());

-- Submissions are written only through submit_schedule().
drop policy if exists read_submissions on public.submissions;
create policy read_submissions on public.submissions for select to authenticated using (public.is_scheduler());

drop policy if exists read_settings on public.settings;
create policy read_settings on public.settings for select to authenticated using (public.has_role());
drop policy if exists admin_settings on public.settings;
create policy admin_settings on public.settings for update to authenticated using (public.is_admin()) with check (public.is_admin());

-- Students and enrollments are written only through register_student(), review_student() and deactivate_student().
-- A student reads their own record and the classes they are enrolled in. Offices read the students they oversee,
-- and a teacher reads the students of the classes they teach.
drop policy if exists read_students on public.students;
create policy read_students on public.students for select to authenticated
  using (user_id = auth.uid() or public.office_sees(college, department) or public.teaches_student(user_id)
         or (status = 'approved' and public.is_treasurer()));
drop policy if exists read_enrollments on public.enrollments;
create policy read_enrollments on public.enrollments for select to authenticated
  using (user_id = auth.uid() or public.office_sees_student(user_id) or public.teaches(class_id));
drop policy if exists read_classes_student on public.classes;
create policy read_classes_student on public.classes for select to authenticated
  using (exists (select 1 from public.enrollments e where e.class_id = id and e.user_id = auth.uid()));

-- Exams: everyone signed in reads the dates and visit days. Visits and payments: the student their own,
-- the Treasurer and the Registrar all of them. All writes go through the functions above.
drop policy if exists read_exam_periods on public.exam_periods;
create policy read_exam_periods on public.exam_periods for select to authenticated using (true);
drop policy if exists read_visit_closed on public.visit_closed;
create policy read_visit_closed on public.visit_closed for select to authenticated using (true);
drop policy if exists read_visits on public.visits;
create policy read_visits on public.visits for select to authenticated using (user_id = auth.uid() or public.can_mark_paid());
drop policy if exists read_exam_payments on public.exam_payments;
create policy read_exam_payments on public.exam_payments for select to authenticated
  using (user_id = auth.uid() or public.can_mark_paid() or public.teaches_student(user_id));
drop policy if exists read_exam_signatures on public.exam_signatures;
create policy read_exam_signatures on public.exam_signatures for select to authenticated
  using (user_id = auth.uid() or public.teaches(class_id) or public.can_mark_paid() or public.is_admin());

grant usage on schema public to authenticated;
revoke update on public.faculty from authenticated;
grant update (specialization) on public.faculty to authenticated;
grant select on public.exam_periods, public.visit_closed, public.visits, public.exam_payments, public.exam_signatures to authenticated;
grant select on public.students, public.enrollments, public.faculty, public.classes, public.ge_requests, public.ge_decisions, public.submissions, public.instructor_requests to authenticated;
grant select, insert, update, delete on public.staff, public.bookings, public.teacher_changes, public.ge_teachers to authenticated;
grant select, update on public.settings to authenticated;
-- Every helper the access rules call must be runnable by signed-in users (some projects do not grant this by default).
grant execute on function public.my_staff(), public.is_admin(), public.has_role(), public.is_scheduler(), public.my_faculty_key(), public.class_teacher(text),
  public.class_schedule(text), public.may_teach(text, text), public.class_kind(text), public.own_ge_left(text),
  public.request_dept(text), public.request_college(text), public.can_edit_class(text), public.can_decide(text),
  public.can_assign(text, text), public.needs_approval(text), public.can_request(text),
  public.book_borrowed(text, text, text, text, text, text), public.unbook_borrowed(text),
  public.ask_instructor(text, text, text), public.close_instructor_request(text),
  public.decide_ge(text, text, text, text), public.dept_missing(text), public.submit_schedule(text, text, jsonb),
  public.publish_schedule(), public.stamp_row(), public.my_student(), public.office_sees(text, text),
  public.office_sees_student(uuid), public.teaches(text), public.teaches_student(uuid), public.section_taken(text),
  public.portal_info(), public.class_sizes(), public.my_portal(), public.register_student(text, text, text, text, date, text, text, text, int, text),
  public.review_student(uuid, text, text, text), public.deactivate_student(uuid, text),
  public.ph_today(), public.is_treasurer(), public.can_mark_paid(), public.visit_open(text, date), public.set_exam_dates(text, date, date),
  public.set_visit_window(text, date, date, date[]), public.book_visit(text, date, text), public.cancel_visit(text), public.mark_paid(uuid, text, boolean), public.mark_paid_full(uuid, boolean),
  public.my_exams(), public.sign_exam(text, text, uuid[]), public.unsign_exam(text, text, uuid), public.verify_permit(text) to authenticated;
grant execute on function public.permit_document(text) to anon, authenticated;
revoke all on all tables in schema public from anon;
-- The sign-up form asks which sections are full before the student has a login.
grant usage on schema public to anon;
grant execute on function public.portal_info() to anon;

-- ---------- one-time steps ----------
-- Version 2 (December 2026): programs removed and one section per year level. The schedule starts over,
-- once: every booking, teacher chosen, request, answer and submission is removed, and the schedule is
-- unpublished. Faculty, accounts and settings stay. Later runs of this setup skip this step.
do $$ begin
  if (select schema_version from public.settings where id = 1) < 2 then
    delete from public.ge_decisions;
    delete from public.ge_requests;
    delete from public.instructor_requests;
    delete from public.bookings;
    delete from public.teacher_changes;
    delete from public.submissions;
    update public.classes set plan_teacher = null where plan_teacher is not null;
    update public.settings set published_at = null, published_by = null, ge_open = false where id = 1;
  end if;
end $$;

-- Version 6 (December 2026): a login for the Treasurer, who marks exam payments. Once.
do $$ begin
  if (select schema_version from public.settings where id = 1) < 6 then
    insert into public.staff (email, full_name, role) values ('treasurer@laucv.edu', 'University Treasurer', 'treasurer')
    on conflict (email) do nothing;
  end if;
end $$;

-- ---------- live updates ----------
alter table public.bookings replica identity full;
alter table public.teacher_changes replica identity full;
alter table public.ge_requests replica identity full;
alter table public.ge_decisions replica identity full;
alter table public.ge_teachers replica identity full;
alter table public.submissions replica identity full;
alter table public.instructor_requests replica identity full;
alter table public.students replica identity full;
alter table public.visits replica identity full;
alter table public.exam_payments replica identity full;
alter table public.exam_signatures replica identity full;
do $$ begin
  begin alter publication supabase_realtime add table public.bookings; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.teacher_changes; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.ge_requests; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.ge_decisions; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.ge_teachers; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.settings; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.submissions; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.instructor_requests; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.staff; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.faculty; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.students; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.visits; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.exam_payments; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.visit_closed; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.exam_periods; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.exam_signatures; exception when duplicate_object then null; end;
  begin alter publication supabase_realtime add table public.grade_sheets; exception when duplicate_object then null; end;
end $$;


-- Faculty and classes, generated by: python -m scheduler web
-- Specializations come from the loading plans, and one typed on the Faculty Profiles page is kept.
insert into public.faculty (key, name, college, department, rank, designation, max_lu, degree, specialization) values
  ('CBAPA-A1', 'Dr. Leonora B. Velasco', 'CBAPA', 'Accountancy', 'Associate Professor I', 'Department Chair', 15, 'Doctor of Business Administration; CPA', 'Accounting standards, research, governance'),
  ('CBAPA-A2', 'Atty. Ronaldo P. Marquez', 'CBAPA', 'Accountancy', 'Assistant Professor II', 'Faculty', 24, 'JD; CPA; member of the Philippine Bar', 'Business law, regulation, taxation'),
  ('CBAPA-A3', 'Ms. Charmaine D. Uy', 'CBAPA', 'Accountancy', 'Assistant Professor I', 'Review Coordinator', 24, 'MS Accountancy; CPA', 'Financial accounting and reporting'),
  ('CBAPA-A4', 'Mr. Jerico M. Valencia', 'CBAPA', 'Accountancy', 'Assistant Professor I', 'Internship Coordinator', 24, 'MS Accountancy; CPA, CIA', 'Auditing, assurance, information systems'),
  ('CBAPA-A5', 'Ms. Abigail T. Flores', 'CBAPA', 'Accountancy', 'Instructor III', 'Faculty', 24, 'Master of Business Administration; CPA', 'Cost and management accounting, finance, management science'),
  ('CBAPA-AD', 'Dr. Fernando E. Ferrer', 'CBAPA', 'Accountancy', 'Professor I', 'Associate Dean', 6, 'Doctor of Business Administration; CPA', null),
  ('CBAPA-B1', 'Dr. Estela M. Torres', 'CBAPA', 'Business Administration', 'Associate Professor I', 'Department Chair', 15, 'Doctor of Business Administration', 'Strategic and operations management, research'),
  ('CBAPA-B2', 'Mr. Rodel P. Morales', 'CBAPA', 'Business Administration', 'Assistant Professor I', 'Financial Management Coordinator', 24, 'MBA (Financial Management); CPA', 'Finance, accounting, taxation, business law'),
  ('CBAPA-B3', 'Ms. Liezl G. Castro', 'CBAPA', 'Business Administration', 'Assistant Professor I', 'Faculty', 24, 'MBA (Marketing)', 'Marketing, consumer behavior, sales'),
  ('CBAPA-B4', 'Mr. Adrian V. Ramirez', 'CBAPA', 'Business Administration', 'Instructor III', 'Faculty', 24, 'MS Business Analytics', 'Analytics, data management, information systems'),
  ('CBAPA-B5', 'Ms. Josephine L. Delos Reyes', 'CBAPA', 'Business Administration', 'Instructor III', 'Internship Coordinator', 24, 'MBA (Human Resource Management); SHRM-CP', 'HRM, governance, international business, careers'),
  ('CBAPA-B6', 'Mr. Francis Noel D. Galang', 'CBAPA', 'Business Administration', 'Instructor III', 'Faculty', 24, 'MBA (Operations Management); MS Marketing Analytics', 'Operations, marketing analytics, quantitative methods'),
  ('CILS-AD', 'Dr. Dolores R. Cayaban', 'CILS', 'Information Technology', 'Associate Professor V', 'Associate Dean', 6, 'PhD Computer Science', null),
  ('CILS-B1', 'Dr. Evelyn M. Lim', 'CILS', 'Library and Information Science', 'Associate Professor I', 'Department Chair', 15, 'PhD Library and Information Science; RL', 'Library management, research, legislation'),
  ('CILS-B3', 'Ms. Pauline A. de Guzman', 'CILS', 'Library and Information Science', 'Instructor III', 'Faculty', 24, 'MLIS; RL', 'Reference services, information literacy'),
  ('CILS-B4', 'Mr. Arvin C. Tan', 'CILS', 'Library and Information Science', 'Assistant Professor I', 'Library Technology Coordinator', 24, 'MLIS; RL', 'Library automation, digital libraries, retrieval'),
  ('CILS-T1', 'Dr. Marivic S. Pascual', 'CILS', 'Information Technology', 'Associate Professor I', 'Department Chair', 15, 'Doctor in Information Technology', 'Systems integration, IT management'),
  ('CILS-T2', 'Mr. Ramon J. Villareal', 'CILS', 'Information Technology', 'Assistant Professor I', 'Laboratory Coordinator', 24, 'Master in Information Technology; Cisco-certified', 'Networking, cloud, systems administration'),
  ('CILS-T3', 'Ms. Diane Mae R. Caballero', 'CILS', 'Information Technology', 'Instructor III', 'Faculty', 24, 'Master in Information Technology', 'Programming, web and mobile development, UX'),
  ('CILS-T4', 'Mr. Francis G. Ignacio', 'CILS', 'Information Technology', 'Assistant Professor I', 'Capstone and Practicum Coordinator', 24, 'MS Information Security', 'Information assurance and security'),
  ('CILS-T5', 'Ms. Jennifer C. Salazar', 'CILS', 'Information Technology', 'Instructor III', 'Faculty', 24, 'Master in Information Technology', 'Databases, data structures, integrative programming'),
  ('CILS-T6', 'Mr. Antonio L. Mendoza', 'CILS', 'Information Technology', 'Instructor II', 'Faculty', 24, 'Master in Information Technology; BS Applied Physics', 'Platform technologies, STS, quantitative methods'),
  ('COE-AD', 'Dr. Hillary Joy M. Rufino', 'COE', 'Secondary Education', 'Professor I', 'Associate Dean', 6, 'PhD Educational Management; LPT', null),
  ('COE-E1', 'Dr. Remedios A. Tamayo', 'COE', 'Elementary Education', 'Associate Professor I', 'Department Chair', 15, 'PhD Elementary Education; LPT', 'Curriculum, multigrade teaching, research'),
  ('COE-E2', 'Ms. Analyn F. Vasquez', 'COE', 'Elementary Education', 'Assistant Professor I', 'Faculty', 24, 'MAEd Reading; LPT', 'Reading, literacy, English language arts'),
  ('COE-E3', 'Mr. Virgilio S. Quijano', 'COE', 'Elementary Education', 'Assistant Professor I', 'Field Study and Internship Coordinator', 24, 'MAEd Mathematics; LPT', 'Mathematics and science teaching, assessment'),
  ('COE-E4', 'Ms. Josefina R. Obispo', 'COE', 'Elementary Education', 'Instructor III', 'Faculty', 24, 'MA Filipino; LPT', 'Filipino, social studies, values education'),
  ('COE-S1', 'Dr. Teresa G. Evangelista', 'COE', 'Secondary Education', 'Associate Professor II', 'Department Chair', 15, 'PhD Educational Management; LPT', 'School leadership, curriculum, the teaching profession'),
  ('COE-S11', 'Dr. Amado T. Nepomuceno', 'COE', 'Secondary Education', 'Assistant Professor II', 'Filipino Major Coordinator', 24, 'PhD Filipino; LPT', 'Linggwistika, panitikan, pagsasaling-wika'),
  ('COE-S12', 'Ms. Liwayway C. Salvador', 'COE', 'Secondary Education', 'Instructor III', 'Faculty', 24, 'MA Filipino; LPT', 'Pagtuturo ng wika at panitikan'),
  ('COE-S13', 'Mr. Emilio D. Arceo', 'COE', 'Secondary Education', 'Instructor II', 'Faculty', 24, 'MA Filipino; LPT', 'Panitikan, malikhaing pagsulat, wika'),
  ('COE-S14', 'Ms. Rosario F. Guevarra', 'COE', 'Secondary Education', 'Instructor II', 'Faculty', 24, 'MA History; LPT', 'Philippine history, Rizal studies, heritage'),
  ('COE-S15', 'Ms. Bianca Mae T. Villanueva', 'COE', 'Secondary Education', 'Instructor II', 'Faculty', 24, 'MA English Language Teaching; LPT', 'Grammar, macroskills, purposive communication'),
  ('COE-S16', 'Mr. Jonathan R. Belmonte', 'COE', 'Secondary Education', 'Instructor II', 'Faculty', 24, 'MS Mathematics Education; LPT', 'Calculus, discrete mathematics, statistics'),
  ('COE-S17', 'Mr. Alvin R. Sarmiento', 'COE', 'Secondary Education', 'Instructor I', 'Faculty', 24, 'MA History; LPT', 'Philippine history, Rizal studies'),
  ('COE-S2', 'Dr. Manuel A. Francisco', 'COE', 'Secondary Education', 'Associate Professor I', 'Field Study and Internship Coordinator', 24, 'EdD Curriculum and Instruction; LPT', 'Learner-centered teaching, assessment, field study'),
  ('COE-S4', 'Mr. Julius B. Natividad', 'COE', 'Secondary Education', 'Instructor III', 'Faculty', 24, 'MAEd Educational Technology; LPT', 'Technology for teaching and learning'),
  ('COE-S5', 'Dr. Rebecca L. Medina', 'COE', 'Secondary Education', 'Assistant Professor II', 'English Major Coordinator', 24, 'PhD English Language Education; LPT', 'Linguistics, language teaching, research'),
  ('COE-S6', 'Mr. Nathaniel C. Ortega', 'COE', 'Secondary Education', 'Instructor III', 'Faculty', 24, 'MA Literature; LPT', 'Literature, speech and theater, journalism'),
  ('COE-S7', 'Dr. Rodolfo M. Umali', 'COE', 'Secondary Education', 'Assistant Professor II', 'Mathematics Major Coordinator', 24, 'PhD Mathematics Education; LPT', 'Mathematics education, analysis, algebra'),
  ('COE-S8', 'Ms. Kimberly D. Saldana', 'COE', 'Secondary Education', 'Instructor III', 'Faculty', 24, 'MS Mathematics; LPT', 'Geometry, statistics, applied mathematics'),
  ('COE-S9', 'Mr. Rogelio O. Legaspi', 'COE', 'Secondary Education', 'Assistant Professor I', 'Faculty', 24, 'MA History; LPT', 'Philippine and world history, heritage'),
  ('CSBS-AD', 'Dr. Marissa F. Prudencio', 'CSBS', 'Psychology', 'Professor I', 'Associate Dean', 6, 'PhD Social Psychology', null),
  ('CSBS-L1', 'Dr. Ernesto V. Dimaculangan', 'CSBS', 'Political Science', 'Associate Professor I', 'Department Chair', 15, 'PhD Political Science', 'Political theory, Philippine politics'),
  ('CSBS-L2', 'Atty. Mariel S. Agustin', 'CSBS', 'Political Science', 'Assistant Professor II', 'Legal Studies Coordinator', 24, 'JD; MA Political Science; member of the Philippine Bar', 'Constitutional and public law'),
  ('CSBS-L3', 'Atty. Rafael T. Bautista', 'CSBS', 'Political Science', 'Assistant Professor I', 'Internship Coordinator', 24, 'JD; member of the Philippine Bar', 'Criminal law, civil law, advocacy'),
  ('CSBS-L4', 'Mr. Paolo D. Ilagan', 'CSBS', 'Political Science', 'Instructor III', 'Faculty', 24, 'MA International Studies', 'International relations, comparative politics'),
  ('CSBS-L5', 'Ms. Liza Marie G. Soriano', 'CSBS', 'Political Science', 'Instructor III', 'Faculty', 24, 'Master in Public Administration', 'Public administration, local governance, research'),
  ('CSBS-M1', 'Dr. Teresita L. Valdez', 'CSBS', 'Communication', 'Associate Professor I', 'Department Chair', 15, 'PhD Development Communication', 'Development communication, communication research'),
  ('CSBS-M3', 'Mr. Daniel F. Robles', 'CSBS', 'Communication', 'Instructor III', 'Media Laboratory Coordinator', 24, 'MA Media Studies (Broadcast and Film)', 'Audio, video, and digital production'),
  ('CSBS-M4', 'Ms. Patricia Anne E. Yap', 'CSBS', 'Communication', 'Assistant Professor I', 'Internship Coordinator', 24, 'MA Communication (Strategic Communication)', 'PR, advertising, organizational communication'),
  ('CSBS-P1', 'Dr. Rowena C. Dalisay', 'CSBS', 'Psychology', 'Associate Professor II', 'Department Chair', 15, 'PhD Counseling Psychology; RPsy, RGC', 'Counseling, psychopathology'),
  ('CSBS-P2', 'Ms. Kristine Joy M. Lacsamana', 'CSBS', 'Psychology', 'Assistant Professor I', 'Faculty', 24, 'MA Clinical Psychology; RPsy', 'Assessment, clinical psychology'),
  ('CSBS-P3', 'Mr. Joaquin R. Esguerra', 'CSBS', 'Psychology', 'Assistant Professor I', 'I-O Track Coordinator', 24, 'MA Industrial-Organizational Psychology; RPm', 'I-O psychology, HR, cognition at work'),
  ('CSBS-P4', 'Dr. Benedict A. Manalastas', 'CSBS', 'Psychology', 'Assistant Professor III', 'Research Coordinator', 24, 'PhD Psychology (Experimental); RPm', 'Statistics, research methods, biological psychology'),
  ('CSBS-P5', 'Ms. Angelica P. Tolentino', 'CSBS', 'Psychology', 'Instructor III', 'Faculty', 24, 'MA Developmental Psychology; RPm', 'Self and identity, gender, development'),
  ('CSBS-R1', 'Dr. Ian P. Bonilla', 'CSBS', 'Criminology', 'Associate Professor IV', 'Department Chair', 15, 'PhD Criminal Justice; RCrim', 'Criminal justice, criminological theory, research'),
  ('CSBS-R2', 'Atty. Celeste M. Rivera', 'CSBS', 'Criminology', 'Assistant Professor II', 'Faculty', 24, 'JD; RCrim; member of the Philippine Bar', 'Criminal law, procedure, evidence, human rights'),
  ('CSBS-R3', 'Mr. Herminio D. Bagasbas', 'CSBS', 'Criminology', 'Assistant Professor I', 'Internship Coordinator', 24, 'MS Criminology; RCrim; retired Police Lieutenant Colonel', 'Police administration, patrol, intelligence, security'),
  ('CSBS-R4', 'Ms. Janine F. Corpuz', 'CSBS', 'Criminology', 'Instructor III', 'Crime Laboratory Coordinator', 24, 'MS Forensic Science; RCrim', 'Criminalistics, photography, ballistics, questioned documents'),
  ('CSBS-R5', 'Mr. Rodrigo P. Salvador', 'CSBS', 'Criminology', 'Instructor III', 'Faculty', 24, 'MS Criminal Justice (Investigation); RCrim', 'Criminal investigation, traffic, fire and arson, drugs'),
  ('CSBS-R6', 'Ms. Marjorie L. Pascual', 'CSBS', 'Criminology', 'Instructor II', 'Faculty', 24, 'MA Psychology; RCrim; RPm', 'Corrections, victimology, therapeutic modalities, lie detection'),
  ('GE-G1', 'Dr. Ma. Luisa T. Pangilinan', 'GE', 'General Education', 'Associate Professor I', 'GE Department Coordinator', 15, 'PhD Philosophy', 'Logic, ethics, philosophy of religion'),
  ('GE-G10', 'Ms. Kathleen T. Robles', 'GE', 'General Education', 'Instructor III', 'Faculty', 24, 'MA Literature', 'Philippine literature, creative writing'),
  ('GE-G11', 'Ms. Danica F. Salvador', 'GE', 'General Education', 'Instructor II', 'Faculty', 24, 'MA English (Technical Communication)', 'Technical and workplace writing'),
  ('GE-G12', 'Mr. Dennis A. Cortez', 'GE', 'General Education', 'Instructor II', 'PE Coordinator', 24, 'MS Physical Education', 'Physical fitness, sports, dance'),
  ('GE-G13', 'Ms. Rowena J. Manzano', 'GE', 'General Education', 'Instructor III', 'Faculty', 24, 'MS Physical Education', 'Fitness, individual and dual sports'),
  ('GE-G14', 'Mr. Mark Joseph L. Tuazon', 'GE', 'General Education', 'Instructor II', 'Faculty', 24, 'MA Physical Education; licensed coach', 'Team sports, recreation'),
  ('GE-G17', 'Ms. Maricar L. Bacani', 'GE', 'General Education', 'Instructor II', 'NSTP Coordinator', 24, 'MA Community Development', 'NSTP, civic welfare, community service'),
  ('GE-G18', 'Mr. Ramon D. Esteban', 'GE', 'General Education', 'Instructor II', 'Faculty', 24, 'MS Physical Education', 'Outdoor recreation, sports, NSTP'),
  ('GE-G19', 'Ms. Liezel P. Corpuz', 'GE', 'General Education', 'Instructor II', 'Faculty', 24, 'MA Public Administration', 'Civic education, volunteerism, local governance'),
  ('GE-G2', 'Mr. Bernardo C. Aquino', 'GE', 'General Education', 'Instructor III', 'Faculty', 24, 'MA Philosophy', 'Critical thinking, ethics'),
  ('GE-G4', 'Ms. Angelica R. Soriano', 'GE', 'General Education', 'Instructor III', 'Faculty', 24, 'MA Philosophy', 'Logic, critical thinking'),
  ('GE-G6', 'Mr. Lorenzo P. Galvez', 'GE', 'General Education', 'Instructor III', 'Faculty', 24, 'MFA Visual Arts', 'Art history, visual arts, Philippine arts'),
  ('GE-G8', 'Dr. Rosemarie D. Aguilar', 'GE', 'General Education', 'Assistant Professor I', 'Writing Coordinator', 24, 'PhD Literature', 'Philippine and world literature'),
  ('GE-G9', 'Mr. Joshua M. Cabanilla', 'GE', 'General Education', 'Instructor III', 'Faculty', 24, 'MA English Language Studies', 'Professional and technical writing, editing'),
  ('RE-RE1', 'Dr. Elijah M. Sablan', 'RE', 'Religious Education', 'Associate Professor I', 'Religious Education Coordinator', 15, null, null),
  ('RE-RE2', 'Mr. Joseph A. Malabanan', 'RE', 'Religious Education', 'Instructor III', 'Faculty', 24, null, null),
  ('RE-RE3', 'Ms. Esther Joy C. Paguio', 'RE', 'Religious Education', 'Instructor III', 'Faculty', 24, null, null),
  ('RE-RE4', 'Mr. Daniel S. Macalintal', 'RE', 'Religious Education', 'Instructor II', 'Faculty', 24, null, null),
  ('RE-RE5', 'Mr. Benjamin T. Cuevas', 'RE', 'Religious Education', 'Instructor II', 'Faculty', 24, null, null),
  ('RE-RE6', 'Ms. Ruth Anne L. Sarte', 'RE', 'Religious Education', 'Instructor II', 'Faculty', 24, null, null)
on conflict (key) do update set name = excluded.name, college = excluded.college, department = excluded.department, rank = excluded.rank, designation = excluded.designation, max_lu = excluded.max_lu, degree = excluded.degree, specialization = coalesce(public.faculty.specialization, excluded.specialization);
-- Faculty keys that changed: move typed specializations and chosen teachers to the new keys.
update public.faculty n set specialization = o.specialization from public.faculty o, (values ('CBE-A1', 'CBAPA-A1'), ('CBE-A2', 'CBAPA-A2'), ('CBE-A3', 'CBAPA-A3'), ('CBE-A4', 'CBAPA-A4'), ('CBE-A5', 'CBAPA-A5'), ('CBE-AD', 'CBAPA-AD'), ('CBE-B1', 'CBAPA-B1'), ('CBE-B2', 'CBAPA-B2'), ('CBE-B3', 'CBAPA-B3'), ('CBE-B4', 'CBAPA-B4'), ('CBE-B5', 'CBAPA-B5'), ('CBE-B6', 'CBAPA-B6'), ('CBE-H1', 'CBAPA-H1'), ('CBE-H2', 'CBAPA-H2'), ('CBE-H3', 'CBAPA-H3'), ('CBE-H4', 'CBAPA-H4'), ('CBE-H5', 'CBAPA-H5'), ('CCJPS-AD', 'CSBS-R1'), ('CCJPS-D1', 'CBAPA-D1'), ('CCJPS-D2', 'CBAPA-D2'), ('CCJPS-D3', 'CBAPA-D3'), ('CCJPS-D4', 'CBAPA-D4'), ('CCJPS-R2', 'CSBS-R2'), ('CCJPS-R3', 'CSBS-R3'), ('CCJPS-R4', 'CSBS-R4'), ('CCJPS-R5', 'CSBS-R5'), ('CCJPS-R6', 'CSBS-R6'), ('CCJPS-W1', 'CSBS-W1'), ('CCJPS-W2', 'CSBS-W2'), ('CCJPS-W3', 'CSBS-W3'), ('CCJPS-W4', 'CSBS-W4'), ('CICS-AD', 'CILS-AD'), ('CICS-B1', 'CILS-B1'), ('CICS-B3', 'CILS-B3'), ('CICS-B4', 'CILS-B4'), ('CICS-T1', 'CILS-T1'), ('CICS-T2', 'CILS-T2'), ('CICS-T3', 'CILS-T3'), ('CICS-T4', 'CILS-T4'), ('CICS-T5', 'CILS-T5'), ('CICS-T6', 'CILS-T6'), ('CSS-AD', 'CSBS-AD'), ('CSS-L1', 'CSBS-L1'), ('CSS-L2', 'CSBS-L2'), ('CSS-L3', 'CSBS-L3'), ('CSS-L4', 'CSBS-L4'), ('CSS-M1', 'CSBS-M1'), ('CSS-M3', 'CSBS-M3'), ('CSS-M4', 'CSBS-M4'), ('CSS-P1', 'CSBS-P1'), ('CSS-P2', 'CSBS-P2'), ('CSS-P3', 'CSBS-P3'), ('CSS-P4', 'CSBS-P4'), ('CSS-P5', 'CSBS-P5')) as r(old_key, new_key)
  where o.key = r.old_key and n.key = r.new_key and o.specialization is not null;
update public.classes c set plan_teacher = r.new_key from (values ('CBE-A1', 'CBAPA-A1'), ('CBE-A2', 'CBAPA-A2'), ('CBE-A3', 'CBAPA-A3'), ('CBE-A4', 'CBAPA-A4'), ('CBE-A5', 'CBAPA-A5'), ('CBE-AD', 'CBAPA-AD'), ('CBE-B1', 'CBAPA-B1'), ('CBE-B2', 'CBAPA-B2'), ('CBE-B3', 'CBAPA-B3'), ('CBE-B4', 'CBAPA-B4'), ('CBE-B5', 'CBAPA-B5'), ('CBE-B6', 'CBAPA-B6'), ('CBE-H1', 'CBAPA-H1'), ('CBE-H2', 'CBAPA-H2'), ('CBE-H3', 'CBAPA-H3'), ('CBE-H4', 'CBAPA-H4'), ('CBE-H5', 'CBAPA-H5'), ('CCJPS-AD', 'CSBS-R1'), ('CCJPS-D1', 'CBAPA-D1'), ('CCJPS-D2', 'CBAPA-D2'), ('CCJPS-D3', 'CBAPA-D3'), ('CCJPS-D4', 'CBAPA-D4'), ('CCJPS-R2', 'CSBS-R2'), ('CCJPS-R3', 'CSBS-R3'), ('CCJPS-R4', 'CSBS-R4'), ('CCJPS-R5', 'CSBS-R5'), ('CCJPS-R6', 'CSBS-R6'), ('CCJPS-W1', 'CSBS-W1'), ('CCJPS-W2', 'CSBS-W2'), ('CCJPS-W3', 'CSBS-W3'), ('CCJPS-W4', 'CSBS-W4'), ('CICS-AD', 'CILS-AD'), ('CICS-B1', 'CILS-B1'), ('CICS-B3', 'CILS-B3'), ('CICS-B4', 'CILS-B4'), ('CICS-T1', 'CILS-T1'), ('CICS-T2', 'CILS-T2'), ('CICS-T3', 'CILS-T3'), ('CICS-T4', 'CILS-T4'), ('CICS-T5', 'CILS-T5'), ('CICS-T6', 'CILS-T6'), ('CSS-AD', 'CSBS-AD'), ('CSS-L1', 'CSBS-L1'), ('CSS-L2', 'CSBS-L2'), ('CSS-L3', 'CSBS-L3'), ('CSS-L4', 'CSBS-L4'), ('CSS-M1', 'CSBS-M1'), ('CSS-M3', 'CSBS-M3'), ('CSS-M4', 'CSBS-M4'), ('CSS-P1', 'CSBS-P1'), ('CSS-P2', 'CSBS-P2'), ('CSS-P3', 'CSBS-P3'), ('CSS-P4', 'CSBS-P4'), ('CSS-P5', 'CSBS-P5')) as r(old_key, new_key) where c.plan_teacher = r.old_key;
update public.teacher_changes t set teacher = r.new_key from (values ('CBE-A1', 'CBAPA-A1'), ('CBE-A2', 'CBAPA-A2'), ('CBE-A3', 'CBAPA-A3'), ('CBE-A4', 'CBAPA-A4'), ('CBE-A5', 'CBAPA-A5'), ('CBE-AD', 'CBAPA-AD'), ('CBE-B1', 'CBAPA-B1'), ('CBE-B2', 'CBAPA-B2'), ('CBE-B3', 'CBAPA-B3'), ('CBE-B4', 'CBAPA-B4'), ('CBE-B5', 'CBAPA-B5'), ('CBE-B6', 'CBAPA-B6'), ('CBE-H1', 'CBAPA-H1'), ('CBE-H2', 'CBAPA-H2'), ('CBE-H3', 'CBAPA-H3'), ('CBE-H4', 'CBAPA-H4'), ('CBE-H5', 'CBAPA-H5'), ('CCJPS-AD', 'CSBS-R1'), ('CCJPS-D1', 'CBAPA-D1'), ('CCJPS-D2', 'CBAPA-D2'), ('CCJPS-D3', 'CBAPA-D3'), ('CCJPS-D4', 'CBAPA-D4'), ('CCJPS-R2', 'CSBS-R2'), ('CCJPS-R3', 'CSBS-R3'), ('CCJPS-R4', 'CSBS-R4'), ('CCJPS-R5', 'CSBS-R5'), ('CCJPS-R6', 'CSBS-R6'), ('CCJPS-W1', 'CSBS-W1'), ('CCJPS-W2', 'CSBS-W2'), ('CCJPS-W3', 'CSBS-W3'), ('CCJPS-W4', 'CSBS-W4'), ('CICS-AD', 'CILS-AD'), ('CICS-B1', 'CILS-B1'), ('CICS-B3', 'CILS-B3'), ('CICS-B4', 'CILS-B4'), ('CICS-T1', 'CILS-T1'), ('CICS-T2', 'CILS-T2'), ('CICS-T3', 'CILS-T3'), ('CICS-T4', 'CILS-T4'), ('CICS-T5', 'CILS-T5'), ('CICS-T6', 'CILS-T6'), ('CSS-AD', 'CSBS-AD'), ('CSS-L1', 'CSBS-L1'), ('CSS-L2', 'CSBS-L2'), ('CSS-L3', 'CSBS-L3'), ('CSS-L4', 'CSBS-L4'), ('CSS-M1', 'CSBS-M1'), ('CSS-M3', 'CSBS-M3'), ('CSS-M4', 'CSBS-M4'), ('CSS-P1', 'CSBS-P1'), ('CSS-P2', 'CSBS-P2'), ('CSS-P3', 'CSBS-P3'), ('CSS-P4', 'CSBS-P4'), ('CSS-P5', 'CSBS-P5')) as r(old_key, new_key) where t.teacher = r.old_key;
update public.ge_decisions t set teacher = r.new_key from (values ('CBE-A1', 'CBAPA-A1'), ('CBE-A2', 'CBAPA-A2'), ('CBE-A3', 'CBAPA-A3'), ('CBE-A4', 'CBAPA-A4'), ('CBE-A5', 'CBAPA-A5'), ('CBE-AD', 'CBAPA-AD'), ('CBE-B1', 'CBAPA-B1'), ('CBE-B2', 'CBAPA-B2'), ('CBE-B3', 'CBAPA-B3'), ('CBE-B4', 'CBAPA-B4'), ('CBE-B5', 'CBAPA-B5'), ('CBE-B6', 'CBAPA-B6'), ('CBE-H1', 'CBAPA-H1'), ('CBE-H2', 'CBAPA-H2'), ('CBE-H3', 'CBAPA-H3'), ('CBE-H4', 'CBAPA-H4'), ('CBE-H5', 'CBAPA-H5'), ('CCJPS-AD', 'CSBS-R1'), ('CCJPS-D1', 'CBAPA-D1'), ('CCJPS-D2', 'CBAPA-D2'), ('CCJPS-D3', 'CBAPA-D3'), ('CCJPS-D4', 'CBAPA-D4'), ('CCJPS-R2', 'CSBS-R2'), ('CCJPS-R3', 'CSBS-R3'), ('CCJPS-R4', 'CSBS-R4'), ('CCJPS-R5', 'CSBS-R5'), ('CCJPS-R6', 'CSBS-R6'), ('CCJPS-W1', 'CSBS-W1'), ('CCJPS-W2', 'CSBS-W2'), ('CCJPS-W3', 'CSBS-W3'), ('CCJPS-W4', 'CSBS-W4'), ('CICS-AD', 'CILS-AD'), ('CICS-B1', 'CILS-B1'), ('CICS-B3', 'CILS-B3'), ('CICS-B4', 'CILS-B4'), ('CICS-T1', 'CILS-T1'), ('CICS-T2', 'CILS-T2'), ('CICS-T3', 'CILS-T3'), ('CICS-T4', 'CILS-T4'), ('CICS-T5', 'CILS-T5'), ('CICS-T6', 'CILS-T6'), ('CSS-AD', 'CSBS-AD'), ('CSS-L1', 'CSBS-L1'), ('CSS-L2', 'CSBS-L2'), ('CSS-L3', 'CSBS-L3'), ('CSS-L4', 'CSBS-L4'), ('CSS-M1', 'CSBS-M1'), ('CSS-M3', 'CSBS-M3'), ('CSS-M4', 'CSBS-M4'), ('CSS-P1', 'CSBS-P1'), ('CSS-P2', 'CSBS-P2'), ('CSS-P3', 'CSBS-P3'), ('CSS-P4', 'CSBS-P4'), ('CSS-P5', 'CSBS-P5')) as r(old_key, new_key) where t.teacher = r.old_key;
update public.staff t set faculty_key = r.new_key from (values ('CBE-A1', 'CBAPA-A1'), ('CBE-A2', 'CBAPA-A2'), ('CBE-A3', 'CBAPA-A3'), ('CBE-A4', 'CBAPA-A4'), ('CBE-A5', 'CBAPA-A5'), ('CBE-AD', 'CBAPA-AD'), ('CBE-B1', 'CBAPA-B1'), ('CBE-B2', 'CBAPA-B2'), ('CBE-B3', 'CBAPA-B3'), ('CBE-B4', 'CBAPA-B4'), ('CBE-B5', 'CBAPA-B5'), ('CBE-B6', 'CBAPA-B6'), ('CBE-H1', 'CBAPA-H1'), ('CBE-H2', 'CBAPA-H2'), ('CBE-H3', 'CBAPA-H3'), ('CBE-H4', 'CBAPA-H4'), ('CBE-H5', 'CBAPA-H5'), ('CCJPS-AD', 'CSBS-R1'), ('CCJPS-D1', 'CBAPA-D1'), ('CCJPS-D2', 'CBAPA-D2'), ('CCJPS-D3', 'CBAPA-D3'), ('CCJPS-D4', 'CBAPA-D4'), ('CCJPS-R2', 'CSBS-R2'), ('CCJPS-R3', 'CSBS-R3'), ('CCJPS-R4', 'CSBS-R4'), ('CCJPS-R5', 'CSBS-R5'), ('CCJPS-R6', 'CSBS-R6'), ('CCJPS-W1', 'CSBS-W1'), ('CCJPS-W2', 'CSBS-W2'), ('CCJPS-W3', 'CSBS-W3'), ('CCJPS-W4', 'CSBS-W4'), ('CICS-AD', 'CILS-AD'), ('CICS-B1', 'CILS-B1'), ('CICS-B3', 'CILS-B3'), ('CICS-B4', 'CILS-B4'), ('CICS-T1', 'CILS-T1'), ('CICS-T2', 'CILS-T2'), ('CICS-T3', 'CILS-T3'), ('CICS-T4', 'CILS-T4'), ('CICS-T5', 'CILS-T5'), ('CICS-T6', 'CILS-T6'), ('CSS-AD', 'CSBS-AD'), ('CSS-L1', 'CSBS-L1'), ('CSS-L2', 'CSBS-L2'), ('CSS-L3', 'CSBS-L3'), ('CSS-L4', 'CSBS-L4'), ('CSS-M1', 'CSBS-M1'), ('CSS-M3', 'CSBS-M3'), ('CSS-M4', 'CSBS-M4'), ('CSS-P1', 'CSBS-P1'), ('CSS-P2', 'CSBS-P2'), ('CSS-P3', 'CSBS-P3'), ('CSS-P4', 'CSBS-P4'), ('CSS-P5', 'CSBS-P5')) as r(old_key, new_key) where t.faculty_key = r.old_key
  and not exists (select 1 from public.staff x where x.faculty_key = r.new_key);
-- College codes follow the departments.
update public.staff s set college = d.college from (values ('Accountancy', 'CBAPA'), ('Business Administration', 'CBAPA'), ('Communication', 'CSBS'), ('Criminology', 'CSBS'), ('Elementary Education', 'COE'), ('General Education', 'GE'), ('Information Technology', 'CILS'), ('Library and Information Science', 'CILS'), ('Political Science', 'CSBS'), ('Psychology', 'CSBS'), ('Religious Education', 'RE'), ('Secondary Education', 'COE')) as d(department, college) where s.role = 'chair' and s.department = d.department;
update public.staff set college = case college when 'CSS' then 'CSBS' when 'CICS' then 'CILS' when 'CISC' then 'CILS'
  when 'CBE' then 'CBAPA' else college end where role = 'associate_dean';
update public.ge_requests t set college = d.college from (values ('Accountancy', 'CBAPA'), ('Business Administration', 'CBAPA'), ('Communication', 'CSBS'), ('Criminology', 'CSBS'), ('Elementary Education', 'COE'), ('General Education', 'GE'), ('Information Technology', 'CILS'), ('Library and Information Science', 'CILS'), ('Political Science', 'CSBS'), ('Psychology', 'CSBS'), ('Religious Education', 'RE'), ('Secondary Education', 'COE')) as d(department, college) where t.department = d.department;
update public.instructor_requests t set college = d.college from (values ('Accountancy', 'CBAPA'), ('Business Administration', 'CBAPA'), ('Communication', 'CSBS'), ('Criminology', 'CSBS'), ('Elementary Education', 'COE'), ('General Education', 'GE'), ('Information Technology', 'CILS'), ('Library and Information Science', 'CILS'), ('Political Science', 'CSBS'), ('Psychology', 'CSBS'), ('Religious Education', 'RE'), ('Secondary Education', 'COE')) as d(department, college) where t.department = d.department;
update public.submissions t set college = d.college from (values ('Accountancy', 'CBAPA'), ('Business Administration', 'CBAPA'), ('Communication', 'CSBS'), ('Criminology', 'CSBS'), ('Elementary Education', 'COE'), ('General Education', 'GE'), ('Information Technology', 'CILS'), ('Library and Information Science', 'CILS'), ('Political Science', 'CSBS'), ('Psychology', 'CSBS'), ('Religious Education', 'RE'), ('Secondary Education', 'COE')) as d(department, college) where t.department = d.department;
-- Faculty no longer in the plans: clear the classes given to them, then remove them.
update public.classes set plan_teacher = null where plan_teacher is not null and plan_teacher not in (select key from (values ('CBAPA-A1'), ('CBAPA-A2'), ('CBAPA-A3'), ('CBAPA-A4'), ('CBAPA-A5'), ('CBAPA-AD'), ('CBAPA-B1'), ('CBAPA-B2'), ('CBAPA-B3'), ('CBAPA-B4'), ('CBAPA-B5'), ('CBAPA-B6'), ('CILS-AD'), ('CILS-B1'), ('CILS-B3'), ('CILS-B4'), ('CILS-T1'), ('CILS-T2'), ('CILS-T3'), ('CILS-T4'), ('CILS-T5'), ('CILS-T6'), ('COE-AD'), ('COE-E1'), ('COE-E2'), ('COE-E3'), ('COE-E4'), ('COE-S1'), ('COE-S11'), ('COE-S12'), ('COE-S13'), ('COE-S14'), ('COE-S15'), ('COE-S16'), ('COE-S17'), ('COE-S2'), ('COE-S4'), ('COE-S5'), ('COE-S6'), ('COE-S7'), ('COE-S8'), ('COE-S9'), ('CSBS-AD'), ('CSBS-L1'), ('CSBS-L2'), ('CSBS-L3'), ('CSBS-L4'), ('CSBS-L5'), ('CSBS-M1'), ('CSBS-M3'), ('CSBS-M4'), ('CSBS-P1'), ('CSBS-P2'), ('CSBS-P3'), ('CSBS-P4'), ('CSBS-P5'), ('CSBS-R1'), ('CSBS-R2'), ('CSBS-R3'), ('CSBS-R4'), ('CSBS-R5'), ('CSBS-R6'), ('GE-G1'), ('GE-G10'), ('GE-G11'), ('GE-G12'), ('GE-G13'), ('GE-G14'), ('GE-G17'), ('GE-G18'), ('GE-G19'), ('GE-G2'), ('GE-G4'), ('GE-G6'), ('GE-G8'), ('GE-G9'), ('RE-RE1'), ('RE-RE2'), ('RE-RE3'), ('RE-RE4'), ('RE-RE5'), ('RE-RE6')) as s(key));
delete from public.teacher_changes where teacher is not null and teacher not in (select key from (values ('CBAPA-A1'), ('CBAPA-A2'), ('CBAPA-A3'), ('CBAPA-A4'), ('CBAPA-A5'), ('CBAPA-AD'), ('CBAPA-B1'), ('CBAPA-B2'), ('CBAPA-B3'), ('CBAPA-B4'), ('CBAPA-B5'), ('CBAPA-B6'), ('CILS-AD'), ('CILS-B1'), ('CILS-B3'), ('CILS-B4'), ('CILS-T1'), ('CILS-T2'), ('CILS-T3'), ('CILS-T4'), ('CILS-T5'), ('CILS-T6'), ('COE-AD'), ('COE-E1'), ('COE-E2'), ('COE-E3'), ('COE-E4'), ('COE-S1'), ('COE-S11'), ('COE-S12'), ('COE-S13'), ('COE-S14'), ('COE-S15'), ('COE-S16'), ('COE-S17'), ('COE-S2'), ('COE-S4'), ('COE-S5'), ('COE-S6'), ('COE-S7'), ('COE-S8'), ('COE-S9'), ('CSBS-AD'), ('CSBS-L1'), ('CSBS-L2'), ('CSBS-L3'), ('CSBS-L4'), ('CSBS-L5'), ('CSBS-M1'), ('CSBS-M3'), ('CSBS-M4'), ('CSBS-P1'), ('CSBS-P2'), ('CSBS-P3'), ('CSBS-P4'), ('CSBS-P5'), ('CSBS-R1'), ('CSBS-R2'), ('CSBS-R3'), ('CSBS-R4'), ('CSBS-R5'), ('CSBS-R6'), ('GE-G1'), ('GE-G10'), ('GE-G11'), ('GE-G12'), ('GE-G13'), ('GE-G14'), ('GE-G17'), ('GE-G18'), ('GE-G19'), ('GE-G2'), ('GE-G4'), ('GE-G6'), ('GE-G8'), ('GE-G9'), ('RE-RE1'), ('RE-RE2'), ('RE-RE3'), ('RE-RE4'), ('RE-RE5'), ('RE-RE6')) as s(key));
update public.ge_decisions set teacher = null where teacher is not null and teacher not in (select key from (values ('CBAPA-A1'), ('CBAPA-A2'), ('CBAPA-A3'), ('CBAPA-A4'), ('CBAPA-A5'), ('CBAPA-AD'), ('CBAPA-B1'), ('CBAPA-B2'), ('CBAPA-B3'), ('CBAPA-B4'), ('CBAPA-B5'), ('CBAPA-B6'), ('CILS-AD'), ('CILS-B1'), ('CILS-B3'), ('CILS-B4'), ('CILS-T1'), ('CILS-T2'), ('CILS-T3'), ('CILS-T4'), ('CILS-T5'), ('CILS-T6'), ('COE-AD'), ('COE-E1'), ('COE-E2'), ('COE-E3'), ('COE-E4'), ('COE-S1'), ('COE-S11'), ('COE-S12'), ('COE-S13'), ('COE-S14'), ('COE-S15'), ('COE-S16'), ('COE-S17'), ('COE-S2'), ('COE-S4'), ('COE-S5'), ('COE-S6'), ('COE-S7'), ('COE-S8'), ('COE-S9'), ('CSBS-AD'), ('CSBS-L1'), ('CSBS-L2'), ('CSBS-L3'), ('CSBS-L4'), ('CSBS-L5'), ('CSBS-M1'), ('CSBS-M3'), ('CSBS-M4'), ('CSBS-P1'), ('CSBS-P2'), ('CSBS-P3'), ('CSBS-P4'), ('CSBS-P5'), ('CSBS-R1'), ('CSBS-R2'), ('CSBS-R3'), ('CSBS-R4'), ('CSBS-R5'), ('CSBS-R6'), ('GE-G1'), ('GE-G10'), ('GE-G11'), ('GE-G12'), ('GE-G13'), ('GE-G14'), ('GE-G17'), ('GE-G18'), ('GE-G19'), ('GE-G2'), ('GE-G4'), ('GE-G6'), ('GE-G8'), ('GE-G9'), ('RE-RE1'), ('RE-RE2'), ('RE-RE3'), ('RE-RE4'), ('RE-RE5'), ('RE-RE6')) as s(key));
delete from public.faculty where key not in (select key from (values ('CBAPA-A1'), ('CBAPA-A2'), ('CBAPA-A3'), ('CBAPA-A4'), ('CBAPA-A5'), ('CBAPA-AD'), ('CBAPA-B1'), ('CBAPA-B2'), ('CBAPA-B3'), ('CBAPA-B4'), ('CBAPA-B5'), ('CBAPA-B6'), ('CILS-AD'), ('CILS-B1'), ('CILS-B3'), ('CILS-B4'), ('CILS-T1'), ('CILS-T2'), ('CILS-T3'), ('CILS-T4'), ('CILS-T5'), ('CILS-T6'), ('COE-AD'), ('COE-E1'), ('COE-E2'), ('COE-E3'), ('COE-E4'), ('COE-S1'), ('COE-S11'), ('COE-S12'), ('COE-S13'), ('COE-S14'), ('COE-S15'), ('COE-S16'), ('COE-S17'), ('COE-S2'), ('COE-S4'), ('COE-S5'), ('COE-S6'), ('COE-S7'), ('COE-S8'), ('COE-S9'), ('CSBS-AD'), ('CSBS-L1'), ('CSBS-L2'), ('CSBS-L3'), ('CSBS-L4'), ('CSBS-L5'), ('CSBS-M1'), ('CSBS-M3'), ('CSBS-M4'), ('CSBS-P1'), ('CSBS-P2'), ('CSBS-P3'), ('CSBS-P4'), ('CSBS-P5'), ('CSBS-R1'), ('CSBS-R2'), ('CSBS-R3'), ('CSBS-R4'), ('CSBS-R5'), ('CSBS-R6'), ('GE-G1'), ('GE-G10'), ('GE-G11'), ('GE-G12'), ('GE-G13'), ('GE-G14'), ('GE-G17'), ('GE-G18'), ('GE-G19'), ('GE-G2'), ('GE-G4'), ('GE-G6'), ('GE-G8'), ('GE-G9'), ('RE-RE1'), ('RE-RE2'), ('RE-RE3'), ('RE-RE4'), ('RE-RE5'), ('RE-RE6')) as s(key));
insert into public.classes (id, sem, course, section, program, college, department, is_ge, plan_teacher, house_dept, house_college) values
  ('S1-ACC101-BSA1', 1, 'ACC 101', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-BUS101-BSA1', 1, 'BUS 101', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-SOCS195-BSA1', 1, 'SOCS 195', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Political Science', 'CSBS'),
  ('S1-PE101-BSA1', 1, 'PE 101', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-BSA1', 1, 'CWTS 101', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BSA1', 1, 'UNI 103', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Accountancy', 'CBAPA'),
  ('S1-REL103A-BSA1', 1, 'REL 103A', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Religious Education', 'RE'),
  ('S1-FIL207-BSA1', 1, 'FIL 207', 'BSA 1', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Secondary Education', 'COE'),
  ('S1-ACC201-BSA2', 1, 'ACC 201', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC210-BSA2', 1, 'ACC 210', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC221-BSA2', 1, 'ACC 221', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-PSYC160-BSA2', 1, 'PSYC 160', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Psychology', 'CSBS'),
  ('S1-GAD171-BSA2', 1, 'GAD 171', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Psychology', 'CSBS'),
  ('S1-PE201-BSA2', 1, 'PE 201', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BSA2', 1, 'REL 203A', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Religious Education', 'RE'),
  ('S1-STS180-BSA2', 1, 'STS 180', 'BSA 2', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Information Technology', 'CILS'),
  ('S1-ACC203-BSA3', 1, 'ACC 203', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC231-BSA3', 1, 'ACC 231', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC241-BSA3', 1, 'ACC 241', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC250-BSA3', 1, 'ACC 250', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC301-BSA3', 1, 'ACC 301', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC222-BSA3', 1, 'ACC 222', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-PHIL190-BSA3', 1, 'PHIL 190', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BSA3', 1, 'REL 303A', 'BSA 3', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Religious Education', 'RE'),
  ('S1-ACC312-BSA4', 1, 'ACC 312', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC303-BSA4', 1, 'ACC 303', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC313-BSA4', 1, 'ACC 313', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC341-BSA4', 1, 'ACC 341', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-ACC410-BSA4', 1, 'ACC 410', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', false, null, null, null),
  ('S1-HIST201-BSA4', 1, 'HIST 201', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Secondary Education', 'COE'),
  ('S1-ENGL302-BSA4', 1, 'ENGL 302', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', true, null, 'General Education', 'GE'),
  ('S1-REL403-BSA4', 1, 'REL 403', 'BSA 4', 'BSA', 'CBAPA', 'Accountancy', true, null, 'Religious Education', 'RE'),
  ('S1-BUS101-BSBA1', 1, 'BUS 101', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-BUS110-BSBA1', 1, 'BUS 110', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-PSYC160-BSBA1', 1, 'PSYC 160', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Psychology', 'CSBS'),
  ('S1-PE101-BSBA1', 1, 'PE 101', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-BSBA1', 1, 'CWTS 101', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BSBA1', 1, 'UNI 103', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Business Administration', 'CBAPA'),
  ('S1-REL103A-BSBA1', 1, 'REL 103A', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Religious Education', 'RE'),
  ('S1-FIL207-BSBA1', 1, 'FIL 207', 'BSBA 1', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Secondary Education', 'COE'),
  ('S1-BUS121-BSBA2', 1, 'BUS 121', 'BSBA 2', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-BUS201-BSBA2', 1, 'BUS 201', 'BSBA 2', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-BUS210-BSBA2', 1, 'BUS 210', 'BSBA 2', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-STS180-BSBA2', 1, 'STS 180', 'BSBA 2', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Information Technology', 'CILS'),
  ('S1-PE201-BSBA2', 1, 'PE 201', 'BSBA 2', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BSBA2', 1, 'REL 203A', 'BSBA 2', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Religious Education', 'RE'),
  ('S1-BUS220-BSBA3', 1, 'BUS 220', 'BSBA 3', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-BUS230-BSBA3', 1, 'BUS 230', 'BSBA 3', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-FM301-BSBA3', 1, 'FM 301', 'BSBA 3', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-FM303-BSBA3', 1, 'FM 303', 'BSBA 3', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-PHIL220-BSBA3', 1, 'PHIL 220', 'BSBA 3', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'General Education', 'GE'),
  ('S1-ARTS101-BSBA3', 1, 'ARTS 101', 'BSBA 3', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BSBA3', 1, 'REL 303A', 'BSBA 3', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Religious Education', 'RE'),
  ('S1-BUS302-BSBA4', 1, 'BUS 302', 'BSBA 4', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-BUS304-BSBA4', 1, 'BUS 304', 'BSBA 4', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-FM401-BSBA4', 1, 'FM 401', 'BSBA 4', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-FM402-BSBA4', 1, 'FM 402', 'BSBA 4', 'BSBA', 'CBAPA', 'Business Administration', false, null, null, null),
  ('S1-REL403-BSBA4', 1, 'REL 403', 'BSBA 4', 'BSBA', 'CBAPA', 'Business Administration', true, null, 'Religious Education', 'RE'),
  ('S1-CCS101-BSIT1', 1, 'CCS 101', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-CCS102-BSIT1', 1, 'CCS 102', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT110-BSIT1', 1, 'IT 110', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-COMM120-BSIT1', 1, 'COMM 120', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', true, null, 'Communication', 'CSBS'),
  ('S1-PE101-BSIT1', 1, 'PE 101', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-BSIT1', 1, 'CWTS 101', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BSIT1', 1, 'UNI 103', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', true, null, 'Information Technology', 'CILS'),
  ('S1-REL103A-BSIT1', 1, 'REL 103A', 'BSIT 1', 'BSIT', 'CILS', 'Information Technology', true, null, 'Religious Education', 'RE'),
  ('S1-CCS201-BSIT2', 1, 'CCS 201', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT210-BSIT2', 1, 'IT 210', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT230-BSIT2', 1, 'IT 230', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-STS180-BSIT2', 1, 'STS 180', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', true, null, 'Information Technology', 'CILS'),
  ('S1-SOCS195-BSIT2', 1, 'SOCS 195', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', true, null, 'Political Science', 'CSBS'),
  ('S1-PE201-BSIT2', 1, 'PE 201', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BSIT2', 1, 'REL 203A', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', true, null, 'Religious Education', 'RE'),
  ('S1-PSYC160-BSIT2', 1, 'PSYC 160', 'BSIT 2', 'BSIT', 'CILS', 'Information Technology', true, null, 'Psychology', 'CSBS'),
  ('S1-IT250-BSIT3', 1, 'IT 250', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT310-BSIT3', 1, 'IT 310', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT330-BSIT3', 1, 'IT 330', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT360-BSIT3', 1, 'IT 360', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT370-BSIT3', 1, 'IT 370', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-ENGL302-BSIT3', 1, 'ENGL 302', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', true, null, 'General Education', 'GE'),
  ('S1-PHIL190-BSIT3', 1, 'PHIL 190', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BSIT3', 1, 'REL 303A', 'BSIT 3', 'BSIT', 'CILS', 'Information Technology', true, null, 'Religious Education', 'RE'),
  ('S1-IT430-BSIT4', 1, 'IT 430', 'BSIT 4', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT390-BSIT4', 1, 'IT 390', 'BSIT 4', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-IT410-BSIT4', 1, 'IT 410', 'BSIT 4', 'BSIT', 'CILS', 'Information Technology', false, null, null, null),
  ('S1-HIST201-BSIT4', 1, 'HIST 201', 'BSIT 4', 'BSIT', 'CILS', 'Information Technology', true, null, 'Secondary Education', 'COE'),
  ('S1-HIST220-BSIT4', 1, 'HIST 220', 'BSIT 4', 'BSIT', 'CILS', 'Information Technology', true, null, 'Secondary Education', 'COE'),
  ('S1-GAD171-BSIT4', 1, 'GAD 171', 'BSIT 4', 'BSIT', 'CILS', 'Information Technology', true, null, 'Psychology', 'CSBS'),
  ('S1-REL403-BSIT4', 1, 'REL 403', 'BSIT 4', 'BSIT', 'CILS', 'Information Technology', true, null, 'Religious Education', 'RE'),
  ('S1-LIS101-BLIS1', 1, 'LIS 101', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS102-BLIS1', 1, 'LIS 102', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-COMM120-BLIS1', 1, 'COMM 120', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Communication', 'CSBS'),
  ('S1-MATH180-BLIS1', 1, 'MATH 180', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Secondary Education', 'COE'),
  ('S1-PE101-BLIS1', 1, 'PE 101', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-BLIS1', 1, 'CWTS 101', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BLIS1', 1, 'UNI 103', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Library and Information Science', 'CILS'),
  ('S1-REL103A-BLIS1', 1, 'REL 103A', 'BLIS 1', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Religious Education', 'RE'),
  ('S1-LIS201-BLIS2', 1, 'LIS 201', 'BLIS 2', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS211-BLIS2', 1, 'LIS 211', 'BLIS 2', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS230-BLIS2', 1, 'LIS 230', 'BLIS 2', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-SOCS195-BLIS2', 1, 'SOCS 195', 'BLIS 2', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Political Science', 'CSBS'),
  ('S1-ENGL302-BLIS2', 1, 'ENGL 302', 'BLIS 2', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'General Education', 'GE'),
  ('S1-PE201-BLIS2', 1, 'PE 201', 'BLIS 2', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BLIS2', 1, 'REL 203A', 'BLIS 2', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Religious Education', 'RE'),
  ('S1-LIS220-BLIS3', 1, 'LIS 220', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS240-BLIS3', 1, 'LIS 240', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS301-BLIS3', 1, 'LIS 301', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS304-BLIS3', 1, 'LIS 304', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS330-BLIS3', 1, 'LIS 330', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-PHIL190-BLIS3', 1, 'PHIL 190', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'General Education', 'GE'),
  ('S1-ARTS101-BLIS3', 1, 'ARTS 101', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BLIS3', 1, 'REL 303A', 'BLIS 3', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Religious Education', 'RE'),
  ('S1-LIS410-BLIS4', 1, 'LIS 410', 'BLIS 4', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-LIS320-BLIS4', 1, 'LIS 320', 'BLIS 4', 'BLIS', 'CILS', 'Library and Information Science', false, null, null, null),
  ('S1-GAD171-BLIS4', 1, 'GAD 171', 'BLIS 4', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Psychology', 'CSBS'),
  ('S1-REL403-BLIS4', 1, 'REL 403', 'BLIS 4', 'BLIS', 'CILS', 'Library and Information Science', true, null, 'Religious Education', 'RE'),
  ('S1-ED101-BEEd1', 1, 'ED 101', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-ED102-BEEd1', 1, 'ED 102', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-MATH180-BEEd1', 1, 'MATH 180', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-SOCS195-BEEd1', 1, 'SOCS 195', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', true, null, 'Political Science', 'CSBS'),
  ('S1-PE101-BEEd1', 1, 'PE 101', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-BEEd1', 1, 'CWTS 101', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', true, null, 'General Education', 'GE'),
  ('S1-PSYC160-BEEd1', 1, 'PSYC 160', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', true, null, 'Psychology', 'CSBS'),
  ('S1-UNI103-BEEd1', 1, 'UNI 103', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', true, null, 'Elementary Education', 'COE'),
  ('S1-REL103A-BEEd1', 1, 'REL 103A', 'BEEd 1', 'BEEd', 'COE', 'Elementary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED201-BEEd2', 1, 'ED 201', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-ED202-BEEd2', 1, 'ED 202', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-ED204-BEEd2', 1, 'ED 204', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED101-BEEd2', 1, 'EED 101', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED140-BEEd2', 1, 'EED 140', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED150-BEEd2', 1, 'EED 150', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-PE201-BEEd2', 1, 'PE 201', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BEEd2', 1, 'REL 203A', 'BEEd 2', 'BEEd', 'COE', 'Elementary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED301-BEEd3', 1, 'ED 301', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-ED303-BEEd3', 1, 'ED 303', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-ED304-BEEd3', 1, 'ED 304', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED102-BEEd3', 1, 'EED 102', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED151-BEEd3', 1, 'EED 151', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED160-BEEd3', 1, 'EED 160', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED180-BEEd3', 1, 'EED 180', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-PHIL190-BEEd3', 1, 'PHIL 190', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BEEd3', 1, 'REL 303A', 'BEEd 3', 'BEEd', 'COE', 'Elementary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED401-BEEd4', 1, 'ED 401', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-ED402-BEEd4', 1, 'ED 402', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-EED181-BEEd4', 1, 'EED 181', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', false, null, null, null),
  ('S1-ENGL302-BEEd4', 1, 'ENGL 302', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', true, null, 'General Education', 'GE'),
  ('S1-HIST201-BEEd4', 1, 'HIST 201', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-HIST220-BEEd4', 1, 'HIST 220', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-GAD171-BEEd4', 1, 'GAD 171', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', true, null, 'Psychology', 'CSBS'),
  ('S1-REL403-BEEd4', 1, 'REL 403', 'BEEd 4', 'BEEd', 'COE', 'Elementary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED101-BSEd-E1', 1, 'ED 101', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE101-BSEd-E1', 1, 'SEE 101', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-MATH180-BSEd-E1', 1, 'MATH 180', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-PSYC160-BSEd-E1', 1, 'PSYC 160', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Psychology', 'CSBS'),
  ('S1-COMM120-BSEd-E1', 1, 'COMM 120', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Communication', 'CSBS'),
  ('S1-CWTS101-BSEd-E1', 1, 'CWTS 101', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-PE101-BSEd-E1', 1, 'PE 101', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BSEd-E1', 1, 'UNI 103', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-REL103A-BSEd-E1', 1, 'REL 103A', 'BSEd-E 1', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED201-BSEd-E2', 1, 'ED 201', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED202-BSEd-E2', 1, 'ED 202', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED204-BSEd-E2', 1, 'ED 204', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE201-BSEd-E2', 1, 'SEE 201', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE202-BSEd-E2', 1, 'SEE 202', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-PHIL190-BSEd-E2', 1, 'PHIL 190', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-PE201-BSEd-E2', 1, 'PE 201', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BSEd-E2', 1, 'REL 203A', 'BSEd-E 2', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED301-BSEd-E3', 1, 'ED 301', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED303-BSEd-E3', 1, 'ED 303', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED304-BSEd-E3', 1, 'ED 304', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE301-BSEd-E3', 1, 'SEE 301', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE302-BSEd-E3', 1, 'SEE 302', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE303-BSEd-E3', 1, 'SEE 303', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-PHIL220-BSEd-E3', 1, 'PHIL 220', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-ENGL302-BSEd-E3', 1, 'ENGL 302', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BSEd-E3', 1, 'REL 303A', 'BSEd-E 3', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED401-BSEd-E4', 1, 'ED 401', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED402-BSEd-E4', 1, 'ED 402', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE401-BSEd-E4', 1, 'SEE 401', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE402-BSEd-E4', 1, 'SEE 402', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE403-BSEd-E4', 1, 'SEE 403', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE404-BSEd-E4', 1, 'SEE 404', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEE405-BSEd-E4', 1, 'SEE 405', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-REL403-BSEd-E4', 1, 'REL 403', 'BSEd-E 4', 'BSEd-E', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED101-BSEd-M1', 1, 'ED 101', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM101-BSEd-M1', 1, 'SEM 101', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-MATH180-BSEd-M1', 1, 'MATH 180', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-PSYC160-BSEd-M1', 1, 'PSYC 160', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Psychology', 'CSBS'),
  ('S1-COMM120-BSEd-M1', 1, 'COMM 120', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Communication', 'CSBS'),
  ('S1-CWTS101-BSEd-M1', 1, 'CWTS 101', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-PE101-BSEd-M1', 1, 'PE 101', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BSEd-M1', 1, 'UNI 103', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-REL103A-BSEd-M1', 1, 'REL 103A', 'BSEd-M 1', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED201-BSEd-M2', 1, 'ED 201', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED202-BSEd-M2', 1, 'ED 202', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED204-BSEd-M2', 1, 'ED 204', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM201-BSEd-M2', 1, 'SEM 201', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM202-BSEd-M2', 1, 'SEM 202', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-PHIL190-BSEd-M2', 1, 'PHIL 190', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-PE201-BSEd-M2', 1, 'PE 201', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BSEd-M2', 1, 'REL 203A', 'BSEd-M 2', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED301-BSEd-M3', 1, 'ED 301', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED303-BSEd-M3', 1, 'ED 303', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED304-BSEd-M3', 1, 'ED 304', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM301-BSEd-M3', 1, 'SEM 301', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM302-BSEd-M3', 1, 'SEM 302', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM303-BSEd-M3', 1, 'SEM 303', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-PHIL220-BSEd-M3', 1, 'PHIL 220', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-ENGL302-BSEd-M3', 1, 'ENGL 302', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BSEd-M3', 1, 'REL 303A', 'BSEd-M 3', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED401-BSEd-M4', 1, 'ED 401', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED402-BSEd-M4', 1, 'ED 402', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM401-BSEd-M4', 1, 'SEM 401', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM402-BSEd-M4', 1, 'SEM 402', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM403-BSEd-M4', 1, 'SEM 403', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM404-BSEd-M4', 1, 'SEM 404', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEM405-BSEd-M4', 1, 'SEM 405', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-REL403-BSEd-M4', 1, 'REL 403', 'BSEd-M 4', 'BSEd-M', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED101-BSEd-F1', 1, 'ED 101', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF101-BSEd-F1', 1, 'SEF 101', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-MATH180-BSEd-F1', 1, 'MATH 180', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-PSYC160-BSEd-F1', 1, 'PSYC 160', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Psychology', 'CSBS'),
  ('S1-COMM120-BSEd-F1', 1, 'COMM 120', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Communication', 'CSBS'),
  ('S1-CWTS101-BSEd-F1', 1, 'CWTS 101', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-PE101-BSEd-F1', 1, 'PE 101', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BSEd-F1', 1, 'UNI 103', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Secondary Education', 'COE'),
  ('S1-REL103A-BSEd-F1', 1, 'REL 103A', 'BSEd-F 1', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED201-BSEd-F2', 1, 'ED 201', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED202-BSEd-F2', 1, 'ED 202', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED204-BSEd-F2', 1, 'ED 204', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF201-BSEd-F2', 1, 'SEF 201', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF202-BSEd-F2', 1, 'SEF 202', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-PHIL190-BSEd-F2', 1, 'PHIL 190', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-PE201-BSEd-F2', 1, 'PE 201', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BSEd-F2', 1, 'REL 203A', 'BSEd-F 2', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED301-BSEd-F3', 1, 'ED 301', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED303-BSEd-F3', 1, 'ED 303', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED304-BSEd-F3', 1, 'ED 304', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF301-BSEd-F3', 1, 'SEF 301', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF302-BSEd-F3', 1, 'SEF 302', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF303-BSEd-F3', 1, 'SEF 303', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-PHIL220-BSEd-F3', 1, 'PHIL 220', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-ENGL302-BSEd-F3', 1, 'ENGL 302', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'General Education', 'GE'),
  ('S1-REL303A-BSEd-F3', 1, 'REL 303A', 'BSEd-F 3', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-ED401-BSEd-F4', 1, 'ED 401', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-ED402-BSEd-F4', 1, 'ED 402', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF401-BSEd-F4', 1, 'SEF 401', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF402-BSEd-F4', 1, 'SEF 402', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF403-BSEd-F4', 1, 'SEF 403', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF404-BSEd-F4', 1, 'SEF 404', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-SEF405-BSEd-F4', 1, 'SEF 405', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', false, null, null, null),
  ('S1-REL403-BSEd-F4', 1, 'REL 403', 'BSEd-F 4', 'BSEd-F', 'COE', 'Secondary Education', true, null, 'Religious Education', 'RE'),
  ('S1-PSYC101-ABPsych1', 1, 'PSYC 101', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC160-ABPsych1', 1, 'PSYC 160', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Psychology', 'CSBS'),
  ('S1-MATH180-ABPsych1', 1, 'MATH 180', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Secondary Education', 'COE'),
  ('S1-STS180-ABPsych1', 1, 'STS 180', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Information Technology', 'CILS'),
  ('S1-PE101-ABPsych1', 1, 'PE 101', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-ABPsych1', 1, 'CWTS 101', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', true, null, 'General Education', 'GE'),
  ('S1-UNI103-ABPsych1', 1, 'UNI 103', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Psychology', 'CSBS'),
  ('S1-REL103A-ABPsych1', 1, 'REL 103A', 'ABPsych 1', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Religious Education', 'RE'),
  ('S1-PSYC130-ABPsych2', 1, 'PSYC 130', 'ABPsych 2', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC210-ABPsych2', 1, 'PSYC 210', 'ABPsych 2', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC220-ABPsych2', 1, 'PSYC 220', 'ABPsych 2', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-SOCS195-ABPsych2', 1, 'SOCS 195', 'ABPsych 2', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Political Science', 'CSBS'),
  ('S1-PHIL190-ABPsych2', 1, 'PHIL 190', 'ABPsych 2', 'ABPsych', 'CSBS', 'Psychology', true, null, 'General Education', 'GE'),
  ('S1-PE201-ABPsych2', 1, 'PE 201', 'ABPsych 2', 'ABPsych', 'CSBS', 'Psychology', true, null, 'General Education', 'GE'),
  ('S1-REL203A-ABPsych2', 1, 'REL 203A', 'ABPsych 2', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Religious Education', 'RE'),
  ('S1-PSYC240-ABPsych3', 1, 'PSYC 240', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC280-ABPsych3', 1, 'PSYC 280', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC310-ABPsych3', 1, 'PSYC 310', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC320-ABPsych3', 1, 'PSYC 320', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC351-ABPsych3', 1, 'PSYC 351', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-HIST201-ABPsych3', 1, 'HIST 201', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Secondary Education', 'COE'),
  ('S1-ARTS101-ABPsych3', 1, 'ARTS 101', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', true, null, 'General Education', 'GE'),
  ('S1-REL303A-ABPsych3', 1, 'REL 303A', 'ABPsych 3', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Religious Education', 'RE'),
  ('S1-PSYC410-ABPsych4', 1, 'PSYC 410', 'ABPsych 4', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC451-ABPsych4', 1, 'PSYC 451', 'ABPsych 4', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-PSYC461-ABPsych4', 1, 'PSYC 461', 'ABPsych 4', 'ABPsych', 'CSBS', 'Psychology', false, null, null, null),
  ('S1-REL403-ABPsych4', 1, 'REL 403', 'ABPsych 4', 'ABPsych', 'CSBS', 'Psychology', true, null, 'Religious Education', 'RE'),
  ('S1-POLS101-ABPS1', 1, 'POLS 101', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-SOCS195-ABPS1', 1, 'SOCS 195', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', true, null, 'Political Science', 'CSBS'),
  ('S1-COMM120-ABPS1', 1, 'COMM 120', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', true, null, 'Communication', 'CSBS'),
  ('S1-PE101-ABPS1', 1, 'PE 101', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-ABPS1', 1, 'CWTS 101', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', true, null, 'General Education', 'GE'),
  ('S1-UNI103-ABPS1', 1, 'UNI 103', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', true, null, 'Political Science', 'CSBS'),
  ('S1-REL103A-ABPS1', 1, 'REL 103A', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', true, null, 'Religious Education', 'RE'),
  ('S1-FIL207-ABPS1', 1, 'FIL 207', 'ABPS 1', 'ABPS', 'CSBS', 'Political Science', true, null, 'Secondary Education', 'COE'),
  ('S1-POLS210-ABPS2', 1, 'POLS 210', 'ABPS 2', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-POLS220-ABPS2', 1, 'POLS 220', 'ABPS 2', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-LGLS201-ABPS2', 1, 'LGLS 201', 'ABPS 2', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-PSYC160-ABPS2', 1, 'PSYC 160', 'ABPS 2', 'ABPS', 'CSBS', 'Political Science', true, null, 'Psychology', 'CSBS'),
  ('S1-PHIL190-ABPS2', 1, 'PHIL 190', 'ABPS 2', 'ABPS', 'CSBS', 'Political Science', true, null, 'General Education', 'GE'),
  ('S1-PE201-ABPS2', 1, 'PE 201', 'ABPS 2', 'ABPS', 'CSBS', 'Political Science', true, null, 'General Education', 'GE'),
  ('S1-REL203A-ABPS2', 1, 'REL 203A', 'ABPS 2', 'ABPS', 'CSBS', 'Political Science', true, null, 'Religious Education', 'RE'),
  ('S1-POLS250-ABPS3', 1, 'POLS 250', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-POLS260-ABPS3', 1, 'POLS 260', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-LGLS302-ABPS3', 1, 'LGLS 302', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-LGLS303-ABPS3', 1, 'LGLS 303', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-ENGL302-ABPS3', 1, 'ENGL 302', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', true, null, 'General Education', 'GE'),
  ('S1-HIST201-ABPS3', 1, 'HIST 201', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', true, null, 'Secondary Education', 'COE'),
  ('S1-HIST220-ABPS3', 1, 'HIST 220', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', true, null, 'Secondary Education', 'COE'),
  ('S1-REL303A-ABPS3', 1, 'REL 303A', 'ABPS 3', 'ABPS', 'CSBS', 'Political Science', true, null, 'Religious Education', 'RE'),
  ('S1-POLS410-ABPS4', 1, 'POLS 410', 'ABPS 4', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-LGLS402-ABPS4', 1, 'LGLS 402', 'ABPS 4', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-LGLS403-ABPS4', 1, 'LGLS 403', 'ABPS 4', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-LGLS404-ABPS4', 1, 'LGLS 404', 'ABPS 4', 'ABPS', 'CSBS', 'Political Science', false, null, null, null),
  ('S1-REL403-ABPS4', 1, 'REL 403', 'ABPS 4', 'ABPS', 'CSBS', 'Political Science', true, null, 'Religious Education', 'RE'),
  ('S1-COMM101-ABC1', 1, 'COMM 101', 'ABC 1', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM120-ABC1', 1, 'COMM 120', 'ABC 1', 'ABC', 'CSBS', 'Communication', true, null, 'Communication', 'CSBS'),
  ('S1-MATH180-ABC1', 1, 'MATH 180', 'ABC 1', 'ABC', 'CSBS', 'Communication', true, null, 'Secondary Education', 'COE'),
  ('S1-ARTS101-ABC1', 1, 'ARTS 101', 'ABC 1', 'ABC', 'CSBS', 'Communication', true, null, 'General Education', 'GE'),
  ('S1-PE101-ABC1', 1, 'PE 101', 'ABC 1', 'ABC', 'CSBS', 'Communication', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-ABC1', 1, 'CWTS 101', 'ABC 1', 'ABC', 'CSBS', 'Communication', true, null, 'General Education', 'GE'),
  ('S1-UNI103-ABC1', 1, 'UNI 103', 'ABC 1', 'ABC', 'CSBS', 'Communication', true, null, 'Communication', 'CSBS'),
  ('S1-REL103A-ABC1', 1, 'REL 103A', 'ABC 1', 'ABC', 'CSBS', 'Communication', true, null, 'Religious Education', 'RE'),
  ('S1-COMM112-ABC2', 1, 'COMM 112', 'ABC 2', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM210-ABC2', 1, 'COMM 210', 'ABC 2', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM221-ABC2', 1, 'COMM 221', 'ABC 2', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-SOCS195-ABC2', 1, 'SOCS 195', 'ABC 2', 'ABC', 'CSBS', 'Communication', true, null, 'Political Science', 'CSBS'),
  ('S1-STS180-ABC2', 1, 'STS 180', 'ABC 2', 'ABC', 'CSBS', 'Communication', true, null, 'Information Technology', 'CILS'),
  ('S1-HIST201-ABC2', 1, 'HIST 201', 'ABC 2', 'ABC', 'CSBS', 'Communication', true, null, 'Secondary Education', 'COE'),
  ('S1-PE201-ABC2', 1, 'PE 201', 'ABC 2', 'ABC', 'CSBS', 'Communication', true, null, 'General Education', 'GE'),
  ('S1-REL203A-ABC2', 1, 'REL 203A', 'ABC 2', 'ABC', 'CSBS', 'Communication', true, null, 'Religious Education', 'RE'),
  ('S1-COMM212-ABC3', 1, 'COMM 212', 'ABC 3', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM220-ABC3', 1, 'COMM 220', 'ABC 3', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM240-ABC3', 1, 'COMM 240', 'ABC 3', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM310-ABC3', 1, 'COMM 310', 'ABC 3', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM311-ABC3', 1, 'COMM 311', 'ABC 3', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-PHIL190-ABC3', 1, 'PHIL 190', 'ABC 3', 'ABC', 'CSBS', 'Communication', true, null, 'General Education', 'GE'),
  ('S1-GAD171-ABC3', 1, 'GAD 171', 'ABC 3', 'ABC', 'CSBS', 'Communication', true, null, 'Psychology', 'CSBS'),
  ('S1-REL303A-ABC3', 1, 'REL 303A', 'ABC 3', 'ABC', 'CSBS', 'Communication', true, null, 'Religious Education', 'RE'),
  ('S1-COMM410-ABC4', 1, 'COMM 410', 'ABC 4', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM331-ABC4', 1, 'COMM 331', 'ABC 4', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-COMM340-ABC4', 1, 'COMM 340', 'ABC 4', 'ABC', 'CSBS', 'Communication', false, null, null, null),
  ('S1-HIST220-ABC4', 1, 'HIST 220', 'ABC 4', 'ABC', 'CSBS', 'Communication', true, null, 'Secondary Education', 'COE'),
  ('S1-REL403-ABC4', 1, 'REL 403', 'ABC 4', 'ABC', 'CSBS', 'Communication', true, null, 'Religious Education', 'RE'),
  ('S1-CRIM101-BSCrim1', 1, 'CRIM 101', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CLJ101-BSCrim1', 1, 'CLJ 101', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CRIM104-BSCrim1', 1, 'CRIM 104', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-MATH180-BSCrim1', 1, 'MATH 180', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Secondary Education', 'COE'),
  ('S1-PSYC160-BSCrim1', 1, 'PSYC 160', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Psychology', 'CSBS'),
  ('S1-COMM120-BSCrim1', 1, 'COMM 120', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Communication', 'CSBS'),
  ('S1-PE101-BSCrim1', 1, 'PE 101', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', true, null, 'General Education', 'GE'),
  ('S1-CWTS101-BSCrim1', 1, 'CWTS 101', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', true, null, 'General Education', 'GE'),
  ('S1-UNI103-BSCrim1', 1, 'UNI 103', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Criminology', 'CSBS'),
  ('S1-REL103A-BSCrim1', 1, 'REL 103A', 'BSCrim 1', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Religious Education', 'RE'),
  ('S1-LEA101-BSCrim2', 1, 'LEA 101', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CDI101-BSCrim2', 1, 'CDI 101', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CA101-BSCrim2', 1, 'CA 101', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CLJ104-BSCrim2', 1, 'CLJ 104', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CLJ105-BSCrim2', 1, 'CLJ 105', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-FOR102-BSCrim2', 1, 'FOR 102', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-PE201-BSCrim2', 1, 'PE 201', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', true, null, 'General Education', 'GE'),
  ('S1-REL203A-BSCrim2', 1, 'REL 203A', 'BSCrim 2', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Religious Education', 'RE'),
  ('S1-LEA104-BSCrim3', 1, 'LEA 104', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CDI104-BSCrim3', 1, 'CDI 104', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CDI105-BSCrim3', 1, 'CDI 105', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CLJ106-BSCrim3', 1, 'CLJ 106', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-FOR104-BSCrim3', 1, 'FOR 104', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CRIM107-BSCrim3', 1, 'CRIM 107', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-FIL207-BSCrim3', 1, 'FIL 207', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Secondary Education', 'COE'),
  ('S1-REL303A-BSCrim3', 1, 'REL 303A', 'BSCrim 3', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Religious Education', 'RE'),
  ('S1-LEA106-BSCrim4', 1, 'LEA 106', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-CDI108-BSCrim4', 1, 'CDI 108', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-FOR106-BSCrim4', 1, 'FOR 106', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', false, null, null, null),
  ('S1-PHIL190-BSCrim4', 1, 'PHIL 190', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', true, null, 'General Education', 'GE'),
  ('S1-ARTS101-BSCrim4', 1, 'ARTS 101', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', true, null, 'General Education', 'GE'),
  ('S1-HIST201-BSCrim4', 1, 'HIST 201', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Secondary Education', 'COE'),
  ('S1-GAD171-BSCrim4', 1, 'GAD 171', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Psychology', 'CSBS'),
  ('S1-REL403-BSCrim4', 1, 'REL 403', 'BSCrim 4', 'BSCrim', 'CSBS', 'Criminology', true, null, 'Religious Education', 'RE')
on conflict (id) do update set course = excluded.course, section = excluded.section, program = excluded.program, college = excluded.college, department = excluded.department, is_ge = excluded.is_ge, plan_teacher = excluded.plan_teacher, house_dept = excluded.house_dept, house_college = excluded.house_college;
-- Move what was booked under older class ids to the same course and section.
with keep as (select id from (values ('S1-ACC101-BSA1'), ('S1-BUS101-BSA1'), ('S1-SOCS195-BSA1'), ('S1-PE101-BSA1'), ('S1-CWTS101-BSA1'), ('S1-UNI103-BSA1'), ('S1-REL103A-BSA1'), ('S1-FIL207-BSA1'), ('S1-ACC201-BSA2'), ('S1-ACC210-BSA2'), ('S1-ACC221-BSA2'), ('S1-PSYC160-BSA2'), ('S1-GAD171-BSA2'), ('S1-PE201-BSA2'), ('S1-REL203A-BSA2'), ('S1-STS180-BSA2'), ('S1-ACC203-BSA3'), ('S1-ACC231-BSA3'), ('S1-ACC241-BSA3'), ('S1-ACC250-BSA3'), ('S1-ACC301-BSA3'), ('S1-ACC222-BSA3'), ('S1-PHIL190-BSA3'), ('S1-REL303A-BSA3'), ('S1-ACC312-BSA4'), ('S1-ACC303-BSA4'), ('S1-ACC313-BSA4'), ('S1-ACC341-BSA4'), ('S1-ACC410-BSA4'), ('S1-HIST201-BSA4'), ('S1-ENGL302-BSA4'), ('S1-REL403-BSA4'), ('S1-BUS101-BSBA1'), ('S1-BUS110-BSBA1'), ('S1-PSYC160-BSBA1'), ('S1-PE101-BSBA1'), ('S1-CWTS101-BSBA1'), ('S1-UNI103-BSBA1'), ('S1-REL103A-BSBA1'), ('S1-FIL207-BSBA1'), ('S1-BUS121-BSBA2'), ('S1-BUS201-BSBA2'), ('S1-BUS210-BSBA2'), ('S1-STS180-BSBA2'), ('S1-PE201-BSBA2'), ('S1-REL203A-BSBA2'), ('S1-BUS220-BSBA3'), ('S1-BUS230-BSBA3'), ('S1-FM301-BSBA3'), ('S1-FM303-BSBA3'), ('S1-PHIL220-BSBA3'), ('S1-ARTS101-BSBA3'), ('S1-REL303A-BSBA3'), ('S1-BUS302-BSBA4'), ('S1-BUS304-BSBA4'), ('S1-FM401-BSBA4'), ('S1-FM402-BSBA4'), ('S1-REL403-BSBA4'), ('S1-CCS101-BSIT1'), ('S1-CCS102-BSIT1'), ('S1-IT110-BSIT1'), ('S1-COMM120-BSIT1'), ('S1-PE101-BSIT1'), ('S1-CWTS101-BSIT1'), ('S1-UNI103-BSIT1'), ('S1-REL103A-BSIT1'), ('S1-CCS201-BSIT2'), ('S1-IT210-BSIT2'), ('S1-IT230-BSIT2'), ('S1-STS180-BSIT2'), ('S1-SOCS195-BSIT2'), ('S1-PE201-BSIT2'), ('S1-REL203A-BSIT2'), ('S1-PSYC160-BSIT2'), ('S1-IT250-BSIT3'), ('S1-IT310-BSIT3'), ('S1-IT330-BSIT3'), ('S1-IT360-BSIT3'), ('S1-IT370-BSIT3'), ('S1-ENGL302-BSIT3'), ('S1-PHIL190-BSIT3'), ('S1-REL303A-BSIT3'), ('S1-IT430-BSIT4'), ('S1-IT390-BSIT4'), ('S1-IT410-BSIT4'), ('S1-HIST201-BSIT4'), ('S1-HIST220-BSIT4'), ('S1-GAD171-BSIT4'), ('S1-REL403-BSIT4'), ('S1-LIS101-BLIS1'), ('S1-LIS102-BLIS1'), ('S1-COMM120-BLIS1'), ('S1-MATH180-BLIS1'), ('S1-PE101-BLIS1'), ('S1-CWTS101-BLIS1'), ('S1-UNI103-BLIS1'), ('S1-REL103A-BLIS1'), ('S1-LIS201-BLIS2'), ('S1-LIS211-BLIS2'), ('S1-LIS230-BLIS2'), ('S1-SOCS195-BLIS2'), ('S1-ENGL302-BLIS2'), ('S1-PE201-BLIS2'), ('S1-REL203A-BLIS2'), ('S1-LIS220-BLIS3'), ('S1-LIS240-BLIS3'), ('S1-LIS301-BLIS3'), ('S1-LIS304-BLIS3'), ('S1-LIS330-BLIS3'), ('S1-PHIL190-BLIS3'), ('S1-ARTS101-BLIS3'), ('S1-REL303A-BLIS3'), ('S1-LIS410-BLIS4'), ('S1-LIS320-BLIS4'), ('S1-GAD171-BLIS4'), ('S1-REL403-BLIS4'), ('S1-ED101-BEEd1'), ('S1-ED102-BEEd1'), ('S1-MATH180-BEEd1'), ('S1-SOCS195-BEEd1'), ('S1-PE101-BEEd1'), ('S1-CWTS101-BEEd1'), ('S1-PSYC160-BEEd1'), ('S1-UNI103-BEEd1'), ('S1-REL103A-BEEd1'), ('S1-ED201-BEEd2'), ('S1-ED202-BEEd2'), ('S1-ED204-BEEd2'), ('S1-EED101-BEEd2'), ('S1-EED140-BEEd2'), ('S1-EED150-BEEd2'), ('S1-PE201-BEEd2'), ('S1-REL203A-BEEd2'), ('S1-ED301-BEEd3'), ('S1-ED303-BEEd3'), ('S1-ED304-BEEd3'), ('S1-EED102-BEEd3'), ('S1-EED151-BEEd3'), ('S1-EED160-BEEd3'), ('S1-EED180-BEEd3'), ('S1-PHIL190-BEEd3'), ('S1-REL303A-BEEd3'), ('S1-ED401-BEEd4'), ('S1-ED402-BEEd4'), ('S1-EED181-BEEd4'), ('S1-ENGL302-BEEd4'), ('S1-HIST201-BEEd4'), ('S1-HIST220-BEEd4'), ('S1-GAD171-BEEd4'), ('S1-REL403-BEEd4'), ('S1-ED101-BSEd-E1'), ('S1-SEE101-BSEd-E1'), ('S1-MATH180-BSEd-E1'), ('S1-PSYC160-BSEd-E1'), ('S1-COMM120-BSEd-E1'), ('S1-CWTS101-BSEd-E1'), ('S1-PE101-BSEd-E1'), ('S1-UNI103-BSEd-E1'), ('S1-REL103A-BSEd-E1'), ('S1-ED201-BSEd-E2'), ('S1-ED202-BSEd-E2'), ('S1-ED204-BSEd-E2'), ('S1-SEE201-BSEd-E2'), ('S1-SEE202-BSEd-E2'), ('S1-PHIL190-BSEd-E2'), ('S1-PE201-BSEd-E2'), ('S1-REL203A-BSEd-E2'), ('S1-ED301-BSEd-E3'), ('S1-ED303-BSEd-E3'), ('S1-ED304-BSEd-E3'), ('S1-SEE301-BSEd-E3'), ('S1-SEE302-BSEd-E3'), ('S1-SEE303-BSEd-E3'), ('S1-PHIL220-BSEd-E3'), ('S1-ENGL302-BSEd-E3'), ('S1-REL303A-BSEd-E3'), ('S1-ED401-BSEd-E4'), ('S1-ED402-BSEd-E4'), ('S1-SEE401-BSEd-E4'), ('S1-SEE402-BSEd-E4'), ('S1-SEE403-BSEd-E4'), ('S1-SEE404-BSEd-E4'), ('S1-SEE405-BSEd-E4'), ('S1-REL403-BSEd-E4'), ('S1-ED101-BSEd-M1'), ('S1-SEM101-BSEd-M1'), ('S1-MATH180-BSEd-M1'), ('S1-PSYC160-BSEd-M1'), ('S1-COMM120-BSEd-M1'), ('S1-CWTS101-BSEd-M1'), ('S1-PE101-BSEd-M1'), ('S1-UNI103-BSEd-M1'), ('S1-REL103A-BSEd-M1'), ('S1-ED201-BSEd-M2'), ('S1-ED202-BSEd-M2'), ('S1-ED204-BSEd-M2'), ('S1-SEM201-BSEd-M2'), ('S1-SEM202-BSEd-M2'), ('S1-PHIL190-BSEd-M2'), ('S1-PE201-BSEd-M2'), ('S1-REL203A-BSEd-M2'), ('S1-ED301-BSEd-M3'), ('S1-ED303-BSEd-M3'), ('S1-ED304-BSEd-M3'), ('S1-SEM301-BSEd-M3'), ('S1-SEM302-BSEd-M3'), ('S1-SEM303-BSEd-M3'), ('S1-PHIL220-BSEd-M3'), ('S1-ENGL302-BSEd-M3'), ('S1-REL303A-BSEd-M3'), ('S1-ED401-BSEd-M4'), ('S1-ED402-BSEd-M4'), ('S1-SEM401-BSEd-M4'), ('S1-SEM402-BSEd-M4'), ('S1-SEM403-BSEd-M4'), ('S1-SEM404-BSEd-M4'), ('S1-SEM405-BSEd-M4'), ('S1-REL403-BSEd-M4'), ('S1-ED101-BSEd-F1'), ('S1-SEF101-BSEd-F1'), ('S1-MATH180-BSEd-F1'), ('S1-PSYC160-BSEd-F1'), ('S1-COMM120-BSEd-F1'), ('S1-CWTS101-BSEd-F1'), ('S1-PE101-BSEd-F1'), ('S1-UNI103-BSEd-F1'), ('S1-REL103A-BSEd-F1'), ('S1-ED201-BSEd-F2'), ('S1-ED202-BSEd-F2'), ('S1-ED204-BSEd-F2'), ('S1-SEF201-BSEd-F2'), ('S1-SEF202-BSEd-F2'), ('S1-PHIL190-BSEd-F2'), ('S1-PE201-BSEd-F2'), ('S1-REL203A-BSEd-F2'), ('S1-ED301-BSEd-F3'), ('S1-ED303-BSEd-F3'), ('S1-ED304-BSEd-F3'), ('S1-SEF301-BSEd-F3'), ('S1-SEF302-BSEd-F3'), ('S1-SEF303-BSEd-F3'), ('S1-PHIL220-BSEd-F3'), ('S1-ENGL302-BSEd-F3'), ('S1-REL303A-BSEd-F3'), ('S1-ED401-BSEd-F4'), ('S1-ED402-BSEd-F4'), ('S1-SEF401-BSEd-F4'), ('S1-SEF402-BSEd-F4'), ('S1-SEF403-BSEd-F4'), ('S1-SEF404-BSEd-F4'), ('S1-SEF405-BSEd-F4'), ('S1-REL403-BSEd-F4'), ('S1-PSYC101-ABPsych1'), ('S1-PSYC160-ABPsych1'), ('S1-MATH180-ABPsych1'), ('S1-STS180-ABPsych1'), ('S1-PE101-ABPsych1'), ('S1-CWTS101-ABPsych1'), ('S1-UNI103-ABPsych1'), ('S1-REL103A-ABPsych1'), ('S1-PSYC130-ABPsych2'), ('S1-PSYC210-ABPsych2'), ('S1-PSYC220-ABPsych2'), ('S1-SOCS195-ABPsych2'), ('S1-PHIL190-ABPsych2'), ('S1-PE201-ABPsych2'), ('S1-REL203A-ABPsych2'), ('S1-PSYC240-ABPsych3'), ('S1-PSYC280-ABPsych3'), ('S1-PSYC310-ABPsych3'), ('S1-PSYC320-ABPsych3'), ('S1-PSYC351-ABPsych3'), ('S1-HIST201-ABPsych3'), ('S1-ARTS101-ABPsych3'), ('S1-REL303A-ABPsych3'), ('S1-PSYC410-ABPsych4'), ('S1-PSYC451-ABPsych4'), ('S1-PSYC461-ABPsych4'), ('S1-REL403-ABPsych4'), ('S1-POLS101-ABPS1'), ('S1-SOCS195-ABPS1'), ('S1-COMM120-ABPS1'), ('S1-PE101-ABPS1'), ('S1-CWTS101-ABPS1'), ('S1-UNI103-ABPS1'), ('S1-REL103A-ABPS1'), ('S1-FIL207-ABPS1'), ('S1-POLS210-ABPS2'), ('S1-POLS220-ABPS2'), ('S1-LGLS201-ABPS2'), ('S1-PSYC160-ABPS2'), ('S1-PHIL190-ABPS2'), ('S1-PE201-ABPS2'), ('S1-REL203A-ABPS2'), ('S1-POLS250-ABPS3'), ('S1-POLS260-ABPS3'), ('S1-LGLS302-ABPS3'), ('S1-LGLS303-ABPS3'), ('S1-ENGL302-ABPS3'), ('S1-HIST201-ABPS3'), ('S1-HIST220-ABPS3'), ('S1-REL303A-ABPS3'), ('S1-POLS410-ABPS4'), ('S1-LGLS402-ABPS4'), ('S1-LGLS403-ABPS4'), ('S1-LGLS404-ABPS4'), ('S1-REL403-ABPS4'), ('S1-COMM101-ABC1'), ('S1-COMM120-ABC1'), ('S1-MATH180-ABC1'), ('S1-ARTS101-ABC1'), ('S1-PE101-ABC1'), ('S1-CWTS101-ABC1'), ('S1-UNI103-ABC1'), ('S1-REL103A-ABC1'), ('S1-COMM112-ABC2'), ('S1-COMM210-ABC2'), ('S1-COMM221-ABC2'), ('S1-SOCS195-ABC2'), ('S1-STS180-ABC2'), ('S1-HIST201-ABC2'), ('S1-PE201-ABC2'), ('S1-REL203A-ABC2'), ('S1-COMM212-ABC3'), ('S1-COMM220-ABC3'), ('S1-COMM240-ABC3'), ('S1-COMM310-ABC3'), ('S1-COMM311-ABC3'), ('S1-PHIL190-ABC3'), ('S1-GAD171-ABC3'), ('S1-REL303A-ABC3'), ('S1-COMM410-ABC4'), ('S1-COMM331-ABC4'), ('S1-COMM340-ABC4'), ('S1-HIST220-ABC4'), ('S1-REL403-ABC4'), ('S1-CRIM101-BSCrim1'), ('S1-CLJ101-BSCrim1'), ('S1-CRIM104-BSCrim1'), ('S1-MATH180-BSCrim1'), ('S1-PSYC160-BSCrim1'), ('S1-COMM120-BSCrim1'), ('S1-PE101-BSCrim1'), ('S1-CWTS101-BSCrim1'), ('S1-UNI103-BSCrim1'), ('S1-REL103A-BSCrim1'), ('S1-LEA101-BSCrim2'), ('S1-CDI101-BSCrim2'), ('S1-CA101-BSCrim2'), ('S1-CLJ104-BSCrim2'), ('S1-CLJ105-BSCrim2'), ('S1-FOR102-BSCrim2'), ('S1-PE201-BSCrim2'), ('S1-REL203A-BSCrim2'), ('S1-LEA104-BSCrim3'), ('S1-CDI104-BSCrim3'), ('S1-CDI105-BSCrim3'), ('S1-CLJ106-BSCrim3'), ('S1-FOR104-BSCrim3'), ('S1-CRIM107-BSCrim3'), ('S1-FIL207-BSCrim3'), ('S1-REL303A-BSCrim3'), ('S1-LEA106-BSCrim4'), ('S1-CDI108-BSCrim4'), ('S1-FOR106-BSCrim4'), ('S1-PHIL190-BSCrim4'), ('S1-ARTS101-BSCrim4'), ('S1-HIST201-BSCrim4'), ('S1-GAD171-BSCrim4'), ('S1-REL403-BSCrim4')) as s(id)),
  m as (select o.id as old_id, n.id as new_id from public.classes o
    join public.classes n on n.sem = o.sem and n.course = o.course
     and (n.section = o.section
       or (o.section ~ '^(ABC|ABEcon|BLIS|BSEntrep) [1-4]A$' and n.section = left(o.section, -1))
       or (o.section ~ '^BSP [34]C$' and n.section in (left(o.section, 5) || '-C', left(o.section, 5) || 'A'))
       or (o.section ~ '^BSP [34]IO$' and n.section in (left(o.section, 5) || '-IO', left(o.section, 5) || 'B')))
    where o.sem = 1 and o.id not in (select id from keep) and n.id in (select id from keep)),
  b as (update public.bookings b set class_id = m.new_id from m
    where b.class_id = m.old_id and not exists (select 1 from public.bookings x where x.class_id = m.new_id and x.part = b.part) returning 1),
  t as (update public.teacher_changes t set class_id = m.new_id from m
    where t.class_id = m.old_id and not exists (select 1 from public.teacher_changes x where x.class_id = m.new_id) returning 1),
  r as (update public.ge_requests t set class_id = m.new_id from m
    where t.class_id = m.old_id and not exists (select 1 from public.ge_requests x where x.class_id = m.new_id) returning 1),
  d as (update public.ge_decisions t set class_id = m.new_id from m
    where t.class_id = m.old_id and not exists (select 1 from public.ge_decisions x where x.class_id = m.new_id) returning 1),
  i as (update public.instructor_requests t set class_id = m.new_id from m
    where t.class_id = m.old_id and not exists (select 1 from public.instructor_requests x where x.class_id = m.new_id) returning 1)
select (select count(*) from b) as bookings_moved, (select count(*) from t) as teachers_moved,
  (select count(*) from r) + (select count(*) from d) + (select count(*) from i) as requests_moved;
-- Classes no longer in the curricula go, with whatever was booked for them.
delete from public.classes where sem = 1 and id not in (select id from (values ('S1-ACC101-BSA1'), ('S1-BUS101-BSA1'), ('S1-SOCS195-BSA1'), ('S1-PE101-BSA1'), ('S1-CWTS101-BSA1'), ('S1-UNI103-BSA1'), ('S1-REL103A-BSA1'), ('S1-FIL207-BSA1'), ('S1-ACC201-BSA2'), ('S1-ACC210-BSA2'), ('S1-ACC221-BSA2'), ('S1-PSYC160-BSA2'), ('S1-GAD171-BSA2'), ('S1-PE201-BSA2'), ('S1-REL203A-BSA2'), ('S1-STS180-BSA2'), ('S1-ACC203-BSA3'), ('S1-ACC231-BSA3'), ('S1-ACC241-BSA3'), ('S1-ACC250-BSA3'), ('S1-ACC301-BSA3'), ('S1-ACC222-BSA3'), ('S1-PHIL190-BSA3'), ('S1-REL303A-BSA3'), ('S1-ACC312-BSA4'), ('S1-ACC303-BSA4'), ('S1-ACC313-BSA4'), ('S1-ACC341-BSA4'), ('S1-ACC410-BSA4'), ('S1-HIST201-BSA4'), ('S1-ENGL302-BSA4'), ('S1-REL403-BSA4'), ('S1-BUS101-BSBA1'), ('S1-BUS110-BSBA1'), ('S1-PSYC160-BSBA1'), ('S1-PE101-BSBA1'), ('S1-CWTS101-BSBA1'), ('S1-UNI103-BSBA1'), ('S1-REL103A-BSBA1'), ('S1-FIL207-BSBA1'), ('S1-BUS121-BSBA2'), ('S1-BUS201-BSBA2'), ('S1-BUS210-BSBA2'), ('S1-STS180-BSBA2'), ('S1-PE201-BSBA2'), ('S1-REL203A-BSBA2'), ('S1-BUS220-BSBA3'), ('S1-BUS230-BSBA3'), ('S1-FM301-BSBA3'), ('S1-FM303-BSBA3'), ('S1-PHIL220-BSBA3'), ('S1-ARTS101-BSBA3'), ('S1-REL303A-BSBA3'), ('S1-BUS302-BSBA4'), ('S1-BUS304-BSBA4'), ('S1-FM401-BSBA4'), ('S1-FM402-BSBA4'), ('S1-REL403-BSBA4'), ('S1-CCS101-BSIT1'), ('S1-CCS102-BSIT1'), ('S1-IT110-BSIT1'), ('S1-COMM120-BSIT1'), ('S1-PE101-BSIT1'), ('S1-CWTS101-BSIT1'), ('S1-UNI103-BSIT1'), ('S1-REL103A-BSIT1'), ('S1-CCS201-BSIT2'), ('S1-IT210-BSIT2'), ('S1-IT230-BSIT2'), ('S1-STS180-BSIT2'), ('S1-SOCS195-BSIT2'), ('S1-PE201-BSIT2'), ('S1-REL203A-BSIT2'), ('S1-PSYC160-BSIT2'), ('S1-IT250-BSIT3'), ('S1-IT310-BSIT3'), ('S1-IT330-BSIT3'), ('S1-IT360-BSIT3'), ('S1-IT370-BSIT3'), ('S1-ENGL302-BSIT3'), ('S1-PHIL190-BSIT3'), ('S1-REL303A-BSIT3'), ('S1-IT430-BSIT4'), ('S1-IT390-BSIT4'), ('S1-IT410-BSIT4'), ('S1-HIST201-BSIT4'), ('S1-HIST220-BSIT4'), ('S1-GAD171-BSIT4'), ('S1-REL403-BSIT4'), ('S1-LIS101-BLIS1'), ('S1-LIS102-BLIS1'), ('S1-COMM120-BLIS1'), ('S1-MATH180-BLIS1'), ('S1-PE101-BLIS1'), ('S1-CWTS101-BLIS1'), ('S1-UNI103-BLIS1'), ('S1-REL103A-BLIS1'), ('S1-LIS201-BLIS2'), ('S1-LIS211-BLIS2'), ('S1-LIS230-BLIS2'), ('S1-SOCS195-BLIS2'), ('S1-ENGL302-BLIS2'), ('S1-PE201-BLIS2'), ('S1-REL203A-BLIS2'), ('S1-LIS220-BLIS3'), ('S1-LIS240-BLIS3'), ('S1-LIS301-BLIS3'), ('S1-LIS304-BLIS3'), ('S1-LIS330-BLIS3'), ('S1-PHIL190-BLIS3'), ('S1-ARTS101-BLIS3'), ('S1-REL303A-BLIS3'), ('S1-LIS410-BLIS4'), ('S1-LIS320-BLIS4'), ('S1-GAD171-BLIS4'), ('S1-REL403-BLIS4'), ('S1-ED101-BEEd1'), ('S1-ED102-BEEd1'), ('S1-MATH180-BEEd1'), ('S1-SOCS195-BEEd1'), ('S1-PE101-BEEd1'), ('S1-CWTS101-BEEd1'), ('S1-PSYC160-BEEd1'), ('S1-UNI103-BEEd1'), ('S1-REL103A-BEEd1'), ('S1-ED201-BEEd2'), ('S1-ED202-BEEd2'), ('S1-ED204-BEEd2'), ('S1-EED101-BEEd2'), ('S1-EED140-BEEd2'), ('S1-EED150-BEEd2'), ('S1-PE201-BEEd2'), ('S1-REL203A-BEEd2'), ('S1-ED301-BEEd3'), ('S1-ED303-BEEd3'), ('S1-ED304-BEEd3'), ('S1-EED102-BEEd3'), ('S1-EED151-BEEd3'), ('S1-EED160-BEEd3'), ('S1-EED180-BEEd3'), ('S1-PHIL190-BEEd3'), ('S1-REL303A-BEEd3'), ('S1-ED401-BEEd4'), ('S1-ED402-BEEd4'), ('S1-EED181-BEEd4'), ('S1-ENGL302-BEEd4'), ('S1-HIST201-BEEd4'), ('S1-HIST220-BEEd4'), ('S1-GAD171-BEEd4'), ('S1-REL403-BEEd4'), ('S1-ED101-BSEd-E1'), ('S1-SEE101-BSEd-E1'), ('S1-MATH180-BSEd-E1'), ('S1-PSYC160-BSEd-E1'), ('S1-COMM120-BSEd-E1'), ('S1-CWTS101-BSEd-E1'), ('S1-PE101-BSEd-E1'), ('S1-UNI103-BSEd-E1'), ('S1-REL103A-BSEd-E1'), ('S1-ED201-BSEd-E2'), ('S1-ED202-BSEd-E2'), ('S1-ED204-BSEd-E2'), ('S1-SEE201-BSEd-E2'), ('S1-SEE202-BSEd-E2'), ('S1-PHIL190-BSEd-E2'), ('S1-PE201-BSEd-E2'), ('S1-REL203A-BSEd-E2'), ('S1-ED301-BSEd-E3'), ('S1-ED303-BSEd-E3'), ('S1-ED304-BSEd-E3'), ('S1-SEE301-BSEd-E3'), ('S1-SEE302-BSEd-E3'), ('S1-SEE303-BSEd-E3'), ('S1-PHIL220-BSEd-E3'), ('S1-ENGL302-BSEd-E3'), ('S1-REL303A-BSEd-E3'), ('S1-ED401-BSEd-E4'), ('S1-ED402-BSEd-E4'), ('S1-SEE401-BSEd-E4'), ('S1-SEE402-BSEd-E4'), ('S1-SEE403-BSEd-E4'), ('S1-SEE404-BSEd-E4'), ('S1-SEE405-BSEd-E4'), ('S1-REL403-BSEd-E4'), ('S1-ED101-BSEd-M1'), ('S1-SEM101-BSEd-M1'), ('S1-MATH180-BSEd-M1'), ('S1-PSYC160-BSEd-M1'), ('S1-COMM120-BSEd-M1'), ('S1-CWTS101-BSEd-M1'), ('S1-PE101-BSEd-M1'), ('S1-UNI103-BSEd-M1'), ('S1-REL103A-BSEd-M1'), ('S1-ED201-BSEd-M2'), ('S1-ED202-BSEd-M2'), ('S1-ED204-BSEd-M2'), ('S1-SEM201-BSEd-M2'), ('S1-SEM202-BSEd-M2'), ('S1-PHIL190-BSEd-M2'), ('S1-PE201-BSEd-M2'), ('S1-REL203A-BSEd-M2'), ('S1-ED301-BSEd-M3'), ('S1-ED303-BSEd-M3'), ('S1-ED304-BSEd-M3'), ('S1-SEM301-BSEd-M3'), ('S1-SEM302-BSEd-M3'), ('S1-SEM303-BSEd-M3'), ('S1-PHIL220-BSEd-M3'), ('S1-ENGL302-BSEd-M3'), ('S1-REL303A-BSEd-M3'), ('S1-ED401-BSEd-M4'), ('S1-ED402-BSEd-M4'), ('S1-SEM401-BSEd-M4'), ('S1-SEM402-BSEd-M4'), ('S1-SEM403-BSEd-M4'), ('S1-SEM404-BSEd-M4'), ('S1-SEM405-BSEd-M4'), ('S1-REL403-BSEd-M4'), ('S1-ED101-BSEd-F1'), ('S1-SEF101-BSEd-F1'), ('S1-MATH180-BSEd-F1'), ('S1-PSYC160-BSEd-F1'), ('S1-COMM120-BSEd-F1'), ('S1-CWTS101-BSEd-F1'), ('S1-PE101-BSEd-F1'), ('S1-UNI103-BSEd-F1'), ('S1-REL103A-BSEd-F1'), ('S1-ED201-BSEd-F2'), ('S1-ED202-BSEd-F2'), ('S1-ED204-BSEd-F2'), ('S1-SEF201-BSEd-F2'), ('S1-SEF202-BSEd-F2'), ('S1-PHIL190-BSEd-F2'), ('S1-PE201-BSEd-F2'), ('S1-REL203A-BSEd-F2'), ('S1-ED301-BSEd-F3'), ('S1-ED303-BSEd-F3'), ('S1-ED304-BSEd-F3'), ('S1-SEF301-BSEd-F3'), ('S1-SEF302-BSEd-F3'), ('S1-SEF303-BSEd-F3'), ('S1-PHIL220-BSEd-F3'), ('S1-ENGL302-BSEd-F3'), ('S1-REL303A-BSEd-F3'), ('S1-ED401-BSEd-F4'), ('S1-ED402-BSEd-F4'), ('S1-SEF401-BSEd-F4'), ('S1-SEF402-BSEd-F4'), ('S1-SEF403-BSEd-F4'), ('S1-SEF404-BSEd-F4'), ('S1-SEF405-BSEd-F4'), ('S1-REL403-BSEd-F4'), ('S1-PSYC101-ABPsych1'), ('S1-PSYC160-ABPsych1'), ('S1-MATH180-ABPsych1'), ('S1-STS180-ABPsych1'), ('S1-PE101-ABPsych1'), ('S1-CWTS101-ABPsych1'), ('S1-UNI103-ABPsych1'), ('S1-REL103A-ABPsych1'), ('S1-PSYC130-ABPsych2'), ('S1-PSYC210-ABPsych2'), ('S1-PSYC220-ABPsych2'), ('S1-SOCS195-ABPsych2'), ('S1-PHIL190-ABPsych2'), ('S1-PE201-ABPsych2'), ('S1-REL203A-ABPsych2'), ('S1-PSYC240-ABPsych3'), ('S1-PSYC280-ABPsych3'), ('S1-PSYC310-ABPsych3'), ('S1-PSYC320-ABPsych3'), ('S1-PSYC351-ABPsych3'), ('S1-HIST201-ABPsych3'), ('S1-ARTS101-ABPsych3'), ('S1-REL303A-ABPsych3'), ('S1-PSYC410-ABPsych4'), ('S1-PSYC451-ABPsych4'), ('S1-PSYC461-ABPsych4'), ('S1-REL403-ABPsych4'), ('S1-POLS101-ABPS1'), ('S1-SOCS195-ABPS1'), ('S1-COMM120-ABPS1'), ('S1-PE101-ABPS1'), ('S1-CWTS101-ABPS1'), ('S1-UNI103-ABPS1'), ('S1-REL103A-ABPS1'), ('S1-FIL207-ABPS1'), ('S1-POLS210-ABPS2'), ('S1-POLS220-ABPS2'), ('S1-LGLS201-ABPS2'), ('S1-PSYC160-ABPS2'), ('S1-PHIL190-ABPS2'), ('S1-PE201-ABPS2'), ('S1-REL203A-ABPS2'), ('S1-POLS250-ABPS3'), ('S1-POLS260-ABPS3'), ('S1-LGLS302-ABPS3'), ('S1-LGLS303-ABPS3'), ('S1-ENGL302-ABPS3'), ('S1-HIST201-ABPS3'), ('S1-HIST220-ABPS3'), ('S1-REL303A-ABPS3'), ('S1-POLS410-ABPS4'), ('S1-LGLS402-ABPS4'), ('S1-LGLS403-ABPS4'), ('S1-LGLS404-ABPS4'), ('S1-REL403-ABPS4'), ('S1-COMM101-ABC1'), ('S1-COMM120-ABC1'), ('S1-MATH180-ABC1'), ('S1-ARTS101-ABC1'), ('S1-PE101-ABC1'), ('S1-CWTS101-ABC1'), ('S1-UNI103-ABC1'), ('S1-REL103A-ABC1'), ('S1-COMM112-ABC2'), ('S1-COMM210-ABC2'), ('S1-COMM221-ABC2'), ('S1-SOCS195-ABC2'), ('S1-STS180-ABC2'), ('S1-HIST201-ABC2'), ('S1-PE201-ABC2'), ('S1-REL203A-ABC2'), ('S1-COMM212-ABC3'), ('S1-COMM220-ABC3'), ('S1-COMM240-ABC3'), ('S1-COMM310-ABC3'), ('S1-COMM311-ABC3'), ('S1-PHIL190-ABC3'), ('S1-GAD171-ABC3'), ('S1-REL303A-ABC3'), ('S1-COMM410-ABC4'), ('S1-COMM331-ABC4'), ('S1-COMM340-ABC4'), ('S1-HIST220-ABC4'), ('S1-REL403-ABC4'), ('S1-CRIM101-BSCrim1'), ('S1-CLJ101-BSCrim1'), ('S1-CRIM104-BSCrim1'), ('S1-MATH180-BSCrim1'), ('S1-PSYC160-BSCrim1'), ('S1-COMM120-BSCrim1'), ('S1-PE101-BSCrim1'), ('S1-CWTS101-BSCrim1'), ('S1-UNI103-BSCrim1'), ('S1-REL103A-BSCrim1'), ('S1-LEA101-BSCrim2'), ('S1-CDI101-BSCrim2'), ('S1-CA101-BSCrim2'), ('S1-CLJ104-BSCrim2'), ('S1-CLJ105-BSCrim2'), ('S1-FOR102-BSCrim2'), ('S1-PE201-BSCrim2'), ('S1-REL203A-BSCrim2'), ('S1-LEA104-BSCrim3'), ('S1-CDI104-BSCrim3'), ('S1-CDI105-BSCrim3'), ('S1-CLJ106-BSCrim3'), ('S1-FOR104-BSCrim3'), ('S1-CRIM107-BSCrim3'), ('S1-FIL207-BSCrim3'), ('S1-REL303A-BSCrim3'), ('S1-LEA106-BSCrim4'), ('S1-CDI108-BSCrim4'), ('S1-FOR106-BSCrim4'), ('S1-PHIL190-BSCrim4'), ('S1-ARTS101-BSCrim4'), ('S1-HIST201-BSCrim4'), ('S1-GAD171-BSCrim4'), ('S1-REL403-BSCrim4')) as s(id));
-- Departments that may teach each GE course (kept as edited on the Settings page).
delete from public.ge_teachers where department not in (select department from (values ('Accountancy', 'CBAPA'), ('Business Administration', 'CBAPA'), ('Communication', 'CSBS'), ('Criminology', 'CSBS'), ('Elementary Education', 'COE'), ('General Education', 'GE'), ('Information Technology', 'CILS'), ('Library and Information Science', 'CILS'), ('Political Science', 'CSBS'), ('Psychology', 'CSBS'), ('Religious Education', 'RE'), ('Secondary Education', 'COE')) as d(department, college));
update public.ge_teachers t set college = d.college from (values ('Accountancy', 'CBAPA'), ('Business Administration', 'CBAPA'), ('Communication', 'CSBS'), ('Criminology', 'CSBS'), ('Elementary Education', 'COE'), ('General Education', 'GE'), ('Information Technology', 'CILS'), ('Library and Information Science', 'CILS'), ('Political Science', 'CSBS'), ('Psychology', 'CSBS'), ('Religious Education', 'RE'), ('Secondary Education', 'COE')) as d(department, college) where t.department = d.department;
insert into public.ge_teachers (course, department, college) values
  ('COMM 120', 'Communication', 'CSBS'),
  ('COMM 120', 'Secondary Education', 'COE'),
  ('FIL 207', 'Secondary Education', 'COE'),
  ('GAD 171', 'Elementary Education', 'COE'),
  ('GAD 171', 'Psychology', 'CSBS'),
  ('HIST 201', 'Secondary Education', 'COE'),
  ('HIST 220', 'Secondary Education', 'COE'),
  ('MATH 180', 'Secondary Education', 'COE'),
  ('PHIL 190', 'Political Science', 'CSBS'),
  ('PSYC 160', 'Psychology', 'CSBS'),
  ('PSYC 160', 'Secondary Education', 'COE'),
  ('SOCS 195', 'Political Science', 'CSBS'),
  ('STS 180', 'Information Technology', 'CILS'),
  ('STS 180', 'Library and Information Science', 'CILS'),
  ('UNI 103', 'Accountancy', 'CBAPA'),
  ('UNI 103', 'Business Administration', 'CBAPA'),
  ('UNI 103', 'Communication', 'CSBS'),
  ('UNI 103', 'Criminology', 'CSBS'),
  ('UNI 103', 'Elementary Education', 'COE'),
  ('UNI 103', 'Information Technology', 'CILS'),
  ('UNI 103', 'Library and Information Science', 'CILS'),
  ('UNI 103', 'Political Science', 'CSBS'),
  ('UNI 103', 'Psychology', 'CSBS'),
  ('UNI 103', 'Secondary Education', 'COE')
on conflict (course, department) do nothing;
-- Working tables made by an earlier version of this script.
drop schema if exists seed cascade;

-- Enrolled students take every class of their section, and only those.
insert into public.enrollments (user_id, class_id)
  select s.user_id, c.id from public.students s join public.classes c on c.section = s.section where s.status = 'approved'
  on conflict do nothing;
delete from public.enrollments e using public.students s, public.classes c
  where e.user_id = s.user_id and e.class_id = c.id and (c.section <> s.section or s.status <> 'approved');

-- The first account with full access (the Registrar). Add everyone else on the Settings page.
insert into public.staff (email, full_name, role) values ('agbayanispencer@gmail.com', 'University Registrar', 'registrar')
on conflict (email) do nothing;

-- Faculty accounts (version 4, once): every faculty member gets the email of the organization chart and a
-- role from their duty, linked to their own faculty record. Someone whose record is already linked to another
-- login keeps that login and gets no second one. People removed later under Settings stay removed. The demo logins of version 3 go.
do $$ begin
  if (select schema_version from public.settings where id = 1) < 4 then
    delete from public.staff where email in ('demo.teacher@laucv.edu.ph', 'demo.chair@laucv.edu.ph');
    insert into public.staff (email, full_name, role, college, department, faculty_key)
      select v.email, f.name, v.role, v.college, v.department, f.key
      from (values
    ('leonorav@laucv.edu', 'CBAPA-A1', 'chair', 'CBAPA', 'Accountancy'),
    ('ronaldom@laucv.edu', 'CBAPA-A2', 'teacher', null, null),
    ('charmaineu@laucv.edu', 'CBAPA-A3', 'teacher', null, null),
    ('jericov@laucv.edu', 'CBAPA-A4', 'teacher', null, null),
    ('abigailf@laucv.edu', 'CBAPA-A5', 'teacher', null, null),
    ('fernandof@laucv.edu', 'CBAPA-AD', 'associate_dean', 'CBAPA', null),
    ('estelat@laucv.edu', 'CBAPA-B1', 'chair', 'CBAPA', 'Business Administration'),
    ('rodelm@laucv.edu', 'CBAPA-B2', 'teacher', null, null),
    ('liezlc@laucv.edu', 'CBAPA-B3', 'teacher', null, null),
    ('adrianr@laucv.edu', 'CBAPA-B4', 'teacher', null, null),
    ('josephiner@laucv.edu', 'CBAPA-B5', 'teacher', null, null),
    ('francisg@laucv.edu', 'CBAPA-B6', 'teacher', null, null),
    ('doloresc@laucv.edu', 'CILS-AD', 'associate_dean', 'CILS', null),
    ('evelynl@laucv.edu', 'CILS-B1', 'chair', 'CILS', 'Library and Information Science'),
    ('paulineg@laucv.edu', 'CILS-B3', 'teacher', null, null),
    ('arvint@laucv.edu', 'CILS-B4', 'teacher', null, null),
    ('marivicp@laucv.edu', 'CILS-T1', 'chair', 'CILS', 'Information Technology'),
    ('ramonv@laucv.edu', 'CILS-T2', 'teacher', null, null),
    ('dianec@laucv.edu', 'CILS-T3', 'teacher', null, null),
    ('francisi@laucv.edu', 'CILS-T4', 'teacher', null, null),
    ('jennifers@laucv.edu', 'CILS-T5', 'teacher', null, null),
    ('antoniom@laucv.edu', 'CILS-T6', 'teacher', null, null),
    ('hillaryr@laucv.edu', 'COE-AD', 'associate_dean', 'COE', null),
    ('remediost@laucv.edu', 'COE-E1', 'chair', 'COE', 'Elementary Education'),
    ('analynv@laucv.edu', 'COE-E2', 'teacher', null, null),
    ('virgilioq@laucv.edu', 'COE-E3', 'teacher', null, null),
    ('josefinao@laucv.edu', 'COE-E4', 'teacher', null, null),
    ('teresae@laucv.edu', 'COE-S1', 'chair', 'COE', 'Secondary Education'),
    ('amadon@laucv.edu', 'COE-S11', 'teacher', null, null),
    ('liwayways@laucv.edu', 'COE-S12', 'teacher', null, null),
    ('emilioa@laucv.edu', 'COE-S13', 'teacher', null, null),
    ('rosariog@laucv.edu', 'COE-S14', 'teacher', null, null),
    ('biancav@laucv.edu', 'COE-S15', 'teacher', null, null),
    ('jonathanb@laucv.edu', 'COE-S16', 'teacher', null, null),
    ('alvins@laucv.edu', 'COE-S17', 'teacher', null, null),
    ('manuelf@laucv.edu', 'COE-S2', 'teacher', null, null),
    ('juliusn@laucv.edu', 'COE-S4', 'teacher', null, null),
    ('rebeccam@laucv.edu', 'COE-S5', 'teacher', null, null),
    ('nathanielo@laucv.edu', 'COE-S6', 'teacher', null, null),
    ('rodolfou@laucv.edu', 'COE-S7', 'teacher', null, null),
    ('kimberlys@laucv.edu', 'COE-S8', 'teacher', null, null),
    ('rogeliol@laucv.edu', 'COE-S9', 'teacher', null, null),
    ('marissap@laucv.edu', 'CSBS-AD', 'associate_dean', 'CSBS', null),
    ('ernestod@laucv.edu', 'CSBS-L1', 'chair', 'CSBS', 'Political Science'),
    ('mariela@laucv.edu', 'CSBS-L2', 'teacher', null, null),
    ('rafaelb@laucv.edu', 'CSBS-L3', 'teacher', null, null),
    ('paoloi@laucv.edu', 'CSBS-L4', 'teacher', null, null),
    ('lizas@laucv.edu', 'CSBS-L5', 'teacher', null, null),
    ('teresitav@laucv.edu', 'CSBS-M1', 'chair', 'CSBS', 'Communication'),
    ('danielr@laucv.edu', 'CSBS-M3', 'teacher', null, null),
    ('patriciay@laucv.edu', 'CSBS-M4', 'teacher', null, null),
    ('rowenad@laucv.edu', 'CSBS-P1', 'chair', 'CSBS', 'Psychology'),
    ('kristinel@laucv.edu', 'CSBS-P2', 'teacher', null, null),
    ('joaquine@laucv.edu', 'CSBS-P3', 'teacher', null, null),
    ('benedictm@laucv.edu', 'CSBS-P4', 'teacher', null, null),
    ('angelicat@laucv.edu', 'CSBS-P5', 'teacher', null, null),
    ('ianb@laucv.edu', 'CSBS-R1', 'chair', 'CSBS', 'Criminology'),
    ('celester@laucv.edu', 'CSBS-R2', 'teacher', null, null),
    ('herminiob@laucv.edu', 'CSBS-R3', 'teacher', null, null),
    ('janinec@laucv.edu', 'CSBS-R4', 'teacher', null, null),
    ('rodrigos@laucv.edu', 'CSBS-R5', 'teacher', null, null),
    ('marjoriep@laucv.edu', 'CSBS-R6', 'teacher', null, null),
    ('marial@laucv.edu', 'GE-G1', 'ge_coordinator', null, null),
    ('kathleenr@laucv.edu', 'GE-G10', 'teacher', null, null),
    ('danicas@laucv.edu', 'GE-G11', 'teacher', null, null),
    ('dennisc@laucv.edu', 'GE-G12', 'teacher', null, null),
    ('rowenam@laucv.edu', 'GE-G13', 'teacher', null, null),
    ('markt@laucv.edu', 'GE-G14', 'teacher', null, null),
    ('maricarb@laucv.edu', 'GE-G17', 'teacher', null, null),
    ('ramone@laucv.edu', 'GE-G18', 'teacher', null, null),
    ('liezelc@laucv.edu', 'GE-G19', 'teacher', null, null),
    ('bernardoa@laucv.edu', 'GE-G2', 'teacher', null, null),
    ('angelicas@laucv.edu', 'GE-G4', 'teacher', null, null),
    ('lorenzog@laucv.edu', 'GE-G6', 'teacher', null, null),
    ('rosemariea@laucv.edu', 'GE-G8', 'teacher', null, null),
    ('joshuac@laucv.edu', 'GE-G9', 'teacher', null, null),
    ('elijahs@laucv.edu', 'RE-RE1', 're_coordinator', null, null),
    ('josephm@laucv.edu', 'RE-RE2', 'teacher', null, null),
    ('estherp@laucv.edu', 'RE-RE3', 'teacher', null, null),
    ('danielm@laucv.edu', 'RE-RE4', 'teacher', null, null),
    ('benjaminc@laucv.edu', 'RE-RE5', 'teacher', null, null),
    ('ruths@laucv.edu', 'RE-RE6', 'teacher', null, null)) as v(email, key, role, college, department)
      join public.faculty f on f.key = v.key
      where not exists (select 1 from public.staff x where x.faculty_key = f.key and x.email <> v.email)
      on conflict (email) do update set faculty_key = coalesce(public.staff.faculty_key, excluded.faculty_key);
  end if;
end $$;

-- Remove requests that an earlier setup sent by itself (chairs now ask instructors of submitted departments).
delete from public.ge_decisions where class_id in (select class_id from public.ge_requests where requested_by = 'setup');
delete from public.ge_requests where requested_by = 'setup';

-- Last step: record the version of this setup, so the page knows the database is up to date.
update public.settings set schema_version = 11 where id = 1;
-- Tell Supabase to pick up the new and changed functions right away.
notify pgrst, 'reload schema';
