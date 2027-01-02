-- Student results portal (GE103): marks + marked midterm papers, opened with student number + name
create table if not exists results (
  course_id text not null, student_id text not null,
  parts jsonb not null default '[]'::jsonb, note text, updated_at timestamptz default now(),
  primary key(course_id, student_id));
create table if not exists result_files (
  course_id text not null, student_id text not null, pdf bytea not null,
  updated_at timestamptz default now(), primary key(course_id, student_id));
alter table results enable row level security;
alter table result_files enable row level security;
revoke all on results, result_files from anon, authenticated;

create or replace function ar_norm(s text) returns text language sql immutable as $$
  select regexp_replace(translate(lower(coalesce(s,'')),'أإآٱةىـًٌٍَُِّْ','ااااهي'),'[^a-z0-9\u0621-\u064A]','','g') $$;

-- name check: first word and last word of the official name must both appear in what the student typed
create or replace function get_results(p_course text, p_student text, p_name text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare s record; w text[]; typed text; r record; f bytea;
begin
  select * into s from students where course_id=p_course and student_id=trim(p_student);
  if not found then return jsonb_build_object('ok',false,'reason','number'); end if;
  w := regexp_split_to_array(trim(s.full_name),'\s+');
  typed := ar_norm(p_name);
  if length(typed)<4 or position(ar_norm(w[1]) in typed)=0 or position(ar_norm(w[array_length(w,1)]) in typed)=0 then
    return jsonb_build_object('ok',false,'reason','name'); end if;
  select * into r from results where course_id=p_course and student_id=s.student_id;
  select pdf into f from result_files where course_id=p_course and student_id=s.student_id;
  return jsonb_build_object('ok',true,'name',s.full_name,'id',s.student_id,
    'parts',coalesce(r.parts,'[]'::jsonb),'note',r.note,
    'pdf',case when f is null then null else encode(f,'base64') end);
end $$;
grant execute on function get_results(text,text,text) to anon, authenticated;

-- files were uploaded once with a temporary token-checked helper, dropped afterwards

-- lecturer switch: results_release(course_id, is_open); get_results returns reason 'closed' to students while closed,
-- and skips the name check for a signed-in lecturer (is_lecturer()). See the live function for the full body.
