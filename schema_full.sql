-- ============================================================================
-- WAEL MATH ACADEMY — SCHEMA COMPLETE
-- Tables + functions + storage buckets + RLS
-- ----------------------------------------------------------------------------
-- • بدون أي بيانات طلاب/أقسام/أسئلة (الهيكل فاضي عن قصد)
-- • بدون أي مفاتيح (المفاتيح تُدخل في Render / Supabase Dashboard فقط)
-- • شغّله مرة واحدة: Supabase → SQL Editor → Paste → Run
-- • تحذير: الملف بيحذف الجداول/الدوال/الـ views اللي فيها أسماء معينة
--   عشان إعادة التشغيل تنضمن. لو عندك بيانات خد نسخة قبلها.
-- • التسلسل: 1) شغّل الملف  2) حط المفاتيح على Render  3) اختبر تسجيل دخول
-- ============================================================================

begin;

-- ---------------------------------------------------------------- cleanup
drop view if exists public.student_progress cascade;
drop view if exists public.question_stats cascade;

drop table if exists public.lesson_progress cascade;
drop table if exists public.lessons cascade;
drop table if exists public.courses cascade;
drop table if exists public.attempts cascade;
drop table if exists public.sessions cascade;
drop table if exists public.questions cascade;
drop table if exists public.sections cascade;
drop table if exists public.students cascade;

drop type if exists public.answer_type cascade;

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------- students
create table public.students (
    id uuid primary key default gen_random_uuid(),
    full_name text not null,
    email text unique,
    class_name text,
    hashed_password text,
    activated boolean not null default false,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- sections
create table public.sections (
    id uuid primary key default gen_random_uuid(),
    name text not null unique,
    description text,
    created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- questions
create type public.answer_type as enum ('mcq', 'numeric', 'text');

create table public.questions (
    id uuid primary key default gen_random_uuid(),
    section_id uuid references public.sections(id) on delete set null,
    question_text text,
    reveal_image_path text,
    image_path text,
    answer_type public.answer_type not null default 'mcq',
    correct_answer text,
    options jsonb not null default '["A","B","C","D"]'::jsonb,
    allow_text boolean not null default false,
    accepted_numeric_answers jsonb,
    numeric_tolerance numeric not null default 0.01,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- attempts
create table public.attempts (
    id uuid primary key default gen_random_uuid(),
    student_id uuid not null references public.students(id) on delete cascade,
    question_id uuid not null references public.questions(id) on delete cascade,
    submitted_answer text,
    is_correct boolean not null default false,
    is_first_attempt boolean not null default false,
    revealed boolean not null default false,
    created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- sessions
create table public.sessions (
    id uuid primary key default gen_random_uuid(),
    student_id uuid not null references public.students(id) on delete cascade,
    device_id text,
    session_token uuid not null unique default gen_random_uuid(),
    active boolean not null default true,
    created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- courses
create table public.courses (
    id uuid primary key default gen_random_uuid(),
    title text not null,
    description text,
    thumbnail_url text,
    sort_order integer not null default 0,
    is_published boolean not null default true,
    created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- lessons
create table public.lessons (
    id uuid primary key default gen_random_uuid(),
    course_id uuid not null references public.courses(id) on delete cascade,
    title text not null,
    description text,
    video_url text,
    video_path text,
    video_type text not null default 'youtube',
    duration_minutes integer,
    sort_order integer not null default 0,
    is_published boolean not null default true,
    is_free boolean not null default false,
    created_at timestamptz not null default now()
);

-- ---------------------------------------------------------------- lesson progress
create table public.lesson_progress (
    id uuid primary key default gen_random_uuid(),
    student_id uuid not null references public.students(id) on delete cascade,
    lesson_id uuid not null references public.lessons(id) on delete cascade,
    watch_count integer not null default 0,
    blocked boolean not null default false,
    watched boolean not null default false,
    watch_percentage integer not null default 0,
    last_watched_at timestamptz,
    created_at timestamptz not null default now(),
    unique (student_id, lesson_id)
);

-- ---------------------------------------------------------------- indexes
create index if not exists idx_attempts_student on public.attempts (student_id);
create index if not exists idx_attempts_question on public.attempts (question_id);
create index if not exists idx_questions_section on public.questions (section_id);
create index if not exists idx_lessons_course on public.lessons (course_id);
create index if not exists idx_lesson_progress_student on public.lesson_progress (student_id);

-- ---------------------------------------------------------------- views
drop view if exists public.student_progress cascade;
create view public.student_progress as
select
    s.id as student_id,
    s.full_name,
    s.email,
    count(a.id) as total_attempts,
    count(a.id) filter (where a.is_correct) as correct_attempts,
    count(a.id) filter (where not a.is_correct) as wrong_attempts,
    case when count(a.id) = 0 then 0
         else round(100.0 * count(a.id) filter (where a.is_correct) / count(a.id), 2)
    end as percent_correct
from public.students s
left join public.attempts a on a.student_id = s.id
group by s.id, s.full_name, s.email;

drop view if exists public.question_stats cascade;
create view public.question_stats as
select
    q.id as question_id,
    coalesce(q.question_text, '[Image Only]') as question_text,
    q.image_path,
    count(a.id) as total_attempts,
    count(a.id) filter (where a.is_correct) as correct_attempts,
    count(a.id) filter (where not a.is_correct) as wrong_attempts,
    case when count(a.id) = 0 then 0
         else round(100.0 * count(a.id) filter (where a.is_correct) / count(a.id), 2)
    end as percent_correct
from public.questions q
left join public.attempts a on a.question_id = q.id
group by q.id, q.question_text, q.image_path;

-- ---------------------------------------------------------------- functions
-- تسجيل محاولة (نفس وسائط الواجهة: p_student_id, p_question_id,
-- p_submitted_answer, p_revealed) — نفس منطق /attempts/submit
create or replace function public.add_attempt(
    p_student_id uuid,
    p_question_id uuid,
    p_submitted_answer text,
    p_revealed boolean default false
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
    v_correct text;
    v_type public.answer_type;
    v_accepted jsonb;
    v_is_correct boolean := false;
    v_first boolean;
    v_attempt_id uuid;
begin
    select q.correct_answer, q.answer_type, q.accepted_numeric_answers
      into v_correct, v_type, v_accepted
    from public.questions q
    where q.id = p_question_id;

    if not found then
        raise exception 'Question % not found', p_question_id;
    end if;

    if v_type = 'numeric' and v_accepted is not null then
        begin
            select exists (
                select 1
                from jsonb_array_elements_text(v_accepted) AS ans
                where abs(p_submitted_answer::numeric - ans::numeric) < 1e-9
            ) into v_is_correct;
        exception when others then
            v_is_correct := false;
        end;
    elsif v_type = 'mcq' then
        v_is_correct := upper(trim(p_submitted_answer)) = upper(trim(v_correct));
    else
        v_is_correct := lower(trim(p_submitted_answer)) = lower(trim(v_correct));
    end if;

    select not exists (
        select 1 from public.attempts a
        where a.student_id = p_student_id and a.question_id = p_question_id
    ) into v_first;

    insert into public.attempts
        (student_id, question_id, submitted_answer, is_correct, is_first_attempt, revealed)
    values
        (p_student_id, p_question_id, p_submitted_answer, v_is_correct, v_first, p_revealed)
    returning id into v_attempt_id;

    return v_attempt_id;
end;
$$;

-- تقارير (كلها بتقبل تواريخ اختيارية، وبتشتغل من غير وسائط)
create or replace function public.get_student_report(
    start_date_param date default null,
    end_date_param date default null
)
returns table (
    student_id uuid,
    full_name text,
    email text,
    total_attempts bigint,
    correct_attempts bigint,
    correct_percentage numeric
)
language sql
stable
set search_path = public
as $$
    select
        st.id as student_id,
        st.full_name,
        st.email,
        count(a.id) as total_attempts,
        count(a.id) filter (where a.is_correct) as correct_attempts,
        case when count(a.id) > 0
             then round((count(a.id) filter (where a.is_correct) * 100.0) / count(a.id), 2)
             else 0
        end as correct_percentage
    from public.students st
    left join public.attempts a
        on a.student_id = st.id
       and (start_date_param is null or a.created_at >= start_date_param)
       and (end_date_param is null or a.created_at < end_date_param + 1)
    group by st.id, st.full_name, st.email
    order by 6 desc;
$$;

create or replace function public.get_question_report(
    start_date_param date default null,
    end_date_param date default null
)
returns table (
    question_id uuid,
    image_path text,
    total_attempts bigint,
    correct_attempts bigint,
    correct_percentage numeric
)
language sql
stable
set search_path = public
as $$
    select
        q.id as question_id,
        q.image_path,
        count(a.id) as total_attempts,
        count(a.id) filter (where a.is_correct) as correct_attempts,
        case when count(a.id) > 0
             then round((count(a.id) filter (where a.is_correct) * 100.0) / count(a.id), 2)
             else 0
        end as correct_percentage
    from public.questions q
    left join public.attempts a
        on a.question_id = q.id
       and (start_date_param is null or a.created_at >= start_date_param)
       and (end_date_param is null or a.created_at < end_date_param + 1)
    group by q.id, q.image_path
    order by 5 desc;
$$;

create or replace function public.get_section_report(
    start_date_param date default null,
    end_date_param date default null
)
returns table (
    section_id uuid,
    section_name text,
    total_attempts bigint,
    correct_attempts bigint,
    correct_percentage numeric
)
language sql
stable
set search_path = public
as $$
    select
        s.id as section_id,
        s.name as section_name,
        count(a.id) as total_attempts,
        count(a.id) filter (where a.is_correct) as correct_attempts,
        case when count(a.id) > 0
             then round((count(a.id) filter (where a.is_correct) * 100.0) / count(a.id), 2)
             else 0
        end as correct_percentage
    from public.sections s
    left join public.questions q on q.section_id = s.id
    left join public.attempts a
        on a.question_id = q.id
       and (start_date_param is null or a.created_at >= start_date_param)
       and (end_date_param is null or a.created_at < end_date_param + 1)
    group by s.id, s.name
    order by 5 desc;
$$;

create or replace function public.get_global_report(
    start_date_param date default null,
    end_date_param date default null
)
returns table (
    total_students bigint,
    total_questions bigint,
    total_attempts bigint,
    overall_percentage numeric
)
language sql
stable
set search_path = public
as $$
    select
        (select count(*) from public.students) as total_students,
        (select count(*) from public.questions) as total_questions,
        count(a.id) as total_attempts,
        case when count(a.id) > 0
             then round((count(a.id) filter (where a.is_correct) * 100.0) / count(a.id), 2)
             else 0
        end as overall_percentage
    from public.attempts a
    where (start_date_param is null or a.created_at >= start_date_param)
      and (end_date_param is null or a.created_at < end_date_param + 1);
$$;

create or replace function public.get_course_detail_report(p_course_id uuid)
returns table (
    course_id uuid,
    course_title text,
    total_lessons bigint,
    attempts bigint,
    correct_attempts bigint,
    correct_percentage numeric
)
language sql
stable
set search_path = public
as $$
    select
        c.id as course_id,
        c.title as course_title,
        count(l.id) as total_lessons,
        count(a.id) as attempts,
        count(a.id) filter (where a.is_correct) as correct_attempts,
        case when count(a.id) > 0
             then round((count(a.id) filter (where a.is_correct) * 100.0) / count(a.id), 2)
             else 0
        end as correct_percentage
    from public.courses c
    left join public.lessons l on l.course_id = c.id
    left join public.questions q on q.section_id is not null
    left join public.attempts a on a.question_id = q.id
    where c.id = p_course_id
    group by c.id, c.title;
$$;

create or replace function public.get_student_course_progress(p_student_id uuid)
returns table (
    course_id uuid,
    course_title text,
    total_lessons bigint,
    watched_lessons bigint,
    progress_percentage numeric
)
language sql
stable
set search_path = public
as $$
    select
        c.id as course_id,
        c.title as course_title,
        count(l.id) as total_lessons,
        count(lp.lesson_id) filter (where lp.watched) as watched_lessons,
        case when count(l.id) > 0
             then round(100.0 * count(lp.lesson_id) filter (where lp.watched) / count(l.id), 2)
             else 0
        end as progress_percentage
    from public.courses c
    left join public.lessons l on l.course_id = c.id and l.is_published
    left join public.lesson_progress lp
        on lp.lesson_id = l.id and lp.student_id = p_student_id
    group by c.id, c.title;
$$;

create or replace function public.get_video_stats()
returns table (
    total_lessons bigint,
    total_watches bigint,
    average_watch_percentage numeric
)
language sql
stable
set search_path = public
as $$
    select
        (select count(*) from public.lessons where is_published) as total_lessons,
        (select coalesce(sum(watch_count), 0) from public.lesson_progress) as total_watches,
        (select round(avg(watch_percentage), 2) from public.lesson_progress) as average_watch_percentage;
$$;

-- ---------------------------------------------------------------- permissions on functions
-- دوال قديمة مستخدمة في attempts.py / الواجهات القديمة
create or replace function public.get_attempts(p_student_id uuid)
returns table (
    attempt_id uuid,
    question_id uuid,
    submitted_answer text,
    is_correct boolean,
    is_first_attempt boolean,
    revealed boolean,
    created_at timestamptz
)
language sql
stable
set search_path = public
as $$
    select
        a.id as attempt_id,
        a.question_id,
        a.submitted_answer,
        a.is_correct,
        a.is_first_attempt,
        a.revealed,
        a.created_at
    from public.attempts a
    where a.student_id = p_student_id
    order by a.created_at desc;
$$;

create or replace function public.get_my_summary()
returns table (
    total_answered int,
    correct_count int,
    wrong_count int,
    success_rate numeric
)
language sql
stable
set search_path = public
as $$
    select
        count(*)::int as total_answered,
        count(*) filter (where a.is_correct)::int as correct_count,
        count(*) filter (where not a.is_correct)::int as wrong_count,
        case when count(*) = 0 then 0
             else round(100.0 * count(*) filter (where a.is_correct) / count(*), 2)
        end as success_rate
    from public.attempts a
    where a.student_id = auth.uid();
$$;

revoke all on function public.add_attempt(uuid, uuid, text, boolean) from public;
revoke all on function public.get_student_report(date, date) from public;
revoke all on function public.get_question_report(date, date) from public;
revoke all on function public.get_section_report(date, date) from public;
revoke all on function public.get_global_report(date, date) from public;
revoke all on function public.get_course_detail_report(uuid) from public;
revoke all on function public.get_student_course_progress(uuid) from public;
revoke all on function public.get_video_stats() from public;

grant execute on function public.add_attempt(uuid, uuid, text, boolean) to authenticated, service_role;
grant execute on function public.get_student_report(date, date) to authenticated, service_role;
grant execute on function public.get_question_report(date, date) to authenticated, service_role;
grant execute on function public.get_section_report(date, date) to authenticated, service_role;
grant execute on function public.get_global_report(date, date) to authenticated, service_role;
grant execute on function public.get_course_detail_report(uuid) to authenticated, service_role;
grant execute on function public.get_student_course_progress(uuid) to authenticated, service_role;
grant execute on function public.get_video_stats() to authenticated, service_role;
grant execute on function public.get_attempts(uuid) to authenticated, service_role;
grant execute on function public.get_my_summary() to authenticated, service_role;

-- ---------------------------------------------------------------- storage buckets
-- لو التطبيق شغال على R2 (STORAGE_PROVIDER=r2) البوكس دي في Cloudflare مش هنا.
-- دُفعت كـ Supabase Storage لتشغيل وضع supabase (واجهة الإدارة والرفع).
insert into storage.buckets (id, name, public)
values
    ('questions', 'questions', false),
    ('videos', 'videos', false),
    ('sections_images', 'sections_images', true)
on conflict (id) do update set public = excluded.public;

-- ---------------------------------------------------------------- RLS
alter table public.students enable row level security;
alter table public.sections enable row level security;
alter table public.questions enable row level security;
alter table public.attempts enable row level security;
alter table public.sessions enable row level security;
alter table public.courses enable row level security;
alter table public.lessons enable row level security;
alter table public.lesson_progress enable row level security;

alter view public.student_progress set (security_invoker = false);

-- backend (service_role)
create policy "svc_students" on public.students for all to service_role using (true) with check (true);
create policy "svc_sections" on public.sections for all to service_role using (true) with check (true);
create policy "svc_questions" on public.questions for all to service_role using (true) with check (true);
create policy "svc_attempts" on public.attempts for all to service_role using (true) with check (true);
create policy "svc_sessions" on public.sessions for all to service_role using (true) with check (true);
create policy "svc_courses" on public.courses for all to service_role using (true) with check (true);
create policy "svc_lessons" on public.lessons for all to service_role using (true) with check (true);
create policy "svc_lesson_progress" on public.lesson_progress for all to service_role using (true) with check (true);

-- students / teachers via Supabase client (authenticated)
create policy "auth_read_sections" on public.sections for select to authenticated using (true);
create policy "auth_read_questions" on public.questions for select to authenticated using (true);
create policy "auth_read_courses" on public.courses for select to authenticated using (true);
create policy "auth_read_lessons" on public.lessons for select to authenticated using (true);

create policy "auth_own_students" on public.students for select to authenticated using (id = auth.uid());

create policy "auth_own_attempts" on public.attempts for select to authenticated
    using (student_id = auth.uid());
create policy "auth_insert_attempts" on public.attempts for insert to authenticated
    with check (student_id = auth.uid());
create policy "auth_update_attempts" on public.attempts for update to authenticated
    using (student_id = auth.uid()) with check (student_id = auth.uid());

create policy "auth_own_sessions" on public.sessions for all to authenticated
    using (student_id = auth.uid()) with check (student_id = auth.uid());

create policy "auth_own_progress" on public.lesson_progress for all to authenticated
    using (student_id = auth.uid()) with check (student_id = auth.uid());

-- ---------------------------------------------------------------- grants
grant usage on schema public to anon, authenticated;
grant select on public.sections, public.questions, public.courses, public.lessons to authenticated;
grant select, insert, update, delete on public.attempts, public.sessions, public.lesson_progress to authenticated;
grant select on public.students to authenticated;

commit;

-- ============================================================================
-- تحقق سريع بعد التشغيل (اختبرها في نفس الـ SQL Editor):
--   select count(*) from information_schema.tables
--   where table_schema = 'public' and table_name in
--   ('students','sections','questions','attempts','sessions','courses','lessons','lesson_progress');
--   -- تتوقع 8
--
--   select proname from pg_proc where pronamespace = 'public'::regnamespace
--   and proname in ('add_attempt','get_student_report','get_question_report',
--   'get_section_report','get_global_report','get_course_detail_report',
--   'get_student_course_progress','get_video_stats');
--   -- تتوقع 8
--
--   select id, name, public from storage.buckets order by id;
--   -- تتوقع questions, sections_images, videos
-- ============================================================================
