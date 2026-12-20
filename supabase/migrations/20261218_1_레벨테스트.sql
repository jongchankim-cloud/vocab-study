-- ============================================================================
-- 레벨 테스트 (입반 테스트) — 단어 · 독해 영역 (Vocab-study 프로젝트에서 실행)
--
--   lt_words     단어 은행. 레벨 1~6 = 고1 하 · 고1 상 · 고2 하 · 고2 상 · 고3 하 · 고3 상
--   lt_settings  문항 수 · 시간 · 올림/내림 규칙 (관리 화면에서 바꾼다)
--   lt_sessions  학생 한 명의 응시 한 번
--   lt_answers   문항 하나 = 한 줄 (보기 8개와 정답 위치를 그대로 남긴다)
--   lt_reading   독해 문제 은행 — 모의고사 객관식 (지문 · 발문 · 보기 5개 · 정답)
--   lt_permits   응시 허락 — 학생이 [시작 요청 보내기] → 선생님이 관리 화면에서 [허락]
--
-- 영역(section): word = 단어(100문항 · 15분 · 8지선다), reading = 독해(18문항 · 30분 · 5지선다).
-- 두 영역 모두 같은 방식으로 단계가 오르내린다 (규칙은 영역마다 설정). 영역마다 한 번씩 본다.
-- 설정 need_ok 가 켜져 있으면(기본) 선생님이 허락한 학생만 시작할 수 있다. 허락 한 번으로
-- 12시간 동안 단어 · 독해를 다 볼 수 있다. 끄면 누구나 바로 시작한다.
--
-- 채점은 전부 서버가 한다. 화면에는 단어와 보기만 내려가고 정답 위치는 내려가지 않는다
-- (지금 단어 퀴즈처럼 정답을 페이지에 두면 소스 보기로 답을 볼 수 있어서).
-- 레벨은 1에서 시작해 연속 3번 맞히면 한 단계 오르고, 연속 2번 틀리면 한 단계 내려간다.
-- 레벨이 바뀌면 연속 횟수는 0 부터 다시 센다. 1 · 6 단계에서는 더 내려가거나 오르지 않는다.
-- 최종 레벨 = 마지막 30문항(설정)의 평균 레벨을 반올림한 값.
--
-- 단어 목록 · 독해 문제는 공개 저장소에 두지 않는다 — 관리 화면의 [엑셀 올리기] 로 넣는다.
-- 독해 문제가 하나도 없으면 학생 화면에 독해 영역이 나오지 않는다 (올리는 순간 열린다).
--
-- 먼저 20260927_1_학생키_PIN_제거.sql 이 적용되어 있어야 한다 (학생 키 · 관리자 통행증).
-- 여러 번 실행해도 안전하다. 기존 표 · 데이터는 건드리지 않는다.
-- ============================================================================

-- ---------- 표 ----------
create table if not exists public.lt_words (
  id      serial primary key,
  level   smallint not null check (level between 1 and 6),
  word    text not null,                 -- 엑셀 그대로 (pupil(학생x) 같은 제외 표기 포함)
  meaning text not null,                 -- 엑셀 그대로
  disp    text not null default '',      -- 보기로 보여 줄 뜻 (트리거가 채운다)
  pos     text,                          -- 대표 품사 n · v · adj · adv · phr.v · prep · conj · pron
  frags   text[] not null default '{}',  -- 뜻 조각 (보기끼리 같은 뜻이 겹치지 않게)
  excl    text[] not null default '{}'   -- 단어의 (…x) 제외 뜻
);
create index if not exists lt_words_level on public.lt_words(level);

create table if not exists public.lt_settings (
  section     text primary key,          -- 'word' (해석 · 어법은 다음 단계)
  total       smallint not null default 100,
  minutes     smallint not null default 15,
  up_n        smallint not null default 3,
  down_n      smallint not null default 2,
  start_level smallint not null default 1,
  window_n    smallint not null default 30,
  n_choices   smallint not null default 8,
  updated_at  timestamptz not null default now()
);
insert into public.lt_settings(section) values ('word') on conflict (section) do nothing;
alter table public.lt_settings add column if not exists need_ok boolean not null default true;   -- 선생님 허락이 있어야 시작
-- 독해: 문항이 적어서(30분에 18개) 2번 맞히면 위, 1번 틀리면 아래 — 가상 학생으로 재 보면 이 규칙이
-- 실제 단계와 62~66% 일치 · 98~99% 가 ±1 안 (3번 맞혀야 오르면 6단계에 끝까지 못 닿는다)
insert into public.lt_settings(section, total, minutes, up_n, down_n, start_level, window_n, n_choices)
values ('reading', 18, 30, 2, 1, 2, 8, 5) on conflict (section) do nothing;

create table if not exists public.lt_sessions (
  id          uuid primary key default gen_random_uuid(),
  student_key text not null,
  name        text not null,
  section     text not null default 'word',
  started_at  timestamptz not null default now(),
  deadline    timestamptz not null,
  finished_at timestamptz,
  archived    boolean not null default false,   -- 선생님이 [다시 응시 허용] 을 누르면 true
  total       smallint not null,
  up_n        smallint not null,
  down_n      smallint not null,
  window_n    smallint not null,
  n_choices   smallint not null,
  level       smallint not null,                -- 지금 레벨
  up_run      smallint not null default 0,
  down_run    smallint not null default 0,
  n_done      smallint not null default 0,
  n_ok        smallint not null default 0,
  result      jsonb
);
create index if not exists lt_sessions_key on public.lt_sessions(student_key, section);

create table if not exists public.lt_answers (
  session_id  uuid not null references public.lt_sessions(id) on delete cascade,
  seq         smallint not null,
  word_id     integer not null,
  word        text not null,
  level       smallint not null,       -- 이 문제를 낸 레벨
  opts        text[] not null,         -- 보여 준 보기 (순서 그대로)
  ok_idx      smallint not null,       -- 정답 위치 (0부터)
  picked      smallint,                -- 고른 위치 (0부터), -1 = 잘 모르겠어요, null = 아직
  correct     boolean,
  shown_at    timestamptz not null default now(),
  answered_at timestamptz,
  primary key (session_id, seq)
);

alter table public.lt_answers add column if not exists item jsonb;   -- 독해: 발문 · 지문 · 출처 (문제 은행을 바꿔도 남게)

-- 독해 문제 은행 (모의고사 객관식). 관리 화면 [엑셀 올리기] 로 넣는다
create table if not exists public.lt_reading (
  id       serial primary key,
  level    smallint not null check (level between 1 and 6),
  source   text,                   -- 출처 (선생님만 본다 — 학생 화면에는 내려가지 않는다)
  qtype    text,                   -- 유형 (주제 · 빈칸 · 순서 …)
  question text not null,          -- 발문
  given    text,                   -- 주어진 글 · 문장 (순서 · 삽입 문제)
  passage  text not null,          -- 지문. __이렇게__ 감싸면 밑줄
  choices  text[] not null,        -- 보기 (순서 그대로 — 순서 · 삽입 문제가 있어서 섞지 않는다)
  answer   smallint not null       -- 정답 번호 (1부터)
);
create index if not exists lt_reading_level on public.lt_reading(level);

-- 응시 허락 (학생 한 명에 한 줄 — 허락 한 번으로 단어 · 독해 모두). 요청 · 허락 모두 12시간이 지나면 없는 것으로 본다
create table if not exists public.lt_permits (
  student_key  text primary key,
  name         text not null,
  requested_at timestamptz,          -- 학생이 [시작 요청 보내기] 를 누른 때
  approved_at  timestamptz           -- 선생님이 [허락] 을 누른 때
);

alter table public.lt_permits  enable row level security;
alter table public.lt_reading  enable row level security;
alter table public.lt_words    enable row level security;
alter table public.lt_settings enable row level security;
alter table public.lt_sessions enable row level security;
alter table public.lt_answers  enable row level security;
revoke all on public.lt_words, public.lt_settings, public.lt_sessions, public.lt_answers, public.lt_permits,
  public.lt_reading from anon, authenticated;
revoke all on sequence public.lt_words_id_seq, public.lt_reading_id_seq from anon, authenticated;

-- ---------- 단어 손질 (넣을 때 자동) ----------
-- 뜻 조각: 괄호를 지우고 ; , 로 나눈 뒤 띄어쓰기 · ~ 를 뺀다.  '~을 미루다(phr.v)' → '을미루다'
create or replace function private.lt_frags(p text) returns text[]
language sql immutable set search_path = '' as $$
  select coalesce(array_agg(distinct f), '{}')
    from (select regexp_replace(t, '[[:space:]~]+', '', 'g') f
            from regexp_split_to_table(regexp_replace(coalesce(p, ''), '\([^)]*\)', '', 'g'), '[;,]') t) x
   where f <> '';
$$;

-- 소유자 권한: 관리자 함수를 거치지 않고 표에 직접 넣어도(REST) private 함수를 부를 수 있게 (20261219_1 참고)
create or replace function private.lt_prep_word() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  g1 text;
  t  text;
begin
  new.word    := btrim(new.word);
  new.meaning := btrim(new.meaning);
  g1 := split_part(new.meaning, ';', 1);
  -- 대표 품사: 첫 번째 뜻 묶음의 첫 품사 표기
  t := lower(substring(g1 from '\((n|v|adj|adv|a|ad|prep|conj|pron|phr\.v|phr\.prep|phr|phv)[,)[:space:]]'));
  new.pos := case t when 'a' then 'adj' when 'ad' then 'adv' when 'phv' then 'phr.v'
                    when 'phr' then 'phr.v' when 'phr.prep' then 'prep' else t end;
  -- 보기: 첫 번째 뜻 묶음만, 영어가 든 괄호((n) · (in earnest) · (criterion의 복수형))는 지운다.
  -- 뜻을 다 보여 주면 여러 뜻을 가진 단어만 보기가 길어져 티가 난다.
  t := btrim(regexp_replace(regexp_replace(g1, '[[:space:]]*\([^)]*[A-Za-z][^)]*\)', '', 'g'), '[[:space:]]+', ' ', 'g'), ' ,');
  if t = '' then
    t := btrim(regexp_replace(regexp_replace(new.meaning, '[[:space:]]*\([^)]*[A-Za-z][^)]*\)', '', 'g'), '[[:space:]]+', ' ', 'g'), ' ,;');
  end if;
  new.disp  := t;
  new.frags := private.lt_frags(new.meaning);
  -- pupil(학생x) · contract(계약x, 수축하다x) → {학생} · {계약, 수축하다}
  new.excl  := coalesce((select array_agg(distinct f) from (
                 select regexp_replace(regexp_replace(e, 'x[[:space:]]*$', ''), '[[:space:]~]+', '', 'g') f
                   from regexp_matches(new.word, '\(([^)]*x)\)', 'g') m(a),
                        regexp_split_to_table(m.a[1], ',') e) y where f <> ''), '{}');
  return new;
end $$;

drop trigger if exists lt_words_prep on public.lt_words;
create trigger lt_words_prep before insert or update of word, meaning on public.lt_words
  for each row execute function private.lt_prep_word();

-- ---------- 문제 만들기 ----------
-- 그 레벨에서 단어 하나 + 같은 레벨의 오답 보기 (n-1)개.
-- 오답 보기는 같은 품사를 먼저 고르고, 정답과 뜻 조각이 하나라도 겹치거나
-- 정답 단어의 제외 뜻과 겹치면 뺀다 (같은 뜻 보기가 둘이 되지 않게).
-- p_sid 가 있으면 그 응시에서 이미 낸 단어는 다시 내지 않는다.
create or replace function private.lt_make_q(p_level integer, p_nch integer, p_sid uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  w     public.lt_words%rowtype;
  v_d   text[];
  v_more text[];
  v_ok  integer;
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

  -- 정답에만 'A를 B로' 같은 자리표시가 있으면 티가 나므로 그것도 맞춘다
  select array_agg(c.disp order by c.same desc, c.same_ab desc, c.r) into v_d from (
    select * from (
      select distinct on (d.disp) d.disp, (d.pos is not distinct from w.pos) as same,
             ((d.disp ~ '[A-Z]') = (w.disp ~ '[A-Z]')) as same_ab, random() as r
        from public.lt_words d
       where d.level = w.level and d.id <> w.id and d.disp <> w.disp
         and not (d.frags && w.frags) and not (d.frags && w.excl)
       order by d.disp, random()
    ) u order by u.same desc, u.same_ab desc, u.r limit p_nch - 1
  ) c;
  v_d := coalesce(v_d, '{}');
  if coalesce(array_length(v_d, 1), 0) < p_nch - 1 then   -- 모자라면 이웃 레벨에서 채운다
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
  -- 섞기 (같은 품사가 앞에 몰려 있다) 후 정답을 무작위 자리에 넣는다
  select array_agg(x order by random()) into v_d from unnest(v_d) x;
  v_d := coalesce(v_d, '{}');
  v_ok := floor(random() * (coalesce(array_length(v_d, 1), 0) + 1))::integer;   -- 0부터
  return jsonb_build_object('word_id', w.id, 'word', w.word, 'level', w.level, 'ok', v_ok,
           'opts', to_jsonb(v_d[1:v_ok] || w.disp || v_d[v_ok + 1:]));
end $$;

-- 독해 문제 하나 — 그 단계에서 아직 안 낸 문제 (없으면 가까운 단계). 보기는 섞지 않는다
create or replace function private.lt_make_rq(p_level integer, p_sid uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare r public.lt_reading%rowtype;
begin
  select * into r from public.lt_reading x
   where x.level = p_level
     and (p_sid is null or not exists (select 1 from public.lt_answers a
                                        where a.session_id = p_sid and a.word_id = x.id))
   order by random() limit 1;
  if not found then
    select * into r from public.lt_reading x
     where (p_sid is null or not exists (select 1 from public.lt_answers a
                                          where a.session_id = p_sid and a.word_id = x.id))
     order by abs(x.level - p_level), random() limit 1;
    if not found then return null; end if;
  end if;
  return jsonb_build_object('word_id', r.id, 'word', coalesce(nullif(btrim(r.source), ''), '독해 #' || r.id),
    'level', r.level, 'ok', r.answer - 1, 'opts', to_jsonb(r.choices),
    'item', jsonb_build_object('question', r.question, 'given', r.given, 'passage', r.passage,
                               'qtype', r.qtype, 'source', r.source, 'level', r.level));
end $$;

-- 응시에 다음 문제를 붙인다
create or replace function private.lt_push_q(p_sid uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  s public.lt_sessions%rowtype;
  q jsonb;
begin
  select * into s from public.lt_sessions where id = p_sid;
  q := case when s.section = 'reading' then private.lt_make_rq(s.level, p_sid)
            else private.lt_make_q(s.level, s.n_choices, p_sid) end;
  if q is null then return false; end if;
  insert into public.lt_answers(session_id, seq, word_id, word, level, opts, ok_idx, item)
  values (p_sid, s.n_done + 1, (q->>'word_id')::integer, q->>'word', s.level,
          array(select jsonb_array_elements_text(q->'opts')), (q->>'ok')::smallint, q->'item');
  return true;
end $$;

-- 응시를 끝내고 결과를 계산한다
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
  update public.lt_sessions set finished_at = now(), result = v_res where id = p_sid;
end $$;

-- 시간이 지난 응시는 (다음에 누가 보든) 그때 마감한다
create or replace function private.lt_close_due() returns void
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  for r in select id from public.lt_sessions
            where finished_at is null and now() > deadline + interval '5 seconds' loop
    perform private.lt_close(r.id);
  end loop;
end $$;

-- 학생 화면에 돌려줄 상태 (정답 위치는 넣지 않는다)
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
  return jsonb_build_object('status', 'active', 'section', p_section, 'sid', s.id, 'total', s.total, 'n_done', s.n_done,
    'remain', greatest(0, floor(extract(epoch from s.deadline - now())))::integer,
    'q', case when a.seq is null then null
              else jsonb_build_object('seq', a.seq, 'opts', to_jsonb(a.opts),
                     'word', case when a.item is null then a.word end,
                     'item', case when a.item is null then null
                                  else a.item - 'source' - 'qtype' - 'level' end) end);
end $$;

-- ---------- 학생 창구 ----------
-- 지금 상태: none(시작 가능) · locked(허락 필요, 요청 전) · waiting(요청함, 허락 기다림)
--           · active(푸는 중, 지금 문제) · done(끝) · nowords(단어 은행이 비었음)
create or replace function public.lt_state(p_key text, p_section text default 'word') returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from private.student_keys s where s.student_key = p_key) then return null; end if;
  perform private.lt_close_due();
  return private.lt_view(p_key, p_section);
end $$;

-- 레벨 테스트 첫 화면 — 허락 상태(permit: none 시작 가능 · locked 요청 전 · waiting 기다림)와 영역별 상태
create or replace function public.lt_home(p_key text) returns jsonb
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
    'sections', coalesce((select jsonb_agg(private.lt_view(p_key, t.section)
                                           order by case t.section when 'word' then 1 when 'reading' then 2 else 3 end)
                            from public.lt_settings t), '[]'));
end $$;

-- [시작 요청 보내기] — 관리 화면 [응시 허락] 목록에 뜬다. 이미 허락받았으면 그대로 둔다
drop function if exists public.lt_request(text, text);
create or replace function public.lt_request(p_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_name text;
begin
  select s.name into v_name from private.student_keys s where s.student_key = p_key;
  if not found then return null; end if;
  insert into public.lt_permits(student_key, name, requested_at)
  values (p_key, v_name, now())
  on conflict (student_key) do update set name = excluded.name, requested_at = now();
  return public.lt_home(p_key);
end $$;

-- 시작 (이미 푸는 중이면 그 자리부터 이어서). 허락이 필요한데 없으면 locked/waiting 을 돌려준다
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
  values (p_key, v_name, p_section, now() + make_interval(mins => st.minutes), st.total, st.up_n,
          st.down_n, st.window_n, st.n_choices, st.start_level)
  returning id into v_sid;
  perform private.lt_push_q(v_sid);
  return private.lt_view(p_key, p_section);
end $$;

-- 답하기. p_pick = 고른 보기 위치(0부터), -1 = 잘 모르겠어요.
-- 맞았는지는 알려 주지 않는다 (레벨 테스트). 다음 문제나 done 을 돌려준다.
-- 같은 문제에 두 번 답이 오면(더블 클릭 · 새로고침) 두 번째는 무시한다.
create or replace function public.lt_answer(p_key text, p_sid uuid, p_seq integer, p_pick integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s  public.lt_sessions%rowtype;
  a  public.lt_answers%rowtype;
  ok boolean;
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
  return private.lt_view(p_key, s.section);
end $$;

-- 학생이 [시험 끝내기] 를 누르거나, 화면 시계가 0 이 됐을 때
create or replace function public.lt_finish(p_key text, p_sid uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_sec text;
begin
  select section into v_sec from public.lt_sessions
   where id = p_sid and student_key = p_key and not archived;
  if not found then return null; end if;
  perform private.lt_close(p_sid);
  return private.lt_view(p_key, v_sec);
end $$;

-- ---------- 관리자 창구 ----------
create or replace function public.admin_lt_list(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  perform private.lt_close_due();
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', s.id, 'name', s.name, 'student_key', s.student_key, 'section', s.section,
      'started_at', s.started_at, 'finished_at', s.finished_at, 'deadline', s.deadline,
      'archived', s.archived, 'total', s.total, 'n_done', s.n_done, 'n_ok', s.n_ok,
      'level', s.level, 'result', s.result) order by s.started_at desc)
    from public.lt_sessions s), '[]');
end $$;

create or replace function public.admin_lt_detail(p_token text, p_sid uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  return (select jsonb_build_object(
      'id', s.id, 'name', s.name, 'section', s.section, 'started_at', s.started_at,
      'finished_at', s.finished_at, 'deadline', s.deadline, 'archived', s.archived,
      'total', s.total, 'n_done', s.n_done, 'n_ok', s.n_ok, 'level', s.level, 'result', s.result,
      'rule', jsonb_build_object('up_n', s.up_n, 'down_n', s.down_n, 'window_n', s.window_n,
                                 'n_choices', s.n_choices),
      'answers', coalesce((select jsonb_agg(jsonb_build_object(
          'seq', a.seq, 'word', a.word, 'level', a.level, 'opts', to_jsonb(a.opts), 'ok_idx', a.ok_idx, 'item', a.item,
          'picked', a.picked, 'correct', a.correct,
          'sec', round(extract(epoch from a.answered_at - a.shown_at)::numeric, 1)) order by a.seq)
        from public.lt_answers a where a.session_id = s.id), '[]'))
    from public.lt_sessions s where s.id = p_sid);
end $$;

-- 다시 응시 허용 — 기록은 남기고(보관) 새로 시작할 수 있게 한다 (응시 허락도 같이 준다)
create or replace function public.admin_lt_archive(p_token text, p_sid uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  perform private.lt_close(p_sid);
  update public.lt_sessions set archived = true where id = p_sid;
  insert into public.lt_permits(student_key, name, approved_at)
  select s.student_key, s.name, now() from public.lt_sessions s where s.id = p_sid
  on conflict (student_key) do update set approved_at = now();
end $$;

-- 응시 허락 목록 — 12시간 안의 요청 · 허락
create or replace function public.admin_lt_permits(p_token text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  return coalesce((select jsonb_agg(jsonb_build_object(
      'student_key', p.student_key, 'name', p.name,
      'requested_at', p.requested_at, 'approved_at', p.approved_at,
      'approved', coalesce(p.approved_at > now() - interval '12 hours', false))
      order by greatest(p.requested_at, p.approved_at) desc)
    from public.lt_permits p
   where p.requested_at > now() - interval '12 hours' or p.approved_at > now() - interval '12 hours'), '[]');
end $$;

-- [허락](p_ok = true) · [취소](false). 허락 한 번으로 12시간 동안 단어 · 독해 모두
drop function if exists public.admin_lt_permit(text, text, boolean, text);
create or replace function public.admin_lt_permit(p_token text, p_key text, p_ok boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  if p_ok then
    insert into public.lt_permits(student_key, name, approved_at)
    select k.student_key, k.name, now() from private.student_keys k where k.student_key = p_key
    on conflict (student_key) do update set approved_at = now();
  else
    delete from public.lt_permits where student_key = p_key;
  end if;
end $$;

create or replace function public.admin_lt_delete(p_token text, p_sid uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  delete from public.lt_sessions where id = p_sid;
end $$;

-- 단어 은행 현황 + 설정
create or replace function public.admin_lt_info(p_token text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  perform private.admin_assert(p_token);
  return jsonb_build_object(
    'levels', coalesce((select jsonb_agg(jsonb_build_object('level', level, 'n', n) order by level)
                          from (select level, count(*) n from public.lt_words group by level) x), '[]'),
    'rlevels', coalesce((select jsonb_agg(jsonb_build_object('level', level, 'n', n) order by level)
                           from (select level, count(*) n from public.lt_reading group by level) x), '[]'),
    'settings', (select to_jsonb(t) from public.lt_settings t where t.section = 'word'),
    'all_settings', coalesce((select jsonb_object_agg(t.section, to_jsonb(t)) from public.lt_settings t), '{}'));
end $$;

-- 영역(p_section)별 설정. 응시 허락(p_need_ok)은 모든 영역에 같이 적용된다
drop function if exists public.admin_lt_settings(text, integer, integer, integer, integer, integer, integer);
drop function if exists public.admin_lt_settings(text, integer, integer, integer, integer, integer, integer, boolean);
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

-- 엑셀 올리기: 단어 은행을 통째로 바꾼다. p_rows = [{lv:1~6, w:단어, m:뜻}, …]
-- 이미 끝난 응시 기록은 문제를 그대로 남겨 두었으므로 영향이 없다.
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

-- 독해 엑셀 올리기: 문제 은행을 통째로 바꾼다.
-- p_rows = [{lv:1~6, src:출처, type:유형, q:발문, given:주어진 글, p:지문, ch:[보기…], ans:정답 번호}, …]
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

create or replace function public.admin_lt_rsample(p_token text, p_level integer, p_n integer default 3)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v jsonb := '[]';
begin
  perform private.admin_assert(p_token);
  for i in 1..least(greatest(coalesce(p_n, 3), 1), 10) loop
    v := v || jsonb_build_array(private.lt_make_rq(p_level, null));
  end loop;
  return v;
end $$;

-- 미리 보기: 레벨마다 문제 몇 개를 만들어 본다 (정답 위치 포함, 기록하지 않음)
create or replace function public.admin_lt_sample(p_token text, p_level integer, p_n integer default 5)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v jsonb := '[]';
begin
  perform private.admin_assert(p_token);
  for i in 1..least(greatest(coalesce(p_n, 5), 1), 20) loop
    v := v || jsonb_build_array(private.lt_make_q(p_level,
               coalesce((select n_choices from public.lt_settings where section = 'word'), 8), null));
  end loop;
  return v;
end $$;

-- ---------- 권한 ----------
revoke all on function private.lt_frags(text), private.lt_prep_word(),
  private.lt_make_q(integer, integer, uuid), private.lt_push_q(uuid), private.lt_close(uuid),
  private.lt_close_due(), private.lt_view(text, text), private.lt_make_rq(integer, uuid)
  from public, anon, authenticated;
revoke all on function
  public.lt_state(text, text), public.lt_start(text, text), public.lt_answer(text, uuid, integer, integer),
  public.lt_finish(text, uuid), public.lt_request(text), public.lt_home(text),
  public.admin_lt_list(text), public.admin_lt_detail(text, uuid), public.admin_lt_archive(text, uuid),
  public.admin_lt_delete(text, uuid), public.admin_lt_info(text),
  public.admin_lt_permits(text), public.admin_lt_permit(text, text, boolean),
  public.admin_lt_settings(text, text, integer, integer, integer, integer, integer, integer, boolean),
  public.admin_lt_words_replace(text, jsonb), public.admin_lt_sample(text, integer, integer),
  public.admin_lt_reading_replace(text, jsonb), public.admin_lt_rsample(text, integer, integer)
  from public;
grant execute on function
  public.lt_state(text, text), public.lt_start(text, text), public.lt_answer(text, uuid, integer, integer),
  public.lt_finish(text, uuid), public.lt_request(text), public.lt_home(text),
  public.admin_lt_list(text), public.admin_lt_detail(text, uuid), public.admin_lt_archive(text, uuid),
  public.admin_lt_delete(text, uuid), public.admin_lt_info(text),
  public.admin_lt_permits(text), public.admin_lt_permit(text, text, boolean),
  public.admin_lt_settings(text, text, integer, integer, integer, integer, integer, integer, boolean),
  public.admin_lt_words_replace(text, jsonb), public.admin_lt_sample(text, integer, integer),
  public.admin_lt_reading_replace(text, jsonb), public.admin_lt_rsample(text, integer, integer)
  to anon, authenticated;

-- ---------- 확인 ----------
-- "anon 이 읽을 수 있나" 가 전부 false 이면 성공이다.
select c.relname as "표", has_table_privilege('anon', c.oid, 'SELECT') as "anon 이 읽을 수 있나"
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public' and c.relname in ('lt_words', 'lt_settings', 'lt_sessions', 'lt_answers', 'lt_permits', 'lt_reading')
 order by 1;
