-- 11: card tests record every exit: card, question, moment and length. Already applied on 23 December 2026.
create table if not exists exit_log(
  test_id text not null references tests(id) on delete cascade, student_id text not null, seq int not null,
  kind text not null, card int, question int, left_at timestamptz not null, seconds int, primary key (test_id, student_id, seq));
alter table exit_log enable row level security;
revoke all on exit_log from anon;
grant select, delete on exit_log to authenticated;
drop policy if exists lecturer_all on exit_log;
create policy lecturer_all on exit_log for all to authenticated using (is_lecturer()) with check (is_lecturer());
create or replace function log_exits(p_test text, p_student text, p_events jsonb) returns json
language plpgsql security definer set search_path = public as $$
declare v_start timestamptz;
begin
  select started_at into v_start from attempts where test_id = p_test and student_id = p_student;
  if v_start is null or jsonb_typeof(p_events) <> 'array' or jsonb_array_length(p_events) > 200 then return json_build_object('ok', false); end if;
  insert into exit_log as x (test_id, student_id, seq, kind, card, question, left_at, seconds)
  select p_test, p_student, e.i::int, left(e.v->>'k', 20), (e.v->>'c')::int, (e.v->>'n')::int,
         v_start + make_interval(secs => least(greatest((e.v->>'at')::numeric, 0), 7200)::float8),
         case when e.v->>'s' is null then null else least((e.v->>'s')::int, 86400) end
    from jsonb_array_elements(p_events) with ordinality e(v, i)
  on conflict (test_id, student_id, seq) do update set seconds = greatest(x.seconds, excluded.seconds);
  return json_build_object('ok', true);
end $$;
revoke all on function log_exits(text,text,jsonb) from public;
grant execute on function log_exits(text,text,jsonb) to anon, authenticated;
