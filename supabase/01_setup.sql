-- English Platform – database setup (run once in Supabase → SQL Editor → Run)
-- One database for ALL courses and institutions.

-- 1. Tables ---------------------------------------------------------------
create table if not exists courses (
  id          text primary key,            -- e.g. 'alh-e1', 'alh-e2', 'taj-ge103'
  institution text not null,
  name        text not null
);

create table if not exists students (
  student_id text not null,
  course_id  text not null references courses(id) on delete cascade,
  full_name  text not null,
  grp        text,
  primary key (student_id, course_id)
);

create table if not exists tests (
  id          text primary key,            -- e.g. 'alh-e1-listening-1'
  course_id   text not null references courses(id) on delete cascade,
  title       text not null,
  is_open     boolean not null default false,
  answer_key  jsonb not null,              -- kept private: never sent to students
  created_at  timestamptz not null default now()
);

create table if not exists attempts (
  test_id    text not null references tests(id) on delete cascade,
  student_id text not null,
  started_at timestamptz not null default now(),
  primary key (test_id, student_id)
);

create table if not exists submissions (
  id         bigserial primary key,
  test_id    text not null references tests(id) on delete cascade,
  student_id text not null,
  full_name  text,
  grp        text,
  answers    jsonb not null,
  correct    int,
  total      int,
  mark       numeric,
  created_at timestamptz not null default now(),
  unique (test_id, student_id)             -- one submission per student per test
);

-- 2. Security: nobody reads or writes tables directly except the lecturer ---
alter table courses     enable row level security;
alter table students    enable row level security;
alter table tests       enable row level security;
alter table attempts    enable row level security;
alter table submissions enable row level security;

create or replace function is_lecturer() returns boolean
language sql stable as $$
  select coalesce(auth.jwt() ->> 'email', '') = 'mona.alabdalli1995@gmail.com'
$$;

do $$
declare t text;
begin
  foreach t in array array['courses','students','tests','attempts','submissions'] loop
    execute format('drop policy if exists lecturer_all on %I', t);
    execute format('create policy lecturer_all on %I for all to authenticated using (is_lecturer()) with check (is_lecturer())', t);
  end loop;
end $$;

-- 3. What students are allowed to do (through these two functions only) ----

-- Start a test: checks the ID is on the course list, the test is open,
-- and the student has not started or submitted before (on ANY device).
create or replace function start_test(p_test text, p_student text)
returns json
language plpgsql security definer set search_path = public as $$
declare v_course text; v_open boolean; v_name text; v_grp text; v_started timestamptz;
begin
  select course_id, is_open into v_course, v_open from tests where id = p_test;
  if v_course is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;
  if not v_open then return json_build_object('ok', false, 'reason', 'closed'); end if;

  select full_name, grp into v_name, v_grp from students
   where student_id = p_student and course_id = v_course;
  if v_name is null then return json_build_object('ok', false, 'reason', 'not_on_list'); end if;

  if exists (select 1 from submissions where test_id = p_test and student_id = p_student) then
    return json_build_object('ok', false, 'reason', 'already_submitted');
  end if;

  select started_at into v_started from attempts where test_id = p_test and student_id = p_student;
  if v_started is null then
    insert into attempts(test_id, student_id) values (p_test, p_student);
    v_started := now();
  elsif now() - v_started > interval '20 minutes' then
    return json_build_object('ok', false, 'reason', 'already_started');
  end if;

  return json_build_object('ok', true, 'name', v_name, 'grp', v_grp,
                           'elapsed', extract(epoch from now() - v_started));
end $$;

-- Submit answers: the mark is calculated HERE, on the server, from the
-- private answer key. Students cannot change their mark. One submission only.
create or replace function submit_test(p_test text, p_student text, p_answers jsonb)
returns json
language plpgsql security definer set search_path = public as $$
declare v_key jsonb; v_course text; v_name text; v_grp text;
        k text; item jsonb; given text; right_n int := 0; total_n int := 0; v_mark numeric;
begin
  select answer_key, course_id into v_key, v_course from tests where id = p_test;
  if v_key is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;

  select full_name, grp into v_name, v_grp from students
   where student_id = p_student and course_id = v_course;
  if v_name is null then return json_build_object('ok', false, 'reason', 'not_on_list'); end if;
  if not exists (select 1 from attempts where test_id = p_test and student_id = p_student) then
    return json_build_object('ok', false, 'reason', 'not_started');
  end if;

  for k, item in select * from jsonb_each(v_key -> 'items') loop
    total_n := total_n + 1;
    given := coalesce(p_answers ->> k, '');
    if (item ->> 't') = 'text' then
      if upper(regexp_replace(given, '[^A-Za-z]', '', 'g')) = upper(item ->> 'a') then right_n := right_n + 1; end if;
    else
      if lower(trim(given)) = lower(trim(item ->> 'a')) then right_n := right_n + 1; end if;
    end if;
  end loop;

  v_mark := round(right_n::numeric * coalesce((v_key ->> 'max_mark')::numeric, total_n) / greatest(total_n, 1), 2);

  begin
    insert into submissions(test_id, student_id, full_name, grp, answers, correct, total, mark)
    values (p_test, p_student, v_name, v_grp, p_answers, right_n, total_n, v_mark);
  exception when unique_violation then
    return json_build_object('ok', false, 'reason', 'already_submitted');
  end;

  return json_build_object('ok', true, 'mark', v_mark, 'correct', right_n, 'total', total_n);
end $$;

revoke all on function start_test(text, text)         from public;
revoke all on function submit_test(text, text, jsonb) from public;
grant execute on function start_test(text, text)         to anon, authenticated;
grant execute on function submit_test(text, text, jsonb) to anon, authenticated;

-- Lecturer access through the dashboard (row rules above still limit it to the lecturer)
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
