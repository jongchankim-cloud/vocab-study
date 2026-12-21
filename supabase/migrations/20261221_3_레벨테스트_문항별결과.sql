-- 레벨 테스트 (2026-12-21) — 학생이 문항별 결과 보기
--  · 끝난 영역은 마침 화면에서 [문항별로 보기]: 문제마다 내 답 · 정답 · 맞음/틀림 (독해는 발문 · 지문 · 보기까지).
--  · 영역마다 관리 화면 ⚙️ 설정 '학생에게 문항별 결과 보여 주기'(show_review)로 켜고 끈다. 처음 값: 독해만 켬.
--  · 출처 · 유형은 학생에게 보내지 않는다.
-- Supabase SQL Editor 에서 이 파일 전체를 한 번 실행한다. 여러 번 실행해도 된다 (선생님이 바꾼 값은 그대로 둔다).
-- 20261221_2_레벨테스트_맞음표시.sql 다음에 실행한다.

alter table public.lt_settings add column if not exists show_review boolean;
update public.lt_settings set show_review = (section = 'reading') where show_review is null;   -- 처음 한 번만 채운다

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
      'show_mark', coalesce(st.show_mark, p_section <> 'reading'),
      'show_review', coalesce(st.show_review, false),
      'show_result', st.show_result);
  end if;
  if s.finished_at is not null then
    -- 결과 공개가 켜져 있으면 최종 단계 · 맞힌 수 · 단계별 정답률 · 걸린 시간을 함께 (문항별 정답은 보내지 않는다)
    return jsonb_build_object('status', 'done', 'section', p_section, 'n_done', s.n_done, 'total', s.total,
                              'finished_at', s.finished_at,
      'review', coalesce(st.show_review, false),   -- 문항별 결과를 볼 수 있나 (lt_review)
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

-- 학생: 끝난 응시의 문항별 결과 (그 영역에서 가장 최근 · 보관 안 한 응시). 설정이 꺼져 있으면 null
create or replace function public.lt_review(p_key text, p_section text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  st public.lt_settings%rowtype;
  s  public.lt_sessions%rowtype;
begin
  if not exists (select 1 from private.student_keys k where k.student_key = p_key) then return null; end if;
  select * into st from public.lt_settings where section = p_section;
  if not found or not coalesce(st.show_review, false) then return null; end if;
  select * into s from public.lt_sessions
   where student_key = p_key and section = p_section and not archived and finished_at is not null
   order by started_at desc limit 1;
  if not found then return null; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'seq', a.seq, 'picked', a.picked, 'ok', a.ok_idx, 'correct', a.correct, 'opts', to_jsonb(a.opts),
      'word', case when a.item is null then a.word end,
      'item', case when a.item is null then null else a.item - 'source' - 'qtype' - 'level' end) order by a.seq)
    from public.lt_answers a where a.session_id = s.id and a.picked is not null), '[]');
end $$;

-- 관리자: 영역마다 문항별 결과 보여 주기 켜기 · 끄기
create or replace function public.admin_lt_show_review(p_token text, p_section text, p_on boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  update public.lt_settings set show_review = coalesce(p_on, false), updated_at = now() where section = p_section;
  if not found then raise exception '없는 영역입니다: %', p_section; end if;
  return coalesce(p_on, false);
end $$;

revoke all on function private.lt_view(text, text) from public, anon, authenticated;
revoke all on function public.lt_review(text, text), public.admin_lt_show_review(text, text, boolean) from public;
grant execute on function public.lt_review(text, text), public.admin_lt_show_review(text, text, boolean) to anon, authenticated;

-- 확인: 독해만 true 면 성공 (나머지는 false)
select section as "영역", coalesce(label, section) as "이름", show_review as "학생에게 문항별 결과 보여 주기" from public.lt_settings order by 1;
