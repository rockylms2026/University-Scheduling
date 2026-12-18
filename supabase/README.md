# Hosted version with logins (Supabase)

The scheduling page in `web/index.html` signs people in with Supabase and limits what each role can do. The limits are enforced by the database (row level security in `schema.sql`), not only by the page.

| Role | Can schedule | Answers requests |
|---|---|---|
| Registrar, Dean | everything; manage people and the GE teaching lists; open GE Department scheduling; publish | any |
| Department Chair | their department's major classes, with their own faculty; GE courses their department may teach, for their own sections, with their own faculty; other GE classes of their own sections (time and room, then ask a department) | requests to their department from a department of the same college (and they pick the teacher) |
| Associate Dean | the classes of their college's sections | requests to a department of their college from another college (and they pick the teacher) |
| GE Coordinator | GE Department courses (PE, CWTS, PHIL 190, PHIL 220, ARTS 101, ENGL 302), last, once opened | none |
| Teacher | nothing: sees **My Classes**, the classes given to their own faculty record, with times and rooms, and prints their teaching schedule | none |

**Who may teach each GE course** is a list on the Settings page, started from the loading plans: for example Psychology and Secondary Education for PSYC 160. A department on the list books that course for its own sections with its own instructors, with no approval.

**Submitting.** A chair submits when the department's own part is done: every major class and every GE class it teaches has a time (a room where needed) and a teacher. Borrowed GE classes and GE Department courses do not count. If anything is missing, a pop-up lists it and the submission is refused. The Submissions page and the bell show who has submitted; a department is *fully complete* once its borrowed GE classes are booked and approved.

**Borrowing a GE class.** After a department that teaches the course has submitted, the chair books the class's time together with one of its free instructors with room in their load (the GE Availability page shows them). The booking holds the instructor at once and waits for the lending department: its chair in the same college, its college's associate dean otherwise. It approves, swaps in another of its free instructors, or rejects with a reason, which removes the booking. When nobody is free at any time, the chair can send that department and the Registrar a request for an instructor instead; nothing is booked until someone is free.

## One-time setup

1. **Database.** In Supabase, open **SQL Editor → New query**, paste all of `supabase/setup.sql`, and click **Run**. This creates the tables and rules, loads the faculty and classes, gives the Registrar's email full access. It is safe to run again.
2. **Your login.** Open **Authentication → Users → Add user → Create new user**. Enter the Registrar's email and a password, and tick **Auto Confirm User**.
3. **Close public sign-up** (recommended). Open **Authentication → Sign In / Providers** and turn off **Allow new users to sign up**. Accounts are then created only by you. An account with no role can sign in but sees nothing either way.
4. **Host the page.** On [Vercel](https://vercel.com), choose **Add New → Project**, import `rockylms2026/university-scheduling`, and click **Deploy**. Leave **Root Directory** empty and the framework as **Other**: `vercel.json` tells Vercel to serve the `web` folder as it is, with nothing to install or build.
5. **Tell Supabase the address.** In **Authentication → URL Configuration**, set **Site URL** to the Vercel address (for example `https://university-scheduling.vercel.app`) and add the same address under **Redirect URLs**. Password-reset emails link there.

## Teachers and specializations

Every class starts with **No teacher yet**: the loading plans no longer assign anyone. The Registrar (or the Dean) assigns teachers, and chairs assign their own faculty to their department's classes.

To start the schedule over, open **SQL Editor → New query**, paste all of `supabase/clear_schedule.sql`, and click **Run** once. It removes every booking, every teacher chosen so far, all borrowed-GE requests and answers, and the department submissions, and sets the schedule back to unpublished. Faculty, classes, staff accounts, the GE teaching lists and specializations stay.

Each faculty profile has a **Specialization**, typed on the Faculty Profiles page by the Registrar or the Dean (**Add** or **Edit** next to it). Nobody else can change it.

## Adding people

1. In Supabase: **Authentication → Users → Add user**, with their email, a temporary password, and **Auto Confirm User** ticked.
2. In the scheduling page: **Settings → People and roles**. Enter the same email, their name, role, college (for associate deans and chairs), and department (for chairs).
3. Give them the address and the temporary password. They can change it under **Settings → Your account**.

**"Can't reach the server."** Free Supabase projects pause after about a week without use, and then nobody can sign in. Open the project in Supabase and click **Restore project**, wait a minute or two, then sign in again.

Supabase's free plan sends only a few emails an hour, so password resets by email may be slow. Setting a new temporary password from **Authentication → Users** always works.

## Teachers

A teacher's login is linked to their faculty record, so the page knows which classes are theirs.

1. Create the login in Supabase as in **Adding people** above.
2. In **Settings → People and roles**, enter the email, choose the role **Teacher**, and pick their name under **Faculty record**. Save.

They see **My Classes** (course, section, schedule and room, as a list and as a week) and can print their teaching schedule. They cannot change the schedule, and they do not see the staff list or the requests between departments. A chair, associate dean or dean who also teaches can be given a faculty record too: they then get **My Classes** next to their usual pages. Each faculty record can be linked to one login only.

## Updating

**When the page asks for it.** If the page says *"The database has not been updated for this version of the page"*, run all of `supabase/setup.sql` again in the SQL Editor, then reload. It keeps every booking, account and setting.

**December 2026 (version 2).** Programs were removed (Tourism and Hospitality Management, Public Administration, Social Work, and the BSEd Social Sciences major) and every program now runs one section per year. The first time `setup.sql` runs on a database older than version 2, the schedule starts over: bookings, chosen teachers, requests and submissions are removed and the schedule is unpublished. Faculty, accounts and settings stay. Later runs keep the schedule. Accounts of people from removed departments stay until you remove them under **Settings, People and roles**.

When the data files change, run `python -m scheduler web`, then run the new `supabase/seed.sql` in the SQL Editor and redeploy (Vercel redeploys on every push).

## Checking the rules

`tests/rls_check.py` runs the access checks against a local Postgres loaded with `setup.sql` (with a small stand-in for Supabase's `auth` schema). Examples: a chair cannot book another department's class or a GE class, and an approval cannot be written except through `decide_ge()`.
