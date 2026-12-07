-- Paste all of this into the SQL editor of the Supabase project mqytduhmnfxjsuntuhab and press Run.
-- It is one transaction: if anything fails, nothing changes.
begin;

-- Only for a project that already holds an older version of the app. Skip it in a new project.
-- Moves the old tables and functions into a schema the API cannot reach. Nothing is deleted,
-- apart from triggers on accounts and access rules on photos, whose definitions are saved first.

create schema old_app;
revoke all on schema old_app from public;

create table old_app.removed_rules as
  select 'trigger' as kind, tgname::text as name, pg_get_triggerdef(t.oid) as definition
  from pg_trigger t
  where tgrelid = 'auth.users'::regclass and not tgisinternal
  union all
  select 'policy', policyname::text, concat_ws(' | ', cmd, roles::text, qual, with_check)
  from pg_policies
  where schemaname = 'storage' and tablename = 'objects';

do $$
declare
  item record;
begin
  for item in select tgname from pg_trigger where tgrelid = 'auth.users'::regclass and not tgisinternal loop
    execute format('drop trigger %I on auth.users', item.tgname);
  end loop;

  for item in select policyname from pg_policies where schemaname = 'storage' and tablename = 'objects' loop
    execute format('drop policy %I on storage.objects', item.policyname);
  end loop;

  for item in select tablename from pg_publication_tables
              where pubname = 'supabase_realtime' and schemaname = 'public' loop
    execute format('alter publication supabase_realtime drop table public.%I', item.tablename);
  end loop;

  for item in select c.relname, c.relkind from pg_class c
              where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
                and not exists (select 1 from pg_depend d where d.objid = c.oid and d.deptype = 'e') loop
    execute format('alter %s public.%I set schema old_app',
      case item.relkind when 'v' then 'view' when 'm' then 'materialized view' else 'table' end, item.relname);
  end loop;

  for item in select p.oid::regprocedure as signature from pg_proc p
              where p.pronamespace = 'public'::regnamespace
                and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e') loop
    execute format('alter routine %s set schema old_app', item.signature);
  end loop;
end;
$$;

revoke all on all tables in schema old_app from anon, authenticated;
revoke all on all routines in schema old_app from public, anon, authenticated;

-- Tables, constraints and indexes.

create table public.profiles (
  id              uuid primary key references auth.users (id) on delete cascade,
  email           text unique not null,
  full_name       text not null,
  -- "role" decides what the database allows. "roles" lets one account open several dashboards.
  role            text not null default 'student'
                  check (role in ('student', 'tutor', 'leadership', 'master')),
  roles           text[] not null default '{student}',
  grade_level     text,
  subjects        text[] not null default '{}',
  bio             text not null default '',
  avatar_url      text,
  qualifications  text not null default '',
  availability    text not null default '',
  knowledge_level text not null default '',
  goal_hours      integer not null default 30,
  avg_rating      numeric(3, 2) not null default 5.00,
  created_at      timestamptz not null default now()
);

-- A student asks a tutor for help: pending -> accepted -> scheduled -> completed, or declined.
create table public.requests (
  id           uuid primary key default gen_random_uuid(),
  student_id   uuid not null references public.profiles (id) on delete cascade,
  tutor_id     uuid not null references public.profiles (id) on delete cascade,
  subject      text not null,
  status       text not null default 'pending'
               check (status in ('pending', 'accepted', 'scheduled', 'completed', 'declined')),
  meeting_date timestamptz,
  notes        text,
  accepted_by  uuid references public.profiles (id) on delete set null,
  accepted_at  timestamptz,
  created_at   timestamptz not null default now(),
  check (student_id <> tutor_id)
);

-- Volunteer hours. They count once leadership approves them.
create table public.hours_logs (
  id           uuid primary key default gen_random_uuid(),
  tutor_id     uuid not null references public.profiles (id) on delete cascade,
  student_id   uuid not null references public.profiles (id) on delete cascade,
  session_date timestamptz not null,
  hours        numeric(5, 2) not null check (hours > 0 and hours <= 24),
  subject      text not null,
  notes        text,
  approved     boolean not null default false,
  approved_by  uuid references public.profiles (id) on delete set null,
  approved_at  timestamptz,
  created_at   timestamptz not null default now()
);

create table public.conversations (
  id              uuid primary key default gen_random_uuid(),
  participant1_id uuid not null references public.profiles (id) on delete cascade,
  participant2_id uuid not null references public.profiles (id) on delete cascade,
  last_message    text,
  last_message_at timestamptz,
  created_at      timestamptz not null default now(),
  check (participant1_id <> participant2_id)
);

-- One conversation per pair of people, whoever started it.
create unique index conversations_pair_idx on public.conversations (
  least(participant1_id, participant2_id),
  greatest(participant1_id, participant2_id)
);

create table public.messages (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations (id) on delete cascade,
  sender_id       uuid not null references public.profiles (id) on delete cascade,
  content         text not null,
  read            boolean not null default false,
  created_at      timestamptz not null default now()
);

create table public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.profiles (id) on delete cascade,
  title      text not null,
  body       text not null,
  link       text,
  read       boolean not null default false,
  created_at timestamptz not null default now()
);

-- Outgoing email waits here. The service that would send it was never built.
create table public.email_queue (
  id                uuid primary key default gen_random_uuid(),
  recipient_user_id uuid not null references public.profiles (id) on delete cascade,
  recipient_email   text not null,
  subject           text not null,
  body              text not null,
  status            text not null default 'pending',
  metadata          jsonb,
  sent_at           timestamptz,
  created_at        timestamptz not null default now()
);

create table public.announcements (
  id          uuid primary key default gen_random_uuid(),
  author_id   uuid not null references public.profiles (id) on delete cascade,
  title       text not null,
  body        text not null,
  pinned      boolean not null default false,
  target_role text not null default 'all' check (target_role in ('all', 'student', 'tutor')),
  created_at  timestamptz not null default now()
);

create index requests_student_idx on public.requests (student_id);
create index requests_tutor_idx on public.requests (tutor_id);
create index hours_logs_student_idx on public.hours_logs (student_id);
create index hours_logs_tutor_idx on public.hours_logs (tutor_id);
create index conversations_second_idx on public.conversations (participant2_id);
create index messages_conversation_idx on public.messages (conversation_id, created_at);
create index notifications_user_idx on public.notifications (user_id, created_at desc);
create index announcements_created_idx on public.announcements (created_at desc);

-- Functions and triggers.
--
-- The helpers are SECURITY DEFINER so that a policy on "profiles" can look at "profiles"
-- without calling itself forever. Each one sets an empty search_path and answers only about
-- the person who is signed in.

create function public.my_role()
returns text
language sql stable security definer set search_path = ''
as $$
  select role from public.profiles where id = auth.uid();
$$;

create function public.is_staff()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce(public.my_role() in ('leadership', 'master'), false);
$$;

create function public.is_tutor(person uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (select 1 from public.profiles where id = person and role = 'tutor');
$$;

-- True when the signed-in user and the other person share a request or a conversation.
create function public.works_with(person uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.requests
    where (student_id = auth.uid() and tutor_id = person)
       or (tutor_id = auth.uid() and student_id = person)
  ) or exists (
    select 1 from public.conversations
    where (participant1_id = auth.uid() and participant2_id = person)
       or (participant2_id = auth.uid() and participant1_id = person)
  );
$$;

-- Creates the profile when someone signs up. Everything in raw_user_meta_data comes from the
-- browser, so the role is limited to the two that people may choose for themselves.
-- An error here cancels the sign-up, which means no account can exist without a profile.
create function public.create_profile_for_new_user()
returns trigger
language plpgsql security definer set search_path = ''
as $$
declare
  meta jsonb := coalesce(new.raw_user_meta_data, '{}'::jsonb);
  chosen_role text := case when meta ->> 'role' = 'tutor' then 'tutor' else 'student' end;
  chosen_subjects text[] := '{}';
begin
  if jsonb_typeof(meta -> 'subjects') = 'array' then
    select coalesce(array_agg(subject), '{}') into chosen_subjects
    from jsonb_array_elements_text(meta -> 'subjects') as subject;
  elsif nullif(meta ->> 'subjects', '') is not null then
    chosen_subjects := array[meta ->> 'subjects'];
  end if;

  insert into public.profiles
    (id, email, full_name, role, roles, grade_level, subjects, bio, qualifications)
  values (
    new.id,
    new.email,
    coalesce(nullif(meta ->> 'full_name', ''), new.email),
    chosen_role,
    array[chosen_role],
    nullif(meta ->> 'grade_level', ''),
    chosen_subjects,
    coalesce(meta ->> 'bio', ''),
    coalesce(meta ->> 'qualifications', '')
  );
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.create_profile_for_new_user();

-- The only way to change a role from the app. Clients cannot update the column directly.
create function public.set_user_role(target_user uuid, new_role text)
returns void
language plpgsql security definer set search_path = ''
as $$
begin
  if public.my_role() is distinct from 'master' then
    raise exception 'Only the master account can change roles' using errcode = '42501';
  end if;
  if target_user = auth.uid() then
    raise exception 'You cannot change your own role' using errcode = '42501';
  end if;
  update public.profiles set role = new_role, roles = array[new_role] where id = target_user;
  if not found then
    raise exception 'User not found';
  end if;
end;
$$;

-- Tells the other person when a request is sent, answered or scheduled.
create function public.notify_about_request()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.notifications (user_id, title, body, link)
    values (new.tutor_id, 'New tutoring request',
            'A student asked for help with ' || new.subject || '.', '/tutordashboard');
  elsif new.status is distinct from old.status then
    if new.status = 'scheduled' then
      insert into public.notifications (user_id, title, body, link)
      values (new.tutor_id, 'Session scheduled',
              'A student picked a time for ' || new.subject || '.', '/tutordashboard');
    elsif new.status in ('accepted', 'declined') then
      insert into public.notifications (user_id, title, body, link)
      values (new.student_id,
              case when old.status = 'scheduled' then 'Pick a new time'
                   else 'Request ' || new.status end,
              case when old.status = 'scheduled'
                   then 'Your tutor asked to move your ' || new.subject || ' session.'
                   else 'Your request for help with ' || new.subject || ' was ' || new.status || '.' end,
              '/studentdashboard');
    end if;
  end if;
  return new;
end;
$$;

create trigger on_request_change
  after insert or update on public.requests
  for each row execute function public.notify_about_request();

-- Postgres lets everyone run new functions by default. Allow signed-in users only, and keep
-- the trigger functions private.
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function
  public.my_role(), public.is_staff(), public.is_tutor(uuid), public.works_with(uuid),
  public.set_user_role(uuid, text)
to authenticated;

-- Who can do what. Three layers work together:
--   1. Grants decide which columns a signed-in user can write at all.
--   2. Row level security decides which rows they can read or write.
--   3. Anything more sensitive goes through a function, such as set_user_role().
-- Visitors who are not signed in get nothing.

revoke all on all tables in schema public from anon, authenticated;
-- The server key skips row level security but still needs table privileges.
grant all on all tables in schema public to service_role;

alter table public.profiles      enable row level security;
alter table public.requests      enable row level security;
alter table public.hours_logs    enable row level security;
alter table public.conversations enable row level security;
alter table public.messages      enable row level security;
alter table public.notifications enable row level security;
alter table public.email_queue   enable row level security;
alter table public.announcements enable row level security;

-- Profiles ---------------------------------------------------------------------------------
-- No insert (the sign-up trigger does it), and no update of role, roles, email or avg_rating.
grant select on public.profiles to authenticated;
grant update (full_name, grade_level, subjects, bio, avatar_url, qualifications, availability,
              knowledge_level, goal_hours)
  on public.profiles to authenticated;

create policy "Read own profile, tutors, people you work with, or all as staff"
  on public.profiles for select to authenticated
  using (
    id = (select auth.uid())
    or role = 'tutor'
    or (select public.is_staff())
    or public.works_with(id)
  );

create policy "Update own profile"
  on public.profiles for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- Requests ---------------------------------------------------------------------------------
-- student_id, tutor_id and subject cannot change once a request is sent.
grant select on public.requests to authenticated;
grant insert (student_id, tutor_id, subject, notes, status) on public.requests to authenticated;
grant update (status, meeting_date, notes, accepted_by, accepted_at)
  on public.requests to authenticated;

create policy "Read own requests, or all as staff"
  on public.requests for select to authenticated
  using ((select auth.uid()) in (student_id, tutor_id) or (select public.is_staff()));

create policy "Students send requests to tutors"
  on public.requests for insert to authenticated
  with check (
    student_id = (select auth.uid()) and status = 'pending' and public.is_tutor(tutor_id)
  );

create policy "Tutors answer their requests"
  on public.requests for update to authenticated
  using (tutor_id = (select auth.uid()))
  with check (tutor_id = (select auth.uid()));

create policy "Students schedule accepted requests"
  on public.requests for update to authenticated
  using (student_id = (select auth.uid()) and status = 'accepted')
  with check (
    student_id = (select auth.uid()) and status = 'scheduled' and meeting_date is not null
  );

create policy "Staff manage requests"
  on public.requests for update to authenticated
  using ((select public.is_staff()))
  with check ((select public.is_staff()));

-- Hours ------------------------------------------------------------------------------------
-- Tutors cannot write "approved", so they cannot approve their own hours.
grant select on public.hours_logs to authenticated;
grant insert (tutor_id, student_id, session_date, hours, subject, notes)
  on public.hours_logs to authenticated;
grant update (approved, approved_by, approved_at) on public.hours_logs to authenticated;

create policy "Read own hours, or all as staff"
  on public.hours_logs for select to authenticated
  using ((select auth.uid()) in (student_id, tutor_id) or (select public.is_staff()));

create policy "Tutors log hours with their students"
  on public.hours_logs for insert to authenticated
  with check (tutor_id = (select auth.uid()) and public.works_with(student_id));

create policy "Staff approve hours, but not their own"
  on public.hours_logs for update to authenticated
  using ((select public.is_staff()) and tutor_id <> (select auth.uid()))
  with check ((select public.is_staff()) and approved_by = (select auth.uid()));

-- Conversations and messages ---------------------------------------------------------------
grant select on public.conversations to authenticated;
grant insert (participant1_id, participant2_id) on public.conversations to authenticated;
grant update (last_message, last_message_at) on public.conversations to authenticated;

create policy "Read own conversations"
  on public.conversations for select to authenticated
  using ((select auth.uid()) in (participant1_id, participant2_id));

create policy "Start a conversation with a tutor or someone you work with"
  on public.conversations for insert to authenticated
  with check (
    participant1_id = (select auth.uid())
    and (public.is_tutor(participant2_id) or public.works_with(participant2_id))
  );

create policy "Update the preview of own conversations"
  on public.conversations for update to authenticated
  using ((select auth.uid()) in (participant1_id, participant2_id))
  with check ((select auth.uid()) in (participant1_id, participant2_id));

grant select on public.messages to authenticated;
grant insert (conversation_id, sender_id, content, read) on public.messages to authenticated;
grant update (read) on public.messages to authenticated;

-- The subquery is filtered by the conversation policy above, so it only finds your own.
create policy "Read messages in own conversations"
  on public.messages for select to authenticated
  using (conversation_id in (select id from public.conversations));

create policy "Send messages as yourself"
  on public.messages for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and conversation_id in (select id from public.conversations)
  );

create policy "Mark received messages as read"
  on public.messages for update to authenticated
  using (
    sender_id <> (select auth.uid())
    and conversation_id in (select id from public.conversations)
  );

-- Notifications: the database writes them, people read them ----------------------------------
grant select on public.notifications to authenticated;
grant update (read) on public.notifications to authenticated;

create policy "Read own notifications"
  on public.notifications for select to authenticated
  using (user_id = (select auth.uid()));

create policy "Mark own notifications as read"
  on public.notifications for update to authenticated
  using (user_id = (select auth.uid()));

-- Email queue: write only, and only to people you work with ----------------------------------
grant insert (recipient_user_id, recipient_email, subject, body, status, metadata)
  on public.email_queue to authenticated;

create policy "Queue email to people you work with"
  on public.email_queue for insert to authenticated
  with check (
    status = 'pending'
    and public.works_with(recipient_user_id)
    and recipient_email = (select p.email from public.profiles p where p.id = recipient_user_id)
  );

-- Announcements ----------------------------------------------------------------------------
grant select, delete on public.announcements to authenticated;
grant insert (author_id, title, body, pinned, target_role) on public.announcements to authenticated;
grant update (title, body, pinned, target_role) on public.announcements to authenticated;

create policy "Read announcements meant for you"
  on public.announcements for select to authenticated
  using (
    target_role in ('all', (select public.my_role())) or (select public.is_staff())
  );

create policy "Staff post announcements"
  on public.announcements for insert to authenticated
  with check ((select public.is_staff()) and author_id = (select auth.uid()));

create policy "Staff edit announcements"
  on public.announcements for update to authenticated
  using ((select public.is_staff()));

create policy "Staff delete announcements"
  on public.announcements for delete to authenticated
  using ((select public.is_staff()));

-- Profile photos: public to view, and each user uploads into a folder named after their id -----
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 2097152, array['image/png', 'image/jpeg', 'image/webp'])
on conflict (id) do nothing;

create policy "Upload own avatar"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'avatars' and (storage.foldername(name))[1] = (select auth.uid())::text
  );

-- Live updates. Supabase checks the select policies above before sending a change to anyone. ---
alter publication supabase_realtime add table
  public.requests, public.hours_logs, public.conversations, public.messages,
  public.notifications, public.announcements;

-- Sample people and activity for the public demo. Everyone here is made up.
-- Run once in a new project, after the migrations and before 2_read_only.sql.

create schema demo;

-- Short ids such as demo.person(1) keep the rows below readable.
create function demo.person(n int) returns uuid language sql immutable
  as $$ select ('00000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;

-- A time of day, some days from today, in school time.
create function demo.at(days int, clock time) returns timestamptz language sql stable
  as $$ select ((now() at time zone 'America/Los_Angeles')::date + days + clock)
               at time zone 'America/Los_Angeles' $$;

-- The sign-up trigger turns each of these into a profile.
insert into auth.users
  (id, instance_id, aud, role, email, raw_user_meta_data, raw_app_meta_data, email_confirmed_at,
   created_at, updated_at, confirmation_token, recovery_token, email_change,
   email_change_token_new)
select demo.person(n), '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       mail || '@example.com',
       jsonb_build_object('full_name', full_name, 'role', kind, 'grade_level', grade,
                          'subjects', subjects, 'bio', bio),
       '{"provider": "email", "providers": ["email"]}', now(), now(), now(), '', '', '', ''
from (values
  (1,  'student',    'Alex Rivera',   'student', '10th Grade', '["Physics"]'::jsonb,
       'Getting ready for AP Physics next year.'),
  (2,  'tutor',      'Emily Chen',    'tutor',   '12th Grade', '["Physics", "Algebra II"]',
       'I like drawing a problem before solving it. Happy to help with labs too.'),
  (3,  'leadership', 'Jordan Blake',  'tutor',   '12th Grade', '[]', ''),
  (4,  'master',     'Morgan Reed',   'tutor',   '12th Grade', '[]', ''),
  (11, 'michael',    'Michael Lee',   'tutor',   '11th Grade', '["Chemistry"]',
       'Stoichiometry finally clicked for me last year, so I know where it gets confusing.'),
  (12, 'sophia',     'Sophia Kim',    'tutor',   '12th Grade', '["Biology"]',
       'I make flashcards for everything and I share them.'),
  (13, 'david',      'David Nguyen',  'tutor',   '11th Grade', '["Computer Science", "Java"]',
       'We can debug your own code together, line by line.'),
  (14, 'olivia',     'Olivia Garcia', 'tutor',   '12th Grade', '["English", "Essay writing"]',
       'Bring a messy first draft. That is the best place to start.'),
  (15, 'james',      'James Wilson',  'tutor',   '11th Grade', '["US History"]',
       'I turn each unit into a timeline you can remember.'),
  (16, 'ava',        'Ava Martinez',  'tutor',   '12th Grade', '["Economics"]',
       'Graphs first, vocabulary second.'),
  (17, 'ethan',      'Ethan Davis',   'tutor',   '12th Grade', '["Psychology"]',
       'Good for exam review and study plans.'),
  (21, 'noah',       'Noah Brooks',   'student', '9th Grade',  '[]', ''),
  (22, 'mia',        'Mia Torres',    'student', '11th Grade', '[]', ''),
  (23, 'liam',       'Liam Foster',   'student', '10th Grade', '[]', ''),
  (24, 'zoe',        'Zoe Adams',     'student', '9th Grade',  '[]', '')
) as people (n, mail, full_name, kind, grade, subjects, bio);

-- Visitors sign in as the first four. The password is public on purpose, because
-- 2_read_only.sql stops everyone from changing anything.
update auth.users
set encrypted_password = extensions.crypt('student-mentoring-demo', extensions.gen_salt('bf'))
where id in (demo.person(1), demo.person(2), demo.person(3), demo.person(4));

insert into auth.identities
  (provider_id, user_id, provider, identity_data, last_sign_in_at, created_at, updated_at)
select id::text, id, 'email',
       jsonb_build_object('sub', id::text, 'email', email, 'email_verified', true),
       now(), now(), now()
from auth.users
where id in (demo.person(1), demo.person(2), demo.person(3), demo.person(4));

update public.profiles set role = 'leadership', roles = '{leadership}' where id = demo.person(3);
update public.profiles set role = 'master', roles = '{master,leadership,tutor,student}'
where id = demo.person(4);
update public.profiles set goal_hours = 12, knowledge_level = 'Algebra II, some trigonometry'
where id = demo.person(1);

-- The same photos as the cards on the homepage.
update public.profiles p
set avatar_url = 'https://images.unsplash.com/photo-' || photo || '?auto=format&fit=crop&q=80&w=200'
from (values
  (2,  '1494790108377-be9c29b29330'), (11, '1500648767791-00dcc994a43e'),
  (12, '1573496359142-b8d87734a5a2'), (13, '1539571696357-5a69c17a67c6'),
  (14, '1580489944761-15a19d654956'), (15, '1472099645785-5658abf4ff4e'),
  (16, '1544005313-94ddf0286df2'),    (17, '1527980965255-d3b416303d12')
) as photos (n, photo)
where p.id = demo.person(n);

insert into public.requests (student_id, tutor_id, subject, status, meeting_date, created_at)
select demo.person(student), demo.person(tutor), subject, status, meeting, created
from (values
  (1,  2,  'Physics',          'scheduled', demo.at(2, '16:00'), demo.at(-20, '15:10')),
  (1,  11, 'Chemistry',        'accepted',  null,                demo.at(-2, '17:40')),
  (1,  14, 'Essay writing',    'pending',   null,                demo.at(-1, '19:05')),
  (23, 2,  'Algebra II',       'scheduled', demo.at(4, '15:30'), demo.at(-12, '12:15')),
  (24, 2,  'Physics',          'accepted',  null,                demo.at(-3, '16:20')),
  (21, 2,  'Algebra II',       'pending',   null,                demo.at(-1, '18:30')),
  (22, 2,  'Physics',          'pending',   null,                demo.at(-1, '20:15')),
  (22, 13, 'Java',             'pending',   null,                demo.at(-2, '13:45')),
  (21, 12, 'Biology',          'scheduled', demo.at(3, '17:00'), demo.at(-9, '14:00')),
  (24, 13, 'Computer Science', 'scheduled', demo.at(5, '16:30'), demo.at(-8, '11:30'))
) as r (student, tutor, subject, status, meeting, created);

insert into public.hours_logs
  (tutor_id, student_id, session_date, hours, subject, notes, approved, approved_by, approved_at, created_at)
select demo.person(tutor), demo.person(student), held, hours, subject, notes, ok,
       case when ok then demo.person(3) end, case when ok then held + interval '1 day' end,
       held + interval '2 hours'
from (values
  (2,  1,  demo.at(-18, '16:00'), 1.5,  'Physics',          'Free-body diagrams and Newton''s second law.', true),
  (2,  1,  demo.at(-11, '16:00'), 1,    'Physics',          'Inclined planes. Friction needs one more round.', true),
  (2,  1,  demo.at(-4, '16:00'),  1.5,  'Physics',          'Friction review, then energy conservation.', false),
  (2,  23, demo.at(-9, '15:30'),  1,    'Algebra II',       'Factoring and completing the square.', true),
  (2,  23, demo.at(-2, '15:30'),  1.25, 'Algebra II',       'Graphing parabolas from vertex form.', false),
  (12, 21, demo.at(-6, '17:00'),  1,    'Biology',          'Cell respiration flashcards.', true),
  (13, 24, demo.at(-3, '16:30'),  2,    'Computer Science', 'Loops and arrays, ending with a small game.', false)
) as h (tutor, student, held, hours, subject, notes, ok);

insert into public.conversations (id, participant1_id, participant2_id, created_at)
values (demo.person(101), demo.person(1),  demo.person(2), demo.at(-20, '15:20')),
       (demo.person(102), demo.person(1),  demo.person(11), demo.at(-2, '18:00')),
       (demo.person(103), demo.person(23), demo.person(2), demo.at(-12, '12:30'));

insert into public.messages (conversation_id, sender_id, content, read, created_at)
select demo.person(conversation), demo.person(sender), content, seen, sent
from (values
  (101, 1,  'Hi Emily! Could we go over friction again on our next session?', true,  demo.at(-3, '17:05')),
  (101, 2,  'Of course. Bring the worksheet you got stuck on.',               true,  demo.at(-3, '17:20')),
  (101, 1,  'Will do, thank you!',                                            true,  demo.at(-3, '17:22')),
  (101, 2,  'I added two practice problems for before we meet.',              false, demo.at(-1, '16:45')),
  (102, 11, 'Hi Alex, I accepted your request. Pick any time that works.',    false, demo.at(-1, '15:30')),
  (103, 23, 'Is it okay if we start ten minutes later this week?',            false, demo.at(-1, '14:10'))
) as m (conversation, sender, content, seen, sent);

update public.conversations c
set last_message = m.content, last_message_at = m.created_at
from (select distinct on (conversation_id) * from public.messages
      order by conversation_id, created_at desc) m
where m.conversation_id = c.id;

insert into public.announcements (author_id, title, body, pinned, target_role, created_at)
values
  (demo.person(3), 'Finals study week',
   'Tutors are adding extra sessions the week before finals. Send your requests early so everyone gets a spot.',
   true, 'all', demo.at(-2, '09:00')),
  (demo.person(3), 'Log your hours by Friday',
   'Please log every session by Friday evening so we can approve volunteer hours over the weekend.',
   false, 'tutor', demo.at(-5, '10:30')),
  (demo.person(3), 'How to get more out of a session',
   'Tell your tutor what you already tried. It saves the first ten minutes.',
   false, 'student', demo.at(-8, '12:00'));

-- The request trigger wrote one notification per row above, all dated now. Keep a realistic few.
delete from public.notifications where id is not null;
insert into public.notifications (user_id, title, body, link, read, created_at)
values
  (demo.person(1), 'Request accepted', 'Your request for help with Chemistry was accepted.',
   '/studentdashboard', false, demo.at(-1, '15:29')),
  (demo.person(1), 'Request accepted', 'Your request for help with Physics was accepted.',
   '/studentdashboard', true, demo.at(-19, '16:00')),
  (demo.person(2), 'New tutoring request', 'A student asked for help with Physics.',
   '/tutordashboard', false, demo.at(-1, '20:15')),
  (demo.person(2), 'New tutoring request', 'A student asked for help with Algebra II.',
   '/tutordashboard', false, demo.at(-1, '18:30')),
  (demo.person(2), 'Session scheduled', 'A student picked a time for Physics.',
   '/tutordashboard', true, demo.at(-4, '18:00'));

-- Keeps the sample dates current: "in two days" stays two days away, whenever someone visits.
-- Anyone may call it, because it does nothing more than once a day.
create table demo.state (moved_on date not null);
insert into demo.state values ((now() at time zone 'America/Los_Angeles')::date);

create function public.refresh_demo()
returns void
language plpgsql security definer set search_path = ''
as $$
declare
  today date := (now() at time zone 'America/Los_Angeles')::date;
  late int;
begin
  select today - moved_on into late from demo.state for update;
  if late <= 0 then return; end if;

  update public.requests set meeting_date = meeting_date + make_interval(days => late),
    created_at = created_at + make_interval(days => late) where id is not null;
  update public.hours_logs set session_date = session_date + make_interval(days => late),
    approved_at = approved_at + make_interval(days => late),
    created_at = created_at + make_interval(days => late) where id is not null;
  update public.conversations set last_message_at = last_message_at + make_interval(days => late)
    where id is not null;
  update public.messages set created_at = created_at + make_interval(days => late) where id is not null;
  update public.notifications set created_at = created_at + make_interval(days => late) where id is not null;
  update public.announcements set created_at = created_at + make_interval(days => late) where id is not null;
  update demo.state set moved_on = today where moved_on is not null;
end;
$$;
revoke execute on function public.refresh_demo() from public;
grant execute on function public.refresh_demo() to anon, authenticated;

-- Locks the public demo. Visitors share four accounts whose password is public, so the
-- database itself has to refuse every change. Run after 1_sample_data.sql.

-- Taking a privilege away from a table also takes it away from each of its columns.
revoke insert, update, delete, truncate on all tables in schema public from anon, authenticated;
revoke execute on function public.set_user_role(uuid, text) from authenticated;
drop policy "Upload own avatar" on storage.objects;

-- Supabase Auth writes to auth.users on its own, so it needs its own lock: no new accounts,
-- and nobody can change the password or email that the next visitor needs.
create function demo.refuse_account_change()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  raise exception 'Accounts cannot be created or changed in the demo' using errcode = '42501';
end;
$$;

create trigger demo_no_sign_up
  before insert on auth.users
  for each row execute function demo.refuse_account_change();

create trigger demo_no_account_change
  before update on auth.users
  for each row
  when (
    old.encrypted_password is distinct from new.encrypted_password
    or old.email is distinct from new.email
    or old.email_change is distinct from new.email_change
    or old.raw_user_meta_data is distinct from new.raw_user_meta_data
  )
  execute function demo.refuse_account_change();

commit;
