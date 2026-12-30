-- 15: Listening Test 2 for Tajoura Technical Institute IT3 and IT4 (Thursday 31 December 2026, 8:00 pm, entry until 8:15 pm)
-- The two midterm recordings are swapped: IT3 takes the IT4 midterm listening, IT4 takes the IT3 one.
-- Run once in Supabase -> SQL Editor. Safe to run again.

insert into courses(id,institution,name) values ('taj-it3','Tajoura Technical Institute','English for IT 3 (GH231)'),('taj-it4','Tajoura Technical Institute','English for IT 4 (GH241)') on conflict (id) do update set institution=excluded.institution, name=excluded.name;
-- Students, codes and answer keys were loaded straight into the database; nothing secret is in this file.
