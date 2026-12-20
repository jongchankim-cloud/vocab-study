-- 레벨 테스트 (2026-12-20)
--  ① 선생님이 만든 오답 보기(GPT 파일)를 단어마다 넣어 두고 문제를 낼 때 그중에서 고른다.
--     파일에 없는 단어 · 오답이 모자란 단어는 전처럼 같은 단계 단어 뜻에서 채운다.
--  ② 단어 테스트: 답을 고르면 맞았는지(정답 보기)를 바로 보여 주고, 단어 옆에 지금 단계를 보여 준다.
--     (독해는 지금처럼 알려 주지 않는다)
--  ③ 관리 화면 [설정 저장] · 단어/독해 엑셀 올리기가 운영에서 막히던 것 고침 — Supabase 는 화면에서 부르는
--     함수 안이라도 WHERE 없는 UPDATE/DELETE 를 막는다(safeupdate). 'where true' 를 붙였다.
-- Supabase SQL Editor 에서 이 파일 전체를 한 번 실행한다. 여러 번 실행해도 된다.
-- 20261218_1_레벨테스트.sql 을 먼저 실행한 DB 에만 쓴다.

-- ---------- 단어 열쇠 ----------
-- 엑셀 단어와 GPT 파일 단어를 맞출 때 쓰는 열쇠: 소문자 · 띄어쓰기 하나로 · '(' 앞 띄어쓰기 없앰
--   'sign (n)' → 'sign(n)' · 'Take  A for B' → 'take a for b'
--   (…x) 표시는 남긴다 — 'pupil'(학생, 고1 상)과 'pupil(학생x)'(동공, 고3 상)은 다른 단어다
create or replace function private.lt_wkey(p text) returns text
language sql immutable set search_path = '' as $$
  select btrim(regexp_replace(regexp_replace(lower(coalesce(p, '')),
           '[[:space:]]+\(', '(', 'g'), '[[:space:]]+', ' ', 'g'))
$$;

-- ---------- 오답 보기 표 ----------
-- 단어 은행(lt_words)을 엑셀로 통째로 바꿔도 남도록 단어 열쇠로 따로 둔다.
create table if not exists public.lt_distractors (
  wkey       text primary key,          -- private.lt_wkey(단어)
  word       text not null,             -- 파일에 적힌 단어 그대로 (보기용)
  opts       text[] not null,           -- 오답 보기들 (몇 개든 — 문제마다 그중에서 무작위로 고른다)
  updated_at timestamptz not null default now()
);
alter table public.lt_distractors enable row level security;
revoke all on public.lt_distractors from anon, authenticated;

-- ---------- 문제 만들기: 선생님 오답 보기 먼저 ----------
create or replace function private.lt_make_q(p_level integer, p_nch integer, p_sid uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  w     public.lt_words%rowtype;
  v_d   text[];
  v_more text[];
  v_ok  integer;
  v_src text := 'auto';
begin
  select * into w from public.lt_words x
   where x.level = p_level
     and (p_sid is null or not exists (select 1 from public.lt_answers a
                                        where a.session_id = p_sid and a.word_id = x.id))
   order by random() limit 1;
  if not found then   -- 그 레벨 단어를 다 냈으면 가까운 레벨에서
    select * into w from public.lt_words x
     where (p_sid is null or not exists (select 1 from public.lt_answers a
                                          where a.session_id = p_sid and a.word_id = x.id))
     order by abs(x.level - p_level), random() limit 1;
    if not found then return null; end if;
  end if;

  -- ① 선생님이 넣은 오답 보기에서 무작위로 (정답과 같은 글 · 정답 뜻 조각이 겹치는 것은 뺀다)
  select array_agg(o) into v_d from (
    select o from (
      select distinct btrim(o) o
        from public.lt_distractors d, unnest(d.opts) o
       where d.wkey = private.lt_wkey(w.word)
    ) x
     where o <> '' and o <> w.disp
       and not (private.lt_frags(o) && w.frags)
     order by random() limit p_nch - 1
  ) y;
  v_d := coalesce(v_d, '{}');
  if array_length(v_d, 1) is not null then v_src := 'teacher'; end if;

  -- ② 모자라면 같은 단계 단어 뜻에서 (정답에만 'A를 B로' 같은 자리표시가 있으면 티가 나므로 그것을 먼저 맞춘다)
  if coalesce(array_length(v_d, 1), 0) < p_nch - 1 then
    select array_agg(c.disp) into v_more from (
      select * from (
        select distinct on (d.disp) d.disp, (d.pos is not distinct from w.pos) as same,
               ((d.disp ~ '[A-Z]') = (w.disp ~ '[A-Z]')) as same_ab, random() as r
          from public.lt_words d
         where d.level = w.level and d.id <> w.id and d.disp <> w.disp and not (d.disp = any(v_d))
           and not (d.frags && w.frags) and not (d.frags && w.excl)
         order by d.disp, random()
      ) u order by u.same_ab desc, u.same desc, u.r limit p_nch - 1 - coalesce(array_length(v_d, 1), 0)
    ) c;
    v_d := v_d || coalesce(v_more, '{}');
  end if;
  if coalesce(array_length(v_d, 1), 0) < p_nch - 1 then   -- 그래도 모자라면 이웃 레벨에서 채운다
    select array_agg(c.disp) into v_more from (
      select distinct on (d.disp) d.disp, abs(d.level - w.level) dist, random() r
        from public.lt_words d
       where d.level <> w.level and d.disp <> w.disp and not (d.disp = any(v_d))
         and not (d.frags && w.frags) and not (d.frags && w.excl)
       order by d.disp, random()
    ) c;
    select array_agg(x) into v_more from (select unnest(v_more) x order by random()
                                           limit p_nch - 1 - coalesce(array_length(v_d, 1), 0)) y;
    v_d := v_d || coalesce(v_more, '{}');
  end if;
  -- 섞은 뒤 정답을 무작위 자리에 넣는다
  select array_agg(x order by random()) into v_d from unnest(v_d) x;
  v_d := coalesce(v_d, '{}');
  v_ok := floor(random() * (coalesce(array_length(v_d, 1), 0) + 1))::integer;   -- 0부터
  return jsonb_build_object('word_id', w.id, 'word', w.word, 'level', w.level, 'ok', v_ok, 'src', v_src,
           'opts', to_jsonb(v_d[1:v_ok] || w.disp || v_d[v_ok + 1:]));
end $$;

-- ---------- 학생 화면에 보내는 상태: 단어 문제는 지금 단계를 함께 ----------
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
      'section', p_section, 'total', st.total, 'minutes', st.minutes, 'n_choices', st.n_choices);
  end if;
  if s.finished_at is not null then
    return jsonb_build_object('status', 'done', 'section', p_section, 'n_done', s.n_done, 'total', s.total,
                              'finished_at', s.finished_at);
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

-- ---------- 답 저장: 단어는 방금 문제의 정답 · 맞았는지를 함께 돌려준다 ----------
create or replace function public.lt_answer(p_key text, p_sid uuid, p_seq integer, p_pick integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s  public.lt_sessions%rowtype;
  a  public.lt_answers%rowtype;
  ok boolean;
  v  jsonb;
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
  if s.section = 'word' then   -- 이미 답한 문제라 정답을 보여 줘도 된다 (같은 문제는 다시 나오지 않는다)
    v := v || jsonb_build_object('last', jsonb_build_object('seq', p_seq, 'picked', p_pick,
                                                            'ok', a.ok_idx, 'correct', ok));
  end if;
  return v;
end $$;

-- ---------- 관리자: 오답 보기 파일 넣기 ----------
-- p_rows = [{w:단어, d:[오답, 오답, …]}, …]  · p_save=false 면 맞춰 보기만 한다(저장 안 함)
-- 단어 은행의 단어와 열쇠가 같은 줄만 넣는다 (열쇠가 같은 단어가 없으면 괄호를 모두 뗀 열쇠로 하나만 맞으면 그 단어로).
-- 넣은 단어는 그 단어의 오답 보기를 통째로 바꾸고, 파일에 없는 단어의 오답 보기는 그대로 둔다.
create or replace function public.admin_lt_distractors_put(p_token text, p_rows jsonb, p_save boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_res jsonb;
  v_nch integer;
begin
  perform private.admin_assert(p_token);
  if jsonb_typeof(p_rows) <> 'array' then raise exception '형식이 맞지 않습니다.'; end if;
  v_nch := coalesce((select n_choices from public.lt_settings where section = 'word'), 8);
  create temporary table if not exists lt_dput (n integer, word text, opts text[], wkey text, bkey text, bdisp text) on commit drop;
  truncate lt_dput;
  insert into lt_dput(n, word, opts)
  select r.n, btrim(r.e->>'w'),
         coalesce((select array_agg(btrim(o) order by i) from jsonb_array_elements_text(r.e->'d') with ordinality t(o, i)
                    where btrim(o) <> ''), '{}')
    from jsonb_array_elements(p_rows) with ordinality r(e, n)
   where btrim(coalesce(r.e->>'w', '')) <> '';
  -- 1) 열쇠가 같은 단어
  update lt_dput d set wkey = private.lt_wkey(d.word), bkey = private.lt_wkey(w.word), bdisp = w.disp
    from (select distinct on (private.lt_wkey(word)) word, disp from public.lt_words order by private.lt_wkey(word), level) w
   where private.lt_wkey(w.word) = private.lt_wkey(d.word);
  -- 2) 괄호를 모두 뗀 열쇠로 딱 하나 맞는 단어
  update lt_dput d set bkey = m.bkey, bdisp = m.disp
    from (select regexp_replace(private.lt_wkey(word), '[[:space:]]*\([^)]*\)', '', 'g') k,
                 min(private.lt_wkey(word)) bkey, min(disp) disp
            from public.lt_words group by 1 having count(distinct private.lt_wkey(word)) = 1) m
   where d.bkey is null and m.k = regexp_replace(private.lt_wkey(d.word), '[[:space:]]*\([^)]*\)', '', 'g');
  -- 정답과 같은 글은 뺀다
  update lt_dput d set opts = coalesce((select array_agg(o) from unnest(d.opts) o where o <> d.bdisp), '{}')
   where d.bkey is not null;

  select jsonb_build_object(
    'rows', count(*),
    'matched', count(*) filter (where bkey is not null),
    'unmatched', coalesce(jsonb_agg(word order by n) filter (where bkey is null), '[]'),
    'short', coalesce(jsonb_agg(jsonb_build_object('w', word, 'n', cardinality(opts)) order by n)
                      filter (where bkey is not null and cardinality(opts) < v_nch - 1), '[]'),
    'need', v_nch - 1,
    'words_total', (select count(distinct private.lt_wkey(word)) from public.lt_words))
    into v_res from lt_dput;

  if p_save then
    insert into public.lt_distractors(wkey, word, opts, updated_at)
    select distinct on (bkey) bkey, word, opts, now() from lt_dput
     where bkey is not null and cardinality(opts) > 0
     order by bkey, n desc                                   -- 같은 단어가 두 번 있으면 뒤의 줄
    on conflict (wkey) do update set word = excluded.word, opts = excluded.opts, updated_at = now();
  end if;
  v_res := v_res || jsonb_build_object('saved', p_save,
    'have', (select count(*) from public.lt_distractors d
              where d.wkey in (select private.lt_wkey(w.word) from public.lt_words w)));
  return v_res;
end $$;

-- 오답 보기를 모두 지운다 (다시 넣기 전에)
create or replace function public.admin_lt_distractors_clear(p_token text) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_n integer;
begin
  perform private.admin_assert(p_token);
  delete from public.lt_distractors where true;   -- WHERE 없으면 Supabase(safeupdate)가 막는다
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- 단어 하나의 오답 보기 보기 · 고치기 (p_opts 가 null 이면 보기만, 빈 배열이면 지움)
create or replace function public.admin_lt_distractors_word(p_token text, p_word text, p_opts text[] default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_key text := private.lt_wkey(p_word);
  w public.lt_words%rowtype;
begin
  perform private.admin_assert(p_token);
  select * into w from public.lt_words where private.lt_wkey(word) = v_key order by level limit 1;
  if not found then return jsonb_build_object('found', false); end if;
  if p_opts is not null then
    if cardinality(p_opts) = 0 then delete from public.lt_distractors where wkey = v_key;
    else
      insert into public.lt_distractors(wkey, word, opts)
      values (v_key, w.word, (select coalesce(array_agg(btrim(o)), '{}') from unnest(p_opts) o where btrim(o) <> ''))
      on conflict (wkey) do update set opts = excluded.opts, updated_at = now();
    end if;
  end if;
  return jsonb_build_object('found', true, 'word', w.word, 'level', w.level, 'answer', w.disp,
    'opts', coalesce((select to_jsonb(opts) from public.lt_distractors where wkey = v_key), '[]'));
end $$;

-- 단어 은행 정보에 '오답 보기가 있는 단어 수'를 더한다
create or replace function public.admin_lt_info(p_token text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  return jsonb_build_object(
    'levels', coalesce((select jsonb_agg(jsonb_build_object('level', level, 'n', n) order by level)
                          from (select level, count(*) n from public.lt_words group by level) x), '[]'),
    'rlevels', coalesce((select jsonb_agg(jsonb_build_object('level', level, 'n', n) order by level)
                           from (select level, count(*) n from public.lt_reading group by level) x), '[]'),
    'settings', (select to_jsonb(s) from public.lt_settings s where section = 'word'),
    'all_settings', coalesce((select jsonb_object_agg(section, to_jsonb(s)) from public.lt_settings s), '{}'),
    'distractors', (select count(*) from public.lt_distractors d
                     where d.wkey in (select private.lt_wkey(w.word) from public.lt_words w)));
end $$;

-- ---------- ③ WHERE 없는 UPDATE/DELETE 고침 (설정 저장 · 엑셀 올리기) ----------
create or replace function public.admin_lt_settings(p_token text, p_section text, p_total integer, p_minutes integer,
                                                    p_up integer, p_down integer, p_start integer,
                                                    p_window integer, p_need_ok boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  if p_total not between 5 and 300 or p_minutes not between 1 and 120 or p_up not between 1 and 10
     or p_down not between 1 and 10 or p_start not between 1 and 6 or p_window not between 1 and 300 then
    raise exception '설정 값이 범위를 벗어났습니다.';
  end if;
  update public.lt_settings set total = p_total, minutes = p_minutes, up_n = p_up, down_n = p_down,
         start_level = p_start, window_n = p_window, updated_at = now()
   where section = p_section;
  if not found then raise exception '없는 영역입니다: %', p_section; end if;
  update public.lt_settings set need_ok = coalesce(p_need_ok, true) where true;   -- 운영(Supabase)은 WHERE 없는 UPDATE/DELETE 를 막는다(safeupdate)
end $$;

create or replace function public.admin_lt_words_replace(p_token text, p_rows jsonb) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_n integer;
begin
  perform private.admin_assert(p_token);
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) < 50 then
    raise exception '단어가 너무 적습니다 (50개 이상).';
  end if;
  if exists (select 1 from jsonb_array_elements(p_rows) r
              where (r->>'lv') !~ '^[1-6]$' or btrim(coalesce(r->>'w', '')) = ''
                 or btrim(coalesce(r->>'m', '')) = '') then
    raise exception '레벨(1~6) · 단어 · 뜻이 빠진 줄이 있습니다.';
  end if;
  delete from public.lt_words where true;   -- WHERE 없으면 Supabase(safeupdate)가 막는다
  insert into public.lt_words(level, word, meaning)
  select (r->>'lv')::smallint, left(r->>'w', 200), left(r->>'m', 500)
    from jsonb_array_elements(p_rows) r;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

create or replace function public.admin_lt_reading_replace(p_token text, p_rows jsonb) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_n integer;
begin
  perform private.admin_assert(p_token);
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) < 1 then
    raise exception '문제가 없습니다.';
  end if;
  if exists (select 1 from jsonb_array_elements(p_rows) r
              where (r->>'lv') !~ '^[1-6]$' or btrim(coalesce(r->>'q', '')) = '' or btrim(coalesce(r->>'p', '')) = ''
                 or jsonb_typeof(r->'ch') <> 'array' or jsonb_array_length(r->'ch') not between 2 and 5
                 or (r->>'ans') !~ '^[1-5]$' or (r->>'ans')::integer > jsonb_array_length(r->'ch')
                 or exists (select 1 from jsonb_array_elements_text(r->'ch') c where btrim(c) = '')) then
    raise exception '단계(1~6) · 발문 · 지문 · 보기 · 정답이 빠졌거나 맞지 않는 줄이 있습니다.';
  end if;
  delete from public.lt_reading where true;   -- WHERE 없으면 Supabase(safeupdate)가 막는다
  insert into public.lt_reading(level, source, qtype, question, given, passage, choices, answer)
  select (r->>'lv')::smallint, nullif(left(btrim(coalesce(r->>'src', '')), 200), ''),
         nullif(left(btrim(coalesce(r->>'type', '')), 50), ''), left(btrim(r->>'q'), 500),
         nullif(left(btrim(coalesce(r->>'given', '')), 4000), ''), left(r->>'p', 8000),
         array(select left(btrim(c), 500) from jsonb_array_elements_text(r->'ch') c),
         (r->>'ans')::smallint
    from jsonb_array_elements(p_rows) r;
  get diagnostics v_n = row_count;
  return v_n;
end $$;

-- ---------- 권한 ----------
revoke all on function private.lt_wkey(text) from public, anon, authenticated;
revoke all on function private.lt_make_q(integer, integer, uuid), private.lt_view(text, text)
  from public, anon, authenticated;
revoke all on function public.admin_lt_distractors_put(text, jsonb, boolean),
  public.admin_lt_distractors_clear(text), public.admin_lt_distractors_word(text, text, text[]),
  public.admin_lt_info(text), public.lt_answer(text, uuid, integer, integer) from public;
grant execute on function public.admin_lt_distractors_put(text, jsonb, boolean),
  public.admin_lt_distractors_clear(text), public.admin_lt_distractors_word(text, text, text[]),
  public.admin_lt_info(text), public.lt_answer(text, uuid, integer, integer) to anon, authenticated;

-- 확인: anon 이 오답 보기 표를 직접 읽을 수 없어야 한다 (false 여야 정상)
select 'lt_distractors' as "표", has_table_privilege('anon', 'public.lt_distractors', 'select') as "anon 이 읽을 수 있나";
