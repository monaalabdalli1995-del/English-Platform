-- 07: questions kept in the database, not in the public repository.
-- A student receives them only after start_test has accepted her or him.
-- Adds one column and one function. Nothing that already exists is changed.
alter table tests add column if not exists questions jsonb;

create or replace function get_questions(p_test text, p_student text)
returns json
language plpgsql security definer set search_path = public as $$
declare v_q jsonb;
begin
  if not exists (select 1 from attempts where test_id = p_test and student_id = p_student) then
    return json_build_object('ok', false, 'reason', 'not_started');
  end if;
  select questions into v_q from tests where id = p_test;
  if v_q is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;
  return json_build_object('ok', true, 'questions', v_q);
end $$;

revoke all on function get_questions(text, text) from public;
grant execute on function get_questions(text, text) to anon, authenticated;
