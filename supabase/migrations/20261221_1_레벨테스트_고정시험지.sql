-- 레벨 테스트 (2026-12-21) — 고정 시험지 (신일고1 · 예비고1 단어)
--  · 정해진 반(target_class, 성적 사이트 반 이름) 학생은 적응형 단어 테스트 대신 고정 시험지를 본다.
--    모든 학생이 같은 문제 · 같은 순서 · 같은 보기. 문제마다 맞음/틀림은 보이지 않는다. 결과는 점수(맞힌 수).
--  · 문항은 표 lt_form_items 에 따로 넣는다(단어 목록은 공개 저장소에 두지 않는다).
--  · 관리 화면 [📄 고정 시험지]에서 대상 반을 바꾸고 문항을 본다.
-- Supabase SQL Editor 에서 이 파일 전체를 한 번 실행한다. 여러 번 실행해도 된다.
-- 20261220_2_레벨테스트_결과공개.sql 다음에 실행한다.

alter table public.lt_settings add column if not exists fixed boolean not null default false;   -- 고정 시험지 영역
alter table public.lt_settings add column if not exists target_class text;                      -- 그 시험지를 보는 반 (성적 사이트 반 이름)
alter table public.lt_settings add column if not exists replaces text;                          -- 그 반 학생에게 숨길 영역 (word)
alter table public.lt_settings add column if not exists label text;                             -- 화면 이름

create table if not exists public.lt_form_items (
  section text not null references public.lt_settings(section) on delete cascade,
  seq     smallint not null,                  -- 문제 순서 (1부터)
  word    text not null,                      -- 단어 · 숙어
  level   smallint not null check (level between 1 and 6),   -- 난이도(보카시퀀스 단계로 추정) — 학생에게 보이지 않는다
  kind    text,                               -- 단어 / 숙어
  opts    text[] not null,                    -- 보기 (순서 그대로)
  ok_idx  smallint not null,                  -- 정답 위치 (0부터)
  src     text,                               -- 출처 (워드마스터 DAY 등, 선생님만)
  primary key (section, seq)
);
alter table public.lt_form_items enable row level security;
revoke all on public.lt_form_items from anon, authenticated;

-- 예비고1 단어 시험지 영역 (처음 한 번만 만든다 — 허락 · 결과 공개는 다른 영역과 같게)
insert into public.lt_settings(section, total, minutes, up_n, down_n, start_level, window_n, n_choices,
                               need_ok, show_result, fixed, target_class, replaces, label)
select 'pre1', 100, 15, 10, 10, 1, 100, 8, coalesce(bool_or(t.need_ok), true), coalesce(bool_and(t.show_result), true),
       true, '신일고1', 'word', '예비고1 단어'
  from public.lt_settings t where t.section in ('word', 'reading')
on conflict (section) do nothing;

create or replace function private.lt_view(p_key text, p_section text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  st public.lt_settings%rowtype;
  s  public.lt_sessions%rowtype;
  a  public.lt_answers%rowtype;
begin
  select * into st from public.lt_settings where section = p_section;
  if not found then return jsonb_build_object('status', 'closed', 'section', p_section); end if;
  select * into s from public.lt_sessions
   where student_key = p_key and section = p_section and not archived
   order by started_at desc limit 1;
  if not found then
    if (p_section = 'word' and not exists (select 1 from public.lt_words))
       or (p_section = 'reading' and not exists (select 1 from public.lt_reading))
       or (st.fixed and not exists (select 1 from public.lt_form_items f where f.section = p_section)) then
      return jsonb_build_object('status', 'nowords', 'section', p_section);
    end if;
    -- 허락이 필요하면: locked(요청 전) · waiting(요청함, 허락 전) / 허락받았으면 none(시작 가능)
    return jsonb_build_object('status',
      case when not st.need_ok then 'none'
           when exists (select 1 from public.lt_permits p where p.student_key = p_key
                          and p.approved_at > now() - interval '12 hours') then 'none'
           when exists (select 1 from public.lt_permits p where p.student_key = p_key
                          and p.requested_at > now() - interval '12 hours') then 'waiting'
           else 'locked' end,
      'section', p_section, 'total', case when st.fixed then least(st.total, (select count(*)::integer from public.lt_form_items f where f.section = p_section)) else st.total end,
      'minutes', st.minutes, 'n_choices', st.n_choices, 'fixed', st.fixed, 'label', st.label,
      'show_result', st.show_result);
  end if;
  if s.finished_at is not null then
    -- 결과 공개가 켜져 있으면 최종 단계 · 맞힌 수 · 단계별 정답률 · 걸린 시간을 함께 (문항별 정답은 보내지 않는다)
    return jsonb_build_object('status', 'done', 'section', p_section, 'n_done', s.n_done, 'total', s.total,
                              'finished_at', s.finished_at,
      'result', case when st.show_result and s.result is not null then jsonb_build_object(
                  'final_level', s.result->'final_level', 'avg_last', s.result->'avg_last',
                  'n_ok', s.n_ok, 'n_done', s.n_done, 'total', s.total,
                  'seconds', s.result->'seconds', 'timed_out', s.result->'timed_out',
                  'per_level', s.result->'per_level', 'fixed', coalesce(s.result->'fixed', 'false'::jsonb)) end);
  end if;
  select * into a from public.lt_answers where session_id = s.id and picked is null
   order by seq desc limit 1;
  -- 독해는 발문 · 주어진 글 · 지문을 같이 보낸다 (출처 · 유형 · 단계는 학생에게 보내지 않는다)
  -- 단어는 그 문제의 단계(1~6)를 보낸다 — 단어 옆에 '고1 상' 처럼 보인다
  return jsonb_build_object('status', 'active', 'section', p_section, 'sid', s.id, 'total', s.total, 'n_done', s.n_done,
    'remain', greatest(0, floor(extract(epoch from s.deadline - now())))::integer,
    'q', case when a.seq is null then null
              else jsonb_build_object('seq', a.seq, 'opts', to_jsonb(a.opts),
                     'word', case when a.item is null then a.word end,
                     'level', case when a.item is null and p_section = 'word' then a.level end,   -- 고정 시험지는 난이도를 보이지 않는다
                     'item', case when a.item is null then null
                                  else a.item - 'source' - 'qtype' - 'level' end) end);
end $$;

create or replace function private.lt_push_q(p_sid uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  s public.lt_sessions%rowtype;
  q jsonb;
begin
  select * into s from public.lt_sessions where id = p_sid;
  if exists (select 1 from public.lt_settings t where t.section = s.section and t.fixed) then
    insert into public.lt_answers(session_id, seq, word_id, word, level, opts, ok_idx, item)
    select p_sid, s.n_done + 1, f.seq, f.word, f.level, f.opts, f.ok_idx, null
      from public.lt_form_items f where f.section = s.section and f.seq = s.n_done + 1;
    return found;
  end if;
  q := case when s.section = 'reading' then private.lt_make_rq(s.level, p_sid)
            else private.lt_make_q(s.level, s.n_choices, p_sid) end;
  if q is null then return false; end if;
  insert into public.lt_answers(session_id, seq, word_id, word, level, opts, ok_idx, item)
  values (p_sid, s.n_done + 1, (q->>'word_id')::integer, q->>'word', s.level,
          array(select jsonb_array_elements_text(q->'opts')), (q->>'ok')::smallint, q->'item');
  return true;
end $$;

create or replace function private.lt_close(p_sid uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  s   public.lt_sessions%rowtype;
  v_avg numeric;
  v_res jsonb;
begin
  select * into s from public.lt_sessions where id = p_sid for update;
  if not found or s.finished_at is not null then return; end if;
  delete from public.lt_answers where session_id = p_sid and picked is null;   -- 못 푼 마지막 문제
  select avg(level) into v_avg from (
    select level from public.lt_answers where session_id = p_sid order by seq desc limit s.window_n) x;
  v_res := jsonb_build_object(
    'n_done', s.n_done, 'n_ok', s.n_ok, 'total', s.total,
    'avg_last', round(v_avg, 2),
    'final_level', round(v_avg)::integer,
    'max_level', (select max(level) from public.lt_answers where session_id = p_sid),
    'end_level', s.level,
    'seconds', greatest(0, floor(extract(epoch from least(now(), s.deadline) - s.started_at)))::integer,
    -- 화면 시계가 0 이 되어 부른 마감은 서버 시각보다 조금 이를 수 있다
    'timed_out', now() >= s.deadline - interval '3 seconds' and s.n_done < s.total,
    'per_level', coalesce((select jsonb_agg(jsonb_build_object('level', level, 'n', n, 'ok', ok) order by level)
                             from (select level, count(*) n, count(*) filter (where correct) ok
                                     from public.lt_answers where session_id = p_sid group by level) g), '[]'),
    'window_n', s.window_n);
  if exists (select 1 from public.lt_settings t where t.section = s.section and t.fixed) then
    v_res := v_res || jsonb_build_object('fixed', true, 'score', s.n_ok, 'final_level', null, 'avg_last', null);
  end if;
  update public.lt_sessions set finished_at = now(), result = v_res where id = p_sid;
end $$;

create or replace function public.lt_start(p_key text, p_section text default 'word') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_name text;
  st  public.lt_settings%rowtype;
  v   jsonb;
  v_sid uuid;
begin
  select s.name into v_name from private.student_keys s where s.student_key = p_key;
  if not found then return null; end if;
  perform pg_advisory_xact_lock(hashtext('lt:' || p_key));   -- 두 번 눌러도 응시는 하나만
  perform private.lt_close_due();
  v := private.lt_view(p_key, p_section);
  if v->>'status' <> 'none' then return v; end if;
  select * into st from public.lt_settings where section = p_section;
  insert into public.lt_sessions(student_key, name, section, deadline, total, up_n, down_n,
                                 window_n, n_choices, level)
  values (p_key, v_name, p_section, now() + make_interval(mins => st.minutes),
          case when st.fixed then least(st.total, (select count(*)::integer from public.lt_form_items f where f.section = p_section)) else st.total end, st.up_n,
          st.down_n, st.window_n, st.n_choices, st.start_level)
  returning id into v_sid;
  perform private.lt_push_q(v_sid);
  return private.lt_view(p_key, p_section);
end $$;

drop function if exists public.lt_home(text);
create or replace function public.lt_home(p_key text, p_class text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_need boolean;
begin
  if not exists (select 1 from private.student_keys s where s.student_key = p_key) then return null; end if;
  perform private.lt_close_due();
  select bool_or(t.need_ok) into v_need from public.lt_settings t;
  return jsonb_build_object(
    'permit', case when not coalesce(v_need, true) then 'none'
                   when exists (select 1 from public.lt_permits p where p.student_key = p_key
                                  and p.approved_at > now() - interval '12 hours') then 'none'
                   when exists (select 1 from public.lt_permits p where p.student_key = p_key
                                  and p.requested_at > now() - interval '12 hours') then 'waiting'
                   else 'locked' end,
    -- 고정 시험지(fixed)는 대상 반(target_class) 학생에게만, 그 학생에게는 바꾸는 영역(replaces, 보통 단어)을 숨긴다.
    -- 이미 그 시험지를 본 학생은 반이 바뀌어도 기록이 보이게 둔다.
    'sections', coalesce((select jsonb_agg(private.lt_view(p_key, t.section)
                                           order by case coalesce(t.replaces, t.section) when 'word' then 1 when 'reading' then 2 else 3 end)
                            from public.lt_settings t
                           where (not t.fixed and not exists (select 1 from public.lt_settings f
                                                               where f.fixed and f.replaces = t.section
                                                                 and f.target_class is not null and f.target_class = btrim(p_class)))
                              or (t.fixed and t.target_class is not null and t.target_class = btrim(p_class))
                              or (t.fixed and exists (select 1 from public.lt_sessions x where x.student_key = p_key
                                                        and x.section = t.section and not x.archived))), '[]'));
end $$;

drop function if exists public.lt_request(text);
create or replace function public.lt_request(p_key text, p_class text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  select s.name into v_name from private.student_keys s where s.student_key = p_key;
  if not found then return null; end if;
  insert into public.lt_permits(student_key, name, requested_at)
  values (p_key, v_name, now())
  on conflict (student_key) do update set name = excluded.name, requested_at = now();
  return public.lt_home(p_key, p_class);
end $$;

-- 관리자: 고정 시험지 보기 (문항 · 대상 반)
create or replace function public.admin_lt_form(p_token text, p_section text default 'pre1') returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  return jsonb_build_object(
    'settings', (select to_jsonb(t) from public.lt_settings t where t.section = p_section),
    'items', coalesce((select jsonb_agg(jsonb_build_object('seq', f.seq, 'word', f.word, 'level', f.level, 'kind', f.kind,
                                                             'opts', to_jsonb(f.opts), 'ok', f.ok_idx, 'src', f.src) order by f.seq)
                         from public.lt_form_items f where f.section = p_section), '[]'));
end $$;

-- 관리자: 대상 반 바꾸기 (빈칸이면 아무도 안 봄)
create or replace function public.admin_lt_form_target(p_token text, p_section text, p_class text) returns text
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  update public.lt_settings set target_class = nullif(btrim(coalesce(p_class, '')), ''), updated_at = now()
   where section = p_section and fixed;
  if not found then raise exception '없는 고정 시험지입니다: %', p_section; end if;
  return (select target_class from public.lt_settings where section = p_section);
end $$;

-- ---------- 권한 ----------
revoke all on function private.lt_view(text, text), private.lt_push_q(uuid), private.lt_close(uuid)
  from public, anon, authenticated;
revoke all on function public.lt_home(text, text), public.lt_request(text, text), public.lt_start(text, text),
  public.admin_lt_form(text, text), public.admin_lt_form_target(text, text, text) from public;
grant execute on function public.lt_home(text, text), public.lt_request(text, text), public.lt_start(text, text),
  public.admin_lt_form(text, text), public.admin_lt_form_target(text, text, text) to anon, authenticated;

-- 확인: 예비고1 영역이 보이고, anon 이 문항 표를 읽을 수 없으면(false) 성공
select section as "영역", label as "이름", fixed as "고정", target_class as "대상 반", total as "문항", minutes as "분"
  from public.lt_settings order by 1;
select has_table_privilege('anon', 'public.lt_form_items', 'select') as "anon 이 문항 표를 읽을 수 있나";
