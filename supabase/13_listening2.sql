-- 13: Listening Test 2 for Al-Hadhara English 1 and English 2 (31 December 2026, 8:00 pm)
-- The two recordings are swapped: English 1 takes the English 2 Listening Test 1, and English 2 takes the English 1 one.
-- Answer keys and the minimum listening time are copied inside the database; nothing secret is in this file.
-- Run once in Supabase -> SQL Editor -> Run. Safe to run again.

-- 1. Allow a test that the page ended early (3 exits, translation) to be sent before the recording ends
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
  -- a test ended early by the page (3 exits or translation) may be sent before the recording ends
  if v_min > 0 and coalesce(p_answers -> '_meta' ->> 'cancelled', '') = ''
     and now() - v_started < make_interval(secs => v_min) then
    return json_build_object('ok', false, 'reason', 'too_early');
  end if;

  for k, item in select * from jsonb_each(v_key -> 'items') loop
    total_n := total_n + 1;
    given := coalesce(p_answers ->> k, '');
    ok := false;
    if jsonb_typeof(item -> 'a') = 'array' then
      for alt in select * from jsonb_array_elements(item -> 'a') loop
        if close_enough(given, alt #>> '{}') then ok := true; end if;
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
                            away_count, away_seconds, elapsed_seconds, away_log,
                            cancelled, hard_exits, translate_warnings)
    values (p_test, p_student, v_name, v_grp, p_answers - '_meta', right_n, total_n, v_mark,
            nullif(m ->> 'away','')::int, nullif(m ->> 'awaySec','')::int,
            greatest(0, extract(epoch from now() - v_started)::int),
            m -> 'log',
            nullif(m ->> 'cancelled',''),
            nullif(m ->> 'hardExits','')::int,
            nullif(m ->> 'trWarn','')::int);
  exception when unique_violation then
    return json_build_object('ok', false, 'reason', 'already_submitted');
  end;

  return json_build_object('ok', true, 'mark', v_mark, 'correct', right_n, 'total', total_n);
end $$;

revoke all on function submit_test(text, text, jsonb) from public;
grant execute on function submit_test(text, text, jsonb) to anon, authenticated;

-- 2. The two new tests (answer key and timing copied from the swapped Listening Test 1)
insert into tests (id, title, course_id, is_open, answer_key, min_seconds, duration_seconds, opens_at, entry_closes_at, player, max_mark)
select 'alh-e1-listening-2', 'English 1 – Listening Test 2',
       (select course_id from tests where id = 'alh-e1-listening-1'),
       true, answer_key, min_seconds, 1200,
       timestamptz '2026-12-31 20:00:00+02', timestamptz '2026-12-31 20:15:00+02', 'test.html', coalesce(max_mark, 5)
  from tests where id = 'alh-e2-listening-1'
on conflict (id) do update set title = excluded.title, course_id = excluded.course_id, is_open = true,
  answer_key = excluded.answer_key, min_seconds = excluded.min_seconds, duration_seconds = excluded.duration_seconds,
  opens_at = excluded.opens_at, entry_closes_at = excluded.entry_closes_at, player = excluded.player, max_mark = excluded.max_mark;

insert into tests (id, title, course_id, is_open, answer_key, min_seconds, duration_seconds, opens_at, entry_closes_at, player, max_mark)
select 'alh-e2-listening-2', 'English 2 – Listening Test 2',
       (select course_id from tests where id = 'alh-e2-listening-1'),
       true, answer_key, min_seconds, 1200,
       timestamptz '2026-12-31 20:00:00+02', timestamptz '2026-12-31 20:15:00+02', 'test.html', coalesce(max_mark, 5)
  from tests where id = 'alh-e1-listening-1'
on conflict (id) do update set title = excluded.title, course_id = excluded.course_id, is_open = true,
  answer_key = excluded.answer_key, min_seconds = excluded.min_seconds, duration_seconds = excluded.duration_seconds,
  opens_at = excluded.opens_at, entry_closes_at = excluded.entry_closes_at, player = excluded.player, max_mark = excluded.max_mark;

-- 3. Check: two rows, each with its course, a key of 20 items and the 8:00–8:15 pm window
select id, title, course_id, is_open, jsonb_array_length(coalesce(jsonb_path_query_array(answer_key, '$.items.*'), '[]')) as key_items,
       min_seconds, opens_at, entry_closes_at
  from tests where id in ('alh-e1-listening-2', 'alh-e2-listening-2');
