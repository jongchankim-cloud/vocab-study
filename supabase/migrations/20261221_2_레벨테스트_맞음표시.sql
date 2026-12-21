-- 레벨 테스트 (2026-12-21) — 영역마다 '문제마다 맞음/틀림 보여 주기'
--  · 단어(적응형) · 예비고1 단어(고정 시험지)는 켬, 독해는 끔으로 시작한다. 관리 화면 ⚙️ 설정에서 영역마다 바꾼다.
--  · 켜면 답을 고른 뒤 정답 보기 초록 · 고른 오답 빨강이 잠깐 보인다 (화면은 이미 그렇게 만들어져 있다).
-- Supabase SQL Editor 에서 이 파일 전체를 한 번 실행한다. 여러 번 실행해도 된다 (선생님이 바꾼 값은 그대로 둔다).
-- 20261221_1_레벨테스트_고정시험지.sql 다음에 실행한다.

alter table public.lt_settings add column if not exists show_mark boolean;
update public.lt_settings set show_mark = (section <> 'reading') where show_mark is null;   -- 처음 한 번만 채운다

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

create or replace function public.lt_answer(p_key text, p_sid uuid, p_seq integer, p_pick integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s  public.lt_sessions%rowtype;
  a  public.lt_answers%rowtype;
  ok boolean;
  v  jsonb;
  v_mark boolean;
begin
  if not exists (select 1 from private.student_keys k where k.student_key = p_key) then return null; end if;
  select * into s from public.lt_sessions
   where id = p_sid and student_key = p_key and not archived for update;
  if not found then return null; end if;
  if s.finished_at is null and now() > s.deadline + interval '3 seconds' then
    perform private.lt_close(p_sid);
    return private.lt_view(p_key, s.section);
  end if;
  if s.finished_at is not null then return private.lt_view(p_key, s.section); end if;

  select * into a from public.lt_answers where session_id = p_sid and seq = p_seq and picked is null;
  if not found or p_pick is null or p_pick < -1 or p_pick >= array_length(a.opts, 1) then
    return private.lt_view(p_key, s.section);
  end if;

  ok := (p_pick = a.ok_idx);
  update public.lt_answers set picked = p_pick, correct = ok, answered_at = now()
   where session_id = p_sid and seq = p_seq;

  if ok then
    s.up_run := s.up_run + 1; s.down_run := 0;
    if s.up_run >= s.up_n then s.level := least(6, s.level + 1); s.up_run := 0; end if;
  else
    s.down_run := s.down_run + 1; s.up_run := 0;
    if s.down_run >= s.down_n then s.level := greatest(1, s.level - 1); s.down_run := 0; end if;
  end if;
  update public.lt_sessions
     set level = s.level, up_run = s.up_run, down_run = s.down_run,
         n_done = s.n_done + 1, n_ok = s.n_ok + (case when ok then 1 else 0 end)
   where id = p_sid;

  if s.n_done + 1 >= s.total or now() >= s.deadline or not private.lt_push_q(p_sid) then
    perform private.lt_close(p_sid);
  end if;
  v := private.lt_view(p_key, s.section);
  -- 영역 설정 '문제마다 맞음/틀림 보여 주기'(show_mark, 비어 있으면 독해만 끔)가 켜져 있으면
  -- 방금 답한 문제의 정답 · 맞았는지를 돌려준다 (이미 답한 문제라 정답을 보여 줘도 된다)
  select coalesce(t.show_mark, t.section <> 'reading') into v_mark from public.lt_settings t where t.section = s.section;
  if coalesce(v_mark, false) then
    v := v || jsonb_build_object('last', jsonb_build_object('seq', p_seq, 'picked', p_pick,
                                                            'ok', a.ok_idx, 'correct', ok));
  end if;
  return v;
end $$;

-- 관리자: 영역마다 맞음/틀림 표시 켜기 · 끄기
create or replace function public.admin_lt_show_mark(p_token text, p_section text, p_on boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  update public.lt_settings set show_mark = coalesce(p_on, false), updated_at = now() where section = p_section;
  if not found then raise exception '없는 영역입니다: %', p_section; end if;
  return coalesce(p_on, false);
end $$;

revoke all on function private.lt_view(text, text) from public, anon, authenticated;
revoke all on function public.lt_answer(text, uuid, integer, integer), public.admin_lt_show_mark(text, text, boolean) from public;
grant execute on function public.lt_answer(text, uuid, integer, integer), public.admin_lt_show_mark(text, text, boolean) to anon, authenticated;

-- 확인: 단어 · 예비고1 단어는 true, 독해는 false 면 성공
select section as "영역", coalesce(label, section) as "이름", show_mark as "문제마다 맞음/틀림 보여 주기" from public.lt_settings order by 1;
