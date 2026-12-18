-- Clear the test data, for the Supabase SQL Editor. Run it when you want to start testing again from zero.
--
-- It erases every student and their login, their classes, visits, payments, e-permits, signatures and grades.
-- It keeps every staff login (Registrar, chairs, teachers, Treasurer), the class schedule,
-- the exam dates and the visit days.
--
-- This cannot be undone. Click Run once. The last result shows what is left: students and student logins should be 0.
begin;
delete from public.grade_log where true;
delete from public.grades where true;
delete from public.grade_sheets where true;
delete from public.exam_signatures where true;
delete from public.exam_payments where true;
delete from public.visits where true;
delete from public.enrollments where true;
delete from public.students where true;
-- Every login that does not belong to a staff member is a student login.
delete from auth.users u where not exists (select 1 from public.staff s where s.email = lower(u.email));
commit;

select (select count(*) from public.students) as students,
       (select count(*) from auth.users u where not exists (select 1 from public.staff s where s.email = lower(u.email))) as student_logins,
       (select count(*) from auth.users) as staff_logins,
       (select count(*) from public.grades) as grades,
       (select count(*) from public.exam_payments) as payments;
