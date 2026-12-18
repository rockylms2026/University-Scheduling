-- Logins for every faculty member, for the Supabase SQL Editor. Run this AFTER setup.sql.
--
-- 1. On the line that says TYPE-THE-STARTING-PASSWORD-HERE, replace those words with the starting password
--    (at least 8 characters), keeping the single quotes around it.
-- 2. Click Run. Logins that already exist are left alone, so it is safe to run again.
-- 3. The last result lists every faculty email and whether its login is ready.
--
-- The password is not saved in this file or on GitHub. Everyone signs in with it once and changes it under
-- Settings, Your account.
do $logins$
declare
  pw   text := 'TYPE-THE-STARTING-PASSWORD-HERE';
  e    text;
  uid  uuid;
begin
  if pw = 'TYPE-THE-STARTING-PASSWORD-HERE' or length(pw) < 8 then
    raise exception 'Type a starting password of at least 8 characters first, at the top of this file.';
  end if;
  foreach e in array array['leonorav@laucv.edu', 'ronaldom@laucv.edu', 'charmaineu@laucv.edu', 'jericov@laucv.edu', 'abigailf@laucv.edu', 'fernandof@laucv.edu', 'estelat@laucv.edu', 'rodelm@laucv.edu', 'liezlc@laucv.edu', 'adrianr@laucv.edu', 'josephiner@laucv.edu', 'francisg@laucv.edu', 'doloresc@laucv.edu', 'evelynl@laucv.edu', 'paulineg@laucv.edu', 'arvint@laucv.edu', 'marivicp@laucv.edu', 'ramonv@laucv.edu', 'dianec@laucv.edu', 'francisi@laucv.edu', 'jennifers@laucv.edu', 'antoniom@laucv.edu', 'hillaryr@laucv.edu', 'remediost@laucv.edu', 'analynv@laucv.edu', 'virgilioq@laucv.edu', 'josefinao@laucv.edu', 'teresae@laucv.edu', 'amadon@laucv.edu', 'liwayways@laucv.edu', 'emilioa@laucv.edu', 'rosariog@laucv.edu', 'biancav@laucv.edu', 'jonathanb@laucv.edu', 'alvins@laucv.edu', 'manuelf@laucv.edu', 'juliusn@laucv.edu', 'rebeccam@laucv.edu', 'nathanielo@laucv.edu', 'rodolfou@laucv.edu', 'kimberlys@laucv.edu', 'rogeliol@laucv.edu', 'marissap@laucv.edu', 'ernestod@laucv.edu', 'mariela@laucv.edu', 'rafaelb@laucv.edu', 'paoloi@laucv.edu', 'lizas@laucv.edu', 'teresitav@laucv.edu', 'danielr@laucv.edu', 'patriciay@laucv.edu', 'rowenad@laucv.edu', 'kristinel@laucv.edu', 'joaquine@laucv.edu', 'benedictm@laucv.edu', 'angelicat@laucv.edu', 'ianb@laucv.edu', 'celester@laucv.edu', 'herminiob@laucv.edu', 'janinec@laucv.edu', 'rodrigos@laucv.edu', 'marjoriep@laucv.edu', 'marial@laucv.edu', 'kathleenr@laucv.edu', 'danicas@laucv.edu', 'dennisc@laucv.edu', 'rowenam@laucv.edu', 'markt@laucv.edu', 'maricarb@laucv.edu', 'ramone@laucv.edu', 'liezelc@laucv.edu', 'bernardoa@laucv.edu', 'angelicas@laucv.edu', 'lorenzog@laucv.edu', 'rosemariea@laucv.edu', 'joshuac@laucv.edu', 'elijahs@laucv.edu', 'josephm@laucv.edu', 'estherp@laucv.edu', 'danielm@laucv.edu', 'benjaminc@laucv.edu', 'ruths@laucv.edu'] loop
    -- Only people who have a role (setup.sql), and only once.
    if exists (select 1 from public.staff s where s.email = e) and not exists (select 1 from auth.users u where lower(u.email) = e) then
      uid := gen_random_uuid();
      insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
          raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
          confirmation_token, recovery_token, email_change, email_change_token_new)
        values ('00000000-0000-0000-0000-000000000000', uid, 'authenticated', 'authenticated', e,
          extensions.crypt(pw, extensions.gen_salt('bf')), now(),
          '{"provider": "email", "providers": ["email"]}'::jsonb, '{}'::jsonb, now(), now(), '', '', '', '');
      insert into auth.identities (user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
        values (uid, uid::text, jsonb_build_object('sub', uid::text, 'email', e, 'email_verified', true), 'email', now(), now(), now());
    end if;
  end loop;
end $logins$;

select s.email, s.full_name, s.role, case when u.id is null then 'NO LOGIN' else 'ready' end as login
from public.staff s left join auth.users u on lower(u.email) = s.email
where s.email like '%@laucv.edu'
order by s.role, s.email;
