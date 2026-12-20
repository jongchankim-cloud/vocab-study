-- 레벨 테스트 (2026-12-20) — 학생에게 결과 보여 주기
--  · 끝난 영역은 학생 화면(마침 화면 · 레벨 테스트 첫 화면)에 최종 단계 · 맞힌 수 · 단계별 정답률 · 걸린 시간을 보여 준다.
--    문항별 정답은 보내지 않는다 (재시험 때 같은 문제 은행을 쓰므로).
--  · 관리 화면 ⚙️ 설정의 '학생에게 결과 보여 주기'(단어 · 독해 공통, 기본 켜짐)로 끄고 켠다.
-- Supabase SQL Editor 에서 이 파일 전체를 한 번 실행한다. 여러 번 실행해도 된다.
-- 20261220_1_레벨테스트_오답보기_채점표시.sql 다음에 실행한다.

alter table public.lt_settings add column if not exists show_result boolean not null default true;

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
       or (p_section = 'reading' and not exists (select 1 from public.lt_reading)) then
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
      'section', p_section, 'total', st.total, 'minutes', st.minutes, 'n_choices', st.n_choices,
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
                  'per_level', s.result->'per_level') end);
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
                     'level', case when a.item is null then a.level end,
                     'item', case when a.item is null then null
                                  else a.item - 'source' - 'qtype' - 'level' end) end);
end $$;

-- 결과 공개 켜기 · 끄기 (모든 영역 공통)
create or replace function public.admin_lt_show_result(p_token text, p_on boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  update public.lt_settings set show_result = coalesce(p_on, true) where true;   -- WHERE 없으면 Supabase(safeupdate)가 막는다
  return coalesce(p_on, true);
end $$;

revoke all on function private.lt_view(text, text) from public, anon, authenticated;
revoke all on function public.admin_lt_show_result(text, boolean) from public;
grant execute on function public.admin_lt_show_result(text, boolean) to anon, authenticated;

-- 확인: show_result 칸이 보이면 성공
select section as "영역", show_result as "학생에게 결과 보여 주기" from public.lt_settings order by 1;
