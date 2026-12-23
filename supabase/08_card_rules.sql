-- 08: rules for the card test. New objects only: start_test and submit_test are not touched.
create table if not exists card_progress(
  test_id text not null references tests(id) on delete cascade,
  student_id text not null, pos int not null default 0, answers jsonb not null default '{}',
  updated_at timestamptz not null default now(), primary key (test_id, student_id));
alter table card_progress enable row level security;
revoke all on card_progress from anon;
drop policy if exists lecturer_all on card_progress;
create policy lecturer_all on card_progress for all to authenticated using (is_lecturer()) with check (is_lecturer());

create or replace function get_questions(p_test text, p_student text) returns json
language plpgsql security definer set search_path = public as $$
declare v_q jsonb; v_pos int; v_a jsonb;
begin
  if not exists (select 1 from attempts where test_id = p_test and student_id = p_student) then
    return json_build_object('ok', false, 'reason', 'not_started'); end if;
  select questions into v_q from tests where id = p_test;
  if v_q is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;
  select pos, answers into v_pos, v_a from card_progress where test_id = p_test and student_id = p_student;
  return json_build_object('ok', true, 'questions', v_q, 'pos', coalesce(v_pos, 0), 'answers', coalesce(v_a, '{}'));
end $$;

-- closed cards are locked: an answer already saved is never replaced
create or replace function save_cards(p_test text, p_student text, p_pos int, p_answers jsonb) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from attempts where test_id = p_test and student_id = p_student)
     or exists (select 1 from submissions where test_id = p_test and student_id = p_student)
     or p_pos not between 0 and 100 or jsonb_typeof(p_answers) <> 'object' or length(p_answers::text) > 5000 then
    return json_build_object('ok', false); end if;
  insert into card_progress as c (test_id, student_id, pos, answers) values (p_test, p_student, p_pos, p_answers)
  on conflict (test_id, student_id) do update
    set pos = greatest(c.pos, excluded.pos), answers = excluded.answers || c.answers, updated_at = now();
  return json_build_object('ok', true);
end $$;

create or replace function submit_cards(p_test text, p_student text, p_answers jsonb) returns json
language plpgsql security definer set search_path = public as $$
declare v_a jsonb;
begin
  select answers into v_a from card_progress where test_id = p_test and student_id = p_student;
  return submit_test(p_test, p_student, p_answers || coalesce(v_a, '{}'));
end $$;

-- the lecturer can rehearse as often as she likes; works on rehearsal copies only
create or replace function reset_preview(p_test text) returns json
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from tests where id = p_test and course_id = 'arf-el246-preview') then return json_build_object('ok', false); end if;
  delete from submissions where test_id = p_test; delete from attempts where test_id = p_test; delete from card_progress where test_id = p_test;
  return json_build_object('ok', true);
end $$;
revoke all on function get_questions(text,text), save_cards(text,text,int,jsonb), submit_cards(text,text,jsonb), reset_preview(text) from public;
grant execute on function get_questions(text,text), save_cards(text,text,int,jsonb), submit_cards(text,text,jsonb), reset_preview(text) to anon, authenticated;
