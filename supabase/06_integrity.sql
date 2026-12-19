-- 06: exam-integrity record + correct mark total on the dashboard
-- Run once in Supabase -> SQL Editor -> Run. Safe to run again.

-- 1. What the page reports about each sitting
alter table submissions add column if not exists away_count     int;
alter table submissions add column if not exists away_seconds   int;
alter table submissions add column if not exists elapsed_seconds int;

-- 2. The dashboard needs each test's total, not a hard-coded 5
alter table tests add column if not exists max_mark int;
update tests set max_mark = coalesce((answer_key ->> 'max_mark')::int, 5) where max_mark is null;

-- 3. submit_test also stores the integrity record sent with the answers
create or replace function submit_test(p_test text, p_student text, p_answers jsonb)
returns json
language plpgsql security definer set search_path = public as $$
declare v_key jsonb; v_course text; v_min int; v_name text; v_grp text; v_started timestamptz;
        k text; item jsonb; given text; ok boolean; alt jsonb; m jsonb;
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
      for alt in select * from jsonb_array_elements(item -> 'a') loop
        if norm_tight(given) <> '' and norm_tight(given) = norm_tight(alt #>> '{}') then ok := true; end if;
      end loop;
    elsif (item ->> 't') = 'text' then
      ok := upper(regexp_replace(given, '[^A-Za-z]', '', 'g')) = upper(item ->> 'a');
    else
      ok := lower(trim(given)) = lower(trim(item ->> 'a'));
    end if;
    if ok then right_n := right_n + 1; end if;
  end loop;

  v_mark := round(right_n::numeric * coalesce((v_key ->> 'max_mark')::numeric, total_n)
                  / greatest(total_n, 1), 2);

  m := p_answers -> '_meta';

  begin
    insert into submissions(test_id, student_id, full_name, grp, answers, correct, total, mark,
                            away_count, away_seconds, elapsed_seconds)
    values (p_test, p_student, v_name, v_grp, p_answers - '_meta', right_n, total_n, v_mark,
            nullif(m ->> 'away','')::int,
            nullif(m ->> 'awaySec','')::int,
            greatest(0, extract(epoch from now() - v_started)::int));
  exception when unique_violation then
    return json_build_object('ok', false, 'reason', 'already_submitted');
  end;

  return json_build_object('ok', true, 'mark', v_mark, 'correct', right_n, 'total', total_n);
end $$;

revoke all on function submit_test(text, text, jsonb) from public;
grant execute on function submit_test(text, text, jsonb) to anon, authenticated;
