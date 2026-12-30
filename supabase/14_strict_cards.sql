-- 14: strict card tests (cards.html): exit limit, translation limit, one device, cancellation
-- Safe to run again. No questions and no answers in this file.
alter table tests       add column if not exists max_exits     int;   -- exits allowed; the next one cancels
alter table tests       add column if not exists max_translate int;   -- translation warnings allowed; the next one cancels
alter table submissions add column if not exists cancelled          text;
alter table submissions add column if not exists hard_exits         int;
alter table submissions add column if not exists translate_warnings int;
alter table card_progress add column if not exists device text;

create or replace function strict_log(p_test text, p_student text, p_events jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare v_start timestamptz;
begin
  select started_at into v_start from attempts where test_id = p_test and student_id = p_student;
  if v_start is null or jsonb_typeof(p_events) <> 'array' or jsonb_array_length(p_events) > 200
     or exists (select 1 from submissions where test_id = p_test and student_id = p_student) then return json_build_object('ok', false); end if;
  insert into exit_log as x (test_id, student_id, seq, kind, card, question, left_at, seconds)
  select p_test, p_student, e.i::int, left(e.v->>'k', 20), (e.v->>'c')::int, (e.v->>'n')::int,
         v_start + make_interval(secs => least(greatest((e.v->>'at')::numeric, 0), 7200)::float8),
         case when e.v->>'s' is null then null else least((e.v->>'s')::int, 86400) end
    from jsonb_array_elements(p_events) with ordinality e(v, i)
  on conflict (test_id, student_id, seq) do update
    set seconds = greatest(x.seconds, excluded.seconds),
        kind = case when x.kind = 'left' and excluded.kind = 'glance' then 'glance' else x.kind end;
  return json_build_object('ok', true);
end $$;

-- questions, saved answers and the exits already recorded; a second device takes over and is reported
create or replace function strict_start(p_test text, p_student text, p_dev text)
returns json language plpgsql security definer set search_path = public as $$
declare v_start timestamptz; v_q jsonb; v_pos int; v_a jsonb; v_dev text; v_log jsonb; v_moved boolean := false;
begin
  select started_at into v_start from attempts where test_id = p_test and student_id = p_student;
  if v_start is null then return json_build_object('ok', false, 'reason', 'not_started'); end if;
  if exists (select 1 from submissions where test_id = p_test and student_id = p_student) then
    return json_build_object('ok', false, 'reason', 'already_submitted'); end if;
  select questions into v_q from tests where id = p_test;
  if v_q is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;
  select pos, answers, device into v_pos, v_a, v_dev from card_progress where test_id = p_test and student_id = p_student;
  if v_dev is not null and v_dev <> left(p_dev, 40) then
    v_moved := true;
    insert into exit_log(test_id, student_id, seq, kind, card, question, left_at, seconds)
    select p_test, p_student, coalesce(max(seq), 0) + 1, 'device', coalesce(v_pos, 0) + 1, null, now(), 0
      from exit_log where test_id = p_test and student_id = p_student;
  end if;
  insert into card_progress as c (test_id, student_id, pos, answers, device) values (p_test, p_student, 0, '{}', left(p_dev, 40))
  on conflict (test_id, student_id) do update set device = excluded.device;
  select coalesce(jsonb_agg(jsonb_build_object('k', kind, 'c', card, 'n', question,
           'at', greatest(0, round(extract(epoch from left_at - v_start))), 's', seconds) order by seq), '[]')
    into v_log from exit_log where test_id = p_test and student_id = p_student;
  return json_build_object('ok', true, 'questions', v_q, 'pos', coalesce(v_pos, 0), 'answers', coalesce(v_a, '{}'), 'log', v_log, 'moved', v_moved);
end $$;

create or replace function strict_save(p_test text, p_student text, p_dev text, p_pos int, p_answers jsonb)
returns json language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from card_progress where test_id = p_test and student_id = p_student and device is distinct from left(p_dev, 40)) then
    return json_build_object('ok', false, 'reason', 'other_device'); end if;
  return save_cards(p_test, p_student, p_pos, p_answers);
end $$;

-- the server counts the exits itself and decides whether the test is cancelled
create or replace function strict_submit(p_test text, p_student text, p_dev text, p_answers jsonb, p_log jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare r json; v_out int; v_tr int; v_max int; v_maxt int; v_why text;
begin
  if exists (select 1 from card_progress where test_id = p_test and student_id = p_student and device is distinct from left(p_dev, 40)) then
    return json_build_object('ok', false, 'reason', 'other_device'); end if;
  perform strict_log(p_test, p_student, p_log);
  r := submit_cards(p_test, p_student, p_answers);
  if not coalesce((r->>'ok')::boolean, false) then return r; end if;
  select max_exits, max_translate into v_max, v_maxt from tests where id = p_test;
  select count(*) filter (where kind = 'left'), count(*) filter (where kind = 'translate') into v_out, v_tr
    from exit_log where test_id = p_test and student_id = p_student;
  v_why := case when v_tr > v_maxt then 'Used page translation ' || v_tr || ' times'
                when v_out > v_max then 'Left the test page ' || v_out || ' times' end;
  update submissions set hard_exits = v_out, translate_warnings = nullif(v_tr, 0), cancelled = v_why,
         mark = case when v_why is null then mark else 0 end
   where test_id = p_test and student_id = p_student;
  if v_why is not null then return json_build_object('ok', true, 'cancelled', v_why); end if;
  return r;
end $$;

revoke all on function strict_log(text, text, jsonb), strict_start(text, text, text), strict_save(text, text, text, int, jsonb), strict_submit(text, text, text, jsonb, jsonb) from public;
grant execute on function strict_log(text, text, jsonb), strict_start(text, text, text), strict_save(text, text, text, int, jsonb), strict_submit(text, text, text, jsonb, jsonb) to anon, authenticated;
