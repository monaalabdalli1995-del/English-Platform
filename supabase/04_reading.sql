-- 04: Advanced Reading 1 — reading tests
-- Adds: server-controlled start window, per-test duration, and text answers
-- that accept several spellings. Run once in Supabase → SQL Editor → Run.
-- Existing listening tests keep working exactly as before.

-- 1. New columns ----------------------------------------------------------
alter table tests add column if not exists duration_seconds  int         not null default 1200;
alter table tests add column if not exists opens_at          timestamptz;
alter table tests add column if not exists entry_closes_at   timestamptz;
alter table tests add column if not exists player            text        not null default 'test.html';

-- The two listening tests kept the old 20-minute resume rule
update tests set duration_seconds = 1200 where duration_seconds is null;

-- 2. Answer normalisation (keeps digits; the old rule deleted them) --------
create or replace function norm_answer(p text) returns text
language sql immutable as $$
  select btrim(regexp_replace(
           regexp_replace(
             lower(regexp_replace(coalesce(p,''), '[^A-Za-z0-9 ]', ' ', 'g')),
             '^(a|an|the) ', ''),
           '\s+', ' ', 'g'))
$$;

-- same, with spaces removed: so "middleman" = "middle man", "5,000" = "5000"
create or replace function norm_tight(p text) returns text
language sql immutable as $$
  select replace(norm_answer(p), ' ', '')
$$;

-- 3. start_test: the START WINDOW is checked here, on the server, in UTC.
--    A student who changes the clock on their phone changes nothing.
create or replace function start_test(p_test text, p_student text)
returns json
language plpgsql security definer set search_path = public as $$
declare v_course text; v_open boolean; v_name text; v_grp text; v_started timestamptz;
        v_dur int; v_from timestamptz; v_until timestamptz;
begin
  select course_id, is_open, duration_seconds, opens_at, entry_closes_at
    into v_course, v_open, v_dur, v_from, v_until
    from tests where id = p_test;
  if v_course is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;
  if not v_open then return json_build_object('ok', false, 'reason', 'closed'); end if;

  select full_name, grp into v_name, v_grp from students
   where student_id = p_student and course_id = v_course;
  if v_name is null then return json_build_object('ok', false, 'reason', 'not_on_list'); end if;

  if exists (select 1 from submissions where test_id = p_test and student_id = p_student) then
    return json_build_object('ok', false, 'reason', 'already_submitted');
  end if;

  select started_at into v_started from attempts where test_id = p_test and student_id = p_student;

  -- the window only blocks a FIRST start; a student already inside may always resume
  if v_started is null then
    if v_from  is not null and now() < v_from  then return json_build_object('ok', false, 'reason', 'too_early'); end if;
    if v_until is not null and now() > v_until then return json_build_object('ok', false, 'reason', 'too_late');  end if;
    insert into attempts(test_id, student_id) values (p_test, p_student);
    v_started := now();
  elsif now() - v_started > make_interval(secs => v_dur) then
    return json_build_object('ok', false, 'reason', 'already_started');
  end if;

  return json_build_object('ok', true, 'name', v_name, 'grp', v_grp,
                           'elapsed', extract(epoch from now() - v_started));
end $$;

-- 4. submit_test: marking stays on the server.
--    "a" may now be a LIST of accepted spellings; a plain string behaves as before.
create or replace function submit_test(p_test text, p_student text, p_answers jsonb)
returns json
language plpgsql security definer set search_path = public as $$
declare v_key jsonb; v_course text; v_min int; v_name text; v_grp text; v_started timestamptz;
        k text; item jsonb; given text; ok boolean; alt jsonb;
        right_n int := 0; total_n int := 0; v_mark numeric;
begin
  select answer_key, course_id, coalesce(min_seconds,0)
    into v_key, v_course, v_min from tests where id = p_test;
  if v_key is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;

  select full_name, grp into v_name, v_grp from students
   where student_id = p_student and course_id = v_course;
  if v_name is null then return json_build_object('ok', false, 'reason', 'not_on_list'); end if;

  select started_at into v_started from attempts where test_id = p_test and student_id = p_student;
  if v_started is null then return json_build_object('ok', false, 'reason', 'not_started'); end if;
  if v_min > 0 and now() - v_started < make_interval(secs => v_min) then
    return json_build_object('ok', false, 'reason', 'too_early');
  end if;

  for k, item in select * from jsonb_each(v_key -> 'items') loop
    total_n := total_n + 1;
    given := coalesce(p_answers ->> k, '');
    ok := false;

    if jsonb_typeof(item -> 'a') = 'array' then
      -- new format: any listed spelling is accepted
      for alt in select * from jsonb_array_elements(item -> 'a') loop
        if norm_tight(given) <> '' and norm_tight(given) = norm_tight(alt #>> '{}') then
          ok := true;
        end if;
      end loop;
    elsif (item ->> 't') = 'text' then
      -- original rule, untouched, so the listening tests mark identically
      ok := upper(regexp_replace(given, '[^A-Za-z]', '', 'g')) = upper(item ->> 'a');
    else
      ok := lower(trim(given)) = lower(trim(item ->> 'a'));
    end if;

    if ok then right_n := right_n + 1; end if;
  end loop;

  v_mark := round(right_n::numeric * coalesce((v_key ->> 'max_mark')::numeric, total_n)
                  / greatest(total_n, 1), 2);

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

-- 5. The course ------------------------------------------------------------
insert into courses(id, institution, name)
values ('arf-ar1', 'Alrefaq University', 'Advanced Reading 1 (EL344)')
on conflict (id) do update set institution = excluded.institution, name = excluded.name;
