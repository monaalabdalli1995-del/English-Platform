-- 03: the server refuses answers sent before the recording could have ended
alter table tests add column if not exists min_seconds int not null default 0;
update tests set min_seconds = 690 where id = 'alh-e1-listening-1';  -- recording ~12 min
update tests set min_seconds = 615 where id = 'alh-e2-listening-1';  -- recording ~11 min

create or replace function submit_test(p_test text, p_student text, p_answers jsonb)
returns json
language plpgsql security definer set search_path = public as $$
declare v_key jsonb; v_course text; v_min int; v_name text; v_grp text; v_started timestamptz;
        k text; item jsonb; given text; right_n int := 0; total_n int := 0; v_mark numeric;
begin
  select answer_key, course_id, min_seconds into v_key, v_course, v_min from tests where id = p_test;
  if v_key is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;

  select full_name, grp into v_name, v_grp from students
   where student_id = p_student and course_id = v_course;
  if v_name is null then return json_build_object('ok', false, 'reason', 'not_on_list'); end if;

  select started_at into v_started from attempts where test_id = p_test and student_id = p_student;
  if v_started is null then return json_build_object('ok', false, 'reason', 'not_started'); end if;
  if now() - v_started < make_interval(secs => v_min) then
    return json_build_object('ok', false, 'reason', 'too_early');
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

-- remove the trial student's entries
delete from submissions where student_id = '000001';
delete from attempts    where student_id = '000001';
