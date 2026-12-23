-- 09: accept small spelling mistakes in typed answers
-- Dr. Mona's instruction: this is a READING test, not a spelling test.
-- Run once in Supabase -> SQL Editor -> Run. Safe to run again.

-- Edit distance, written here so no extension is needed.
create or replace function lev(a text, b text) returns int
language plpgsql immutable as $$
declare la int := length(a); lb int := length(b);
        prev int[]; prev2 int[]; cur int[]; i int; j int; cost int;
begin
  if a = b then return 0; end if;
  if la = 0 then return lb; end if;
  if lb = 0 then return la; end if;
  if abs(la - lb) > 3 then return 99; end if;   -- far apart, no need to measure

  prev := array(select generate_series(0, lb));
  prev2 := prev;
  for i in 1..la loop
    cur := array_fill(0, array[lb + 1]);
    cur[1] := i;
    for j in 1..lb loop
      cost := case when substr(a, i, 1) = substr(b, j, 1) then 0 else 1 end;
      cur[j+1] := least(cur[j] + 1, prev[j+1] + 1, prev[j] + cost);
      -- two neighbouring letters typed the wrong way round counts as one slip
      if i > 1 and j > 1
         and substr(a, i, 1)   = substr(b, j-1, 1)
         and substr(a, i-1, 1) = substr(b, j, 1) then
        cur[j+1] := least(cur[j+1], prev2[j-1] + 1);
      end if;
    end loop;
    prev2 := prev;
    prev := cur;
  end loop;
  return prev[lb+1];
end $$;

-- Is the student's answer close enough to this accepted answer?
-- Rules, deliberately cautious:
--   * anything containing a digit must match exactly  (5000 must not accept 6000)
--   * 1-4 letters  : exact            (land / band / hand are different words)
--   * 5-7 letters  : one mistake
--   * 8+ letters   : two mistakes
create or replace function close_enough(given text, accepted text) returns boolean
language plpgsql immutable as $$
declare g text := norm_tight(given); a text := norm_tight(accepted); n int; d int;
begin
  if g = '' or a = '' then return false; end if;
  if g = a then return true; end if;
  if g ~ '[0-9]' or a ~ '[0-9]' then return false; end if;
  n := length(a);
  if n <= 4 then return false; end if;
  -- a real slip barely changes the length; "medical" is not a typo of "medicinal"
  if abs(length(g) - n) > 1 then return false; end if;
  d := lev(g, a);
  if n <= 7 then return d <= 1; end if;
  return d <= 2;
end $$;

-- Marking now uses it for typed answers given as a list.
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
  if v_min > 0 and now() - v_started < make_interval(secs => v_min) then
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
                            away_count, away_seconds, elapsed_seconds)
    values (p_test, p_student, v_name, v_grp, p_answers - '_meta', right_n, total_n, v_mark,
            nullif(m ->> 'away','')::int, nullif(m ->> 'awaySec','')::int,
            greatest(0, extract(epoch from now() - v_started)::int));
  exception when unique_violation then
    return json_build_object('ok', false, 'reason', 'already_submitted');
  end;

  return json_build_object('ok', true, 'mark', v_mark, 'correct', right_n, 'total', total_n);
end $$;

revoke all on function submit_test(text, text, jsonb) from public;
grant execute on function submit_test(text, text, jsonb) to anon, authenticated;
