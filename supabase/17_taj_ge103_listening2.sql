-- 17: Listening Test 2 for Taj University GE103 English Language I (Saturday 2 January 2027, 8:00 pm, entry until 8:15 pm)
-- Same recording and questions as Tajoura IT4 Listening Test 2; login with student number (رقم القيد) and full name.
-- Course, students and the answer key were loaded straight into the database; nothing secret is in this file.
insert into courses(id,institution,name) values ('taj-ge103','Taj University','English Language I (GE103)') on conflict (id) do update set institution=excluded.institution, name=excluded.name;
