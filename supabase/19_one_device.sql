-- 19: one device, one student number (tests.one_device = true).
-- The page keeps a random device code in the browser; a second student number from the same browser is refused.
alter table tests add column if not exists one_device boolean not null default false;
alter table attempts add column if not exists device text;
drop function if exists public.start_test(text, text, text);
create or replace function public.start_test(p_test text, p_student text, p_name text default null, p_device text default null)
 returns json language plpgsql security definer set search_path to 'public' as $function$
declare v_course text; v_open boolean; v_name text; v_grp text; v_started timestamptz;
        v_dur int; v_from timestamptz; v_until timestamptz; v_openlist boolean; v_typed text; v_prev text; v_onedev boolean;
begin
  select course_id, is_open, duration_seconds, opens_at, entry_closes_at, open_list, one_device
    into v_course, v_open, v_dur, v_from, v_until, v_openlist, v_onedev from tests where id = p_test;
  if v_course is null then return json_build_object('ok', false, 'reason', 'no_test'); end if;
  if not v_open then return json_build_object('ok', false, 'reason', 'closed'); end if;
  p_student := trim(p_student);
  v_typed := nullif(left(regexp_replace(trim(coalesce(p_name,'')), '\s+', ' ', 'g'), 80), '');
  select full_name, grp into v_name, v_grp from students where student_id = p_student and course_id = v_course;
  if v_name is null then
    if not v_openlist then return json_build_object('ok', false, 'reason', 'not_on_list'); end if;
    if p_student !~ '^[0-9]{5,10}$' then return json_build_object('ok', false, 'reason', 'bad_id'); end if;
    if v_typed is null or length(v_typed) < 5 or v_typed !~ ' ' then return json_build_object('ok', false, 'reason', 'name_required'); end if;
  end if;
  if exists (select 1 from submissions where test_id = p_test and student_id = p_student) then
    return json_build_object('ok', false, 'reason', 'already_submitted'); end if;
  select started_at, typed_name into v_started, v_prev from attempts where test_id = p_test and student_id = p_student;
  if v_openlist and v_typed is not null then
    -- the same person may not enter under a second student number
    if exists (select 1 from attempts a where a.test_id = p_test and a.student_id <> p_student
               and lower(regexp_replace(a.typed_name, '[^[:alpha:]]', '', 'g')) = lower(regexp_replace(v_typed, '[^[:alpha:]]', '', 'g'))) then
      return json_build_object('ok', false, 'reason', 'name_used'); end if;
  end if;
  -- one device, one student number: a device that already entered this test with another number is refused
  if coalesce(v_onedev, false) and nullif(trim(p_device), '') is not null and exists (
       select 1 from attempts a where a.test_id = p_test and a.student_id <> p_student and a.device = trim(p_device)) then
    return json_build_object('ok', false, 'reason', 'device_used'); end if;
  if v_started is null then
    if v_from  is not null and now() < v_from  then return json_build_object('ok', false, 'reason', 'too_early'); end if;
    if v_until is not null and now() > v_until then return json_build_object('ok', false, 'reason', 'too_late');  end if;
    if v_name is null then
      insert into students(student_id, course_id, full_name) values (p_student, v_course, v_typed);
      v_name := v_typed;
    end if;
    insert into attempts(test_id, student_id, typed_name, device) values (p_test, p_student, v_typed, nullif(left(trim(p_device), 64), ''));
    v_started := now();
  elsif now() - v_started > make_interval(secs => v_dur) then
    return json_build_object('ok', false, 'reason', 'already_started');
  else
    -- a rejoin on an open list needs the same name as the first entry
    if v_openlist and v_prev is not null and v_typed is not null
       and lower(regexp_replace(v_prev, '[^[:alpha:]]', '', 'g')) <> lower(regexp_replace(v_typed, '[^[:alpha:]]', '', 'g')) then
      return json_build_object('ok', false, 'reason', 'id_used'); end if;
    update attempts set rejoins = rejoins + 1, typed_name = coalesce(typed_name, v_typed)
     where test_id = p_test and student_id = p_student;
  end if;
  return json_build_object('ok', true, 'name', v_name, 'grp', v_grp, 'elapsed', extract(epoch from now() - v_started));
end $function$;
grant execute on function public.start_test(text, text, text, text) to anon, authenticated;
update tests set one_device = true where id = 'taj-ge103-listening-2';
notify pgrst, 'reload schema';
-- test.html sends p_device (a random code kept in localStorage and a cookie); message for reason device_used.
-- Blocked tries are logged in device_blocks (lecturer only) and shown in red on the admin page.
create table if not exists device_blocks (
  id bigserial primary key, test_id text not null, device text, tried_student text, tried_name text,
  first_student text, first_name text, first_submitted boolean, at timestamptz not null default now());
alter table device_blocks enable row level security;
drop policy if exists lecturer_all on device_blocks;
create policy lecturer_all on device_blocks for all to authenticated using (is_lecturer()) with check (is_lecturer());
grant select, delete on device_blocks to authenticated;
-- (start_test inserts a row into device_blocks just before it returns reason 'device_used'.)
