-- 20: log every refused start (wrong number, too early/late, device used, …) in start_fails (lecturer only).
-- start_test is now a thin wrapper around start_test_core (the old function, renamed).
create table if not exists start_fails (id bigserial primary key, test_id text, student_id text, typed_name text, device text, reason text, at timestamptz default now());
alter table start_fails enable row level security;
drop policy if exists lecturer_all on start_fails;
create policy lecturer_all on start_fails for all to authenticated using (is_lecturer()) with check (is_lecturer());
alter function public.start_test(text,text,text,text) rename to start_test_core;
revoke execute on function public.start_test_core(text,text,text,text) from anon, authenticated, public;
create function public.start_test(p_test text, p_student text, p_name text default null, p_device text default null)
 returns json language plpgsql security definer set search_path to 'public' as $f$
declare r json;
begin
  r := start_test_core(p_test, p_student, p_name, p_device);
  if coalesce((r->>'ok')::boolean, false) = false then
    insert into start_fails(test_id, student_id, typed_name, device, reason)
    values (p_test, left(p_student, 40), left(p_name, 80), left(p_device, 64), r->>'reason');
  end if;
  return r;
end $f$;
grant execute on function public.start_test(text,text,text,text) to anon, authenticated;
