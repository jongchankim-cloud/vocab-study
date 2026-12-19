-- ============================================================================
-- 레벨 테스트 — 단어 손질 트리거를 소유자 권한으로 (Vocab-study 프로젝트에서 실행)
--
-- 문제: 단어를 넣을 때 뜻을 손질하는 트리거 함수 private.lt_prep_word() 가 "부르는 사람 권한"
--       이었다. 관리 화면 [엑셀 올리기] 는 소유자 권한 함수(admin_lt_words_replace)를 거쳐서 되지만,
--       표에 직접 넣으면(REST) private 공간에 들어갈 권한이 없어 "permission denied for schema private"
--       로 막혔다. (2026-12-19 운영 DB 에 6,604단어를 직접 넣다가 발견 — 한 줄도 들어가지 않았다)
--
-- 20261218_1_레벨테스트.sql 다음에 실행한다. 여러 번 실행해도 안전하다. 데이터는 건드리지 않는다.
-- ============================================================================

alter function private.lt_prep_word() security definer;

-- 확인: "소유자 권한" 이 true 이면 성공
select p.proname as "함수", p.prosecdef as "소유자 권한"
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'private' and p.proname = 'lt_prep_word';
