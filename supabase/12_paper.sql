-- 12: written papers online (midterm make-up). New functions only; no other test is touched.
-- A question on which the student left the page is cancelled on the server and cannot be restored.
create or replace function save_paper(p_test text, p_student text, p_answers jsonb, p_cancelled jsonb, p_left int, p_away int) returns json
language plpgsql security definer set search_path = public as $$
declare v_start timestamptz; v_dur int; v_old jsonb; v_c jsonb;
begin
  select a.started_at, t.duration_seconds into v_start, v_dur from attempts a join tests t on t.id = a.test_id where a.test_id = p_test and a.student_id = p_student;
  if v_start is null or now() > v_start + make_interval(secs => v_dur + 120)
     or exists (select 1 from submissions where test_id = p_test and student_id = p_student)
     or jsonb_typeof(p_answers) <> 'object' or jsonb_typeof(p_cancelled) <> 'array' or length(p_answers::text) > 20000 or length(p_cancelled::text) > 2000 then
    return json_build_object('ok', false); end if;
  select answers into v_old from card_progress where test_id = p_test and student_id = p_student;
  select coalesce(jsonb_agg(distinct x), '[]') into v_c from jsonb_array_elements_text(coalesce(v_old->'_cancelled', '[]') || p_cancelled) x;
  v_old := (p_answers - '_cancelled' - '_left' - '_away') || jsonb_build_object('_cancelled', v_c,
     '_left', greatest(coalesce((v_old->>'_left')::int, 0), p_left), '_away', greatest(coalesce((v_old->>'_away')::int, 0), p_away));
  insert into card_progress(test_id, student_id, pos, answers) values (p_test, p_student, 0, v_old)
  on conflict (test_id, student_id) do update set answers = excluded.answers, updated_at = now();
  return json_build_object('ok', true);
end $$;

create or replace function submit_paper(p_test text, p_student text, p_answers jsonb, p_cancelled jsonb, p_left int, p_away int) returns json
language plpgsql security definer set search_path = public as $$
declare v_key jsonb; v_course text; v_name text; v_grp text; v_start timestamptz; v_s jsonb; v_c text[]; k text; item jsonb; g text; r jsonb;
        pt numeric; got numeric := 0; ok_n int := 0; n int := 0; v_pts jsonb := '{}';
begin
  select answer_key, course_id into v_key, v_course from tests where id = p_test;
  if v_key is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;
  select full_name, grp into v_name, v_grp from students where student_id = p_student and course_id = v_course;
  if v_name is null then return json_build_object('ok', false, 'reason', 'not_on_list'); end if;
  if exists (select 1 from submissions where test_id = p_test and student_id = p_student) then return json_build_object('ok', false, 'reason', 'already_submitted'); end if;
  select started_at into v_start from attempts where test_id = p_test and student_id = p_student;
  if v_start is null then return json_build_object('ok', false, 'reason', 'not_started'); end if;
  -- after the time limit only what was saved in time is marked
  perform save_paper(p_test, p_student, p_answers, p_cancelled, p_left, p_away);
  select answers into v_s from card_progress where test_id = p_test and student_id = p_student;
  v_s := coalesce(v_s, '{}');
  select coalesce(array_agg(x), '{}') into v_c from jsonb_array_elements_text(coalesce(v_s->'_cancelled', '[]')) x;
  for k, item in select * from jsonb_each(v_key->'items') loop
    n := n + 1; pt := 0; g := regexp_replace(lower(coalesce(v_s->>k, '')), '[^a-z]', '', 'g');
    if g <> '' and not (k = any(v_c)) then
      for r in select * from jsonb_array_elements(item->'a') loop
        if g in (regexp_replace(lower(r->>0), '[^a-z]', '', 'g'), regexp_replace(lower(concat(item->>'b', r->>0, item->>'c')), '[^a-z]', '', 'g')) then pt := greatest(pt, (r->>1)::numeric); end if;
      end loop;
    end if;
    if pt >= (item->>'w')::numeric then ok_n := ok_n + 1; end if;
    got := got + pt; v_pts := v_pts || jsonb_build_object(k, pt);
  end loop;
  insert into submissions(test_id, student_id, full_name, grp, answers, correct, total, mark, away_count, away_seconds, elapsed_seconds, events, zeroed, writing)
  values (p_test, p_student, v_name, v_grp, v_s - '_cancelled' - '_left' - '_away', ok_n, n, got, (v_s->>'_left')::int, (v_s->>'_away')::int,
          extract(epoch from now() - v_start)::int, jsonb_build_object('points', v_pts, 'auto', got), v_c, v_s->>'W');
  return json_build_object('ok', true);
exception when unique_violation then return json_build_object('ok', false, 'reason', 'already_submitted');
end $$;
revoke all on function save_paper(text,text,jsonb,jsonb,int,int), submit_paper(text,text,jsonb,jsonb,int,int) from public;
grant execute on function save_paper(text,text,jsonb,jsonb,int,int), submit_paper(text,text,jsonb,jsonb,int,int) to anon, authenticated;
