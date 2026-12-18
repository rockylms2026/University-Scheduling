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
3. **Let students sign up.** Open **Authentication → Sign In / Providers**. Keep **Allow new users to sign up** on, so students can make their own accounts on the Student Portal, and turn off **Confirm email**, so they can sign in right away (the free plan sends only a few emails an hour). This is safe: a new account sees nothing until its department chair and the Registrar approve it, and it never sees the staff page.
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

## Student Portal

Students use the portal at the same address followed by `/student/` (for example `https://laucv-scheduling.vercel.app/student/`). The staff sign-in page links to it.

1. **Sign-up.** The student makes an account with their email and a password, and types their name, sex, birthdate, mobile number, home address, program and year level. Continuing students also type the student number they already have. A section that already has 50 approved students shows as full and cannot be chosen.
2. **The chair checks it.** The chair of the program's department opens **Students** in the staff page, then **Review**, and approves it or sends it back with a reason. The student sees the reason, corrects the form, and sends it again.
3. **The Registrar approves it.** The Registrar's approval gives a new student the next number of the school year (2026-00001, 2026-00002, and so on) and enrolls the student in every class of their section. The Registrar can also approve one that the chair has not checked yet, for a department without a chair account.

Once approved, the student sees their number, section and classes on the portal, and teachers see how many students each of their classes has. When a student changes program, the Registrar opens the student under **Students, Enrolled**, then **Details**, and chooses **Make inactive**: the record stays, and the student can no longer use the portal.

Who sees which students: the Registrar and the Dean see all, an associate dean those of their college, a chair those of their department, a teacher those enrolled in their classes, and a student only themselves.

## Faculty accounts

`setup.sql` gives every faculty member an account with the email of the organization chart (for example `rowenad@laucv.edu`), linked to their own faculty record. The role follows their duty: department chairs get **Department Chair**, associate deans **Associate Dean**, the GE Department Coordinator and the Religious Education Coordinator their coordinator roles, and everyone else **Teacher**. `supabase/faculty_accounts.csv` lists them all. This happens once (version 4): later changes under **Settings, People and roles** stay, and so do removals. Someone whose faculty record is already linked to another login keeps that login and gets no second one.

**Their logins.** After `setup.sql`, paste all of `supabase/faculty_logins.sql` into the SQL Editor and click **Run**. Every faculty member can then sign in with their email and the starting password **123456**. Because this repository is public, anyone can read that password: each person should change it under **Settings, Your account**. Running the file again skips logins that already exist, and it never changes a password.

For a demo student, sign up on the Student Portal for AB Psychology. Then approve it as the chair of Psychology (`rowenad@laucv.edu`), and then as the Registrar.

## Updating

**When the page asks for it.** If the page says *"The database has not been updated for this version of the page"*, run all of `supabase/setup.sql` again in the SQL Editor, then reload. It keeps every booking, account and setting.

**December 2026 (version 2).** Programs were removed (Tourism and Hospitality Management, Public Administration, Social Work, and the BSEd Social Sciences major) and every program now runs one section per year. The first time `setup.sql` runs on a database older than version 2, the schedule starts over: bookings, chosen teachers, requests and submissions are removed and the schedule is unpublished. Faculty, accounts and settings stay. Later runs keep the schedule. Accounts of people from removed departments stay until you remove them under **Settings, People and roles**.

**December 2026 (version 3).** Students and enrollments for the Student Portal. Run `setup.sql` once. Nothing that exists is changed.

**December 2026 (version 4).** An account for every faculty member (see **Faculty accounts**), then `faculty_logins.sql` for their logins.

**December 2026 (version 5).** The new Student Portal design. Adds `my_portal()`, which gives a signed-in student their own classes, times, rooms and instructors, and their department chair.

**December 2026 (version 6).** Exam payments. Before the Prelim and the Midterm, a student books a visit to the Office of the Treasurer on the Student Portal: 25 in the morning and 25 in the afternoon of each visit day. The Registrar sets the exam dates and the visit days (Exam Payments page), and the Treasurer marks who has paid. Adds a Treasurer login, `treasurer@laucv.edu`: run `faculty_logins.sql` again after `setup.sql` to give it the starting password 123456.

**December 2026 (version 7).** E-permits. Once the Treasurer marks a student paid, the student gets an e-permit on the Student Portal: one permit per exam with every subject, a permit number and a QR code. Instructors see their students on the **Examinees** page, tick who took the exam and sign. Scanning the QR code opens the staff page with the permit check.

**December 2026 (version 8).** One visit for both exams. The Registrar sets the exam dates and one window of visit days on **Exam Payments**, which can open months before the semester. Every Monday to Saturday in the window opens with 25 morning and 25 afternoon seats, and the Registrar clicks off holidays. Each student books one visit, and the Treasurer marks them paid for the Prelim, the Midterm, or both. Visits booked under version 6 or 7 are cleared, so students book again.

**December 2026 (version 9).** The QR code on the e-permit now opens a permit document on the Student Portal, like a clearance: the student, the exam, a Cleared stamp and their courses with units. Anyone who scans it can view it and save it as a PDF without signing in. It shows no email, phone or address.

**December 2026 (version 10).** Grades. Teachers open a class on **My Classes** and type percentages (or INC or DRP) for the Prelim, the Midterm and the Finals. Each term is submitted on its own, approved by the head of the teacher's department (the chair, or the GE or RE coordinator) on **Grades**, and published by the Registrar. Only the Registrar unlocks grades, with a reason. Every change and step is kept in a history. Students see published grades, the final grade (the average of the three terms) and their GWA on **Courses and Grades**.

**December 2026 (version 11).** A visit to the Treasurer before each exam. There are now three exams: the Prelim, the Midterm and the Finals. On **Exam Payments** the Registrar sets the dates of each exam and its own visit days, which must end before that exam. Students book one visit per exam, and can pay ahead for later exams in the same visit. A student who books the same half day for two exams takes one seat. The Treasurer's **Paid in full** button clears a student for all three exams at once, with three e-permits and no more visits. Visit days set in version 8 move to the Prelim. Visits booked before this version are removed, so students book again.

When the data files change, run `python -m scheduler web`, then run the new `supabase/seed.sql` in the SQL Editor and redeploy (Vercel redeploys on every push).

## Checking the rules

`tests/rls_check.py` runs the access checks against a local Postgres loaded with `setup.sql` (with a small stand-in for Supabase's `auth` schema). Examples: a chair cannot book another department's class or a GE class, an approval cannot be written except through `decide_ge()`, and a student reads only their own record and classes.
