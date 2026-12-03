-- ============================================================================
-- TechMarket 데이터 이관: techmarket(기존) → techmarket_new(신규)
-- ----------------------------------------------------------------------------
-- 원칙
--   - 기존 techmarket 스키마는 SELECT만 한다(수정·삭제 없음).
--   - 전체를 하나의 트랜잭션으로 실행한다. 하나라도 실패하면 아무것도 반영되지 않는다.
--   - 모든 행을 아래 셋 중 하나로 분류한다.
--       고침(FIX)  : 규칙에 맞게 값을 자동 변환해 이관 (형식 정규화, 코드 매핑 등)
--       삭제(DROP) : 이관하지 않음. 규칙상 존재할 수 없고 복구할 근거도 없는 데이터
--                    (원본은 techmarket에 그대로 남아 있다)
--       보류(HOLD) : 이관하지 않고 hold_* 테이블에 원본 그대로 저장. 사람이 판단해야 하는 데이터
--   - 주문은 "주문 + 주문상세 + 완료 결제" 묶음 단위로 이관하거나 보류한다
--     (총액·할인·결제금액이 서로 맞아야 하므로 일부만 옮길 수 없다).
--   - 분류 결과 건수는 migration_log 테이블에 남긴다(report_3_migration.md의 근거).
--   - 문제 ID([M01] 등)는 report_1_problems.md의 ID다.
--
-- 전제: schema_new.sql로 techmarket_new가 만들어져 있고 데이터가 비어 있어야 한다.
-- ============================================================================

BEGIN;

SET LOCAL search_path TO techmarket_new;

-- 이관 대상이 비어 있는지 확인(두 번 실행 방지)
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM techmarket_new.member) OR EXISTS (SELECT 1 FROM techmarket_new.orders) THEN
        RAISE EXCEPTION 'techmarket_new에 이미 데이터가 있습니다. 빈 스키마에서만 실행하세요.';
    END IF;
END $$;

-- [M03] 비밀번호 bcrypt 해시용
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA techmarket_new;


-- ============================================================================
-- 0. 보조 함수(세션 임시 함수: 트랜잭션이 끝나면 사라짐)
-- ============================================================================

-- 여러 형식이 섞인 날짜 문자열 → date (해석 불가면 NULL)
--   YYYY-MM-DD, YYYY/MM/DD, MM-DD-YYYY, YYYYMMDD, YYYYMMDDHHMISS, YY.MM.DD
--   YY.MM.DD의 세기: 생년월일은 YY > 26이면 19YY, 그 밖의 날짜는 모두 20YY
CREATE FUNCTION pg_temp.mig_date(t text, is_birth boolean DEFAULT false) RETURNS date
LANGUAGE sql IMMUTABLE AS $$
    WITH n AS (
        SELECT CASE
            WHEN t ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(t, 1, 10), '/', '-')
            WHEN t ~ '^\d{2}-\d{2}-\d{4}$'      THEN substr(t, 7, 4) || '-' || substr(t, 1, 2) || '-' || substr(t, 4, 2)
            WHEN t ~ '^\d{8}(\d{6})?$'          THEN substr(t, 1, 4) || '-' || substr(t, 5, 2) || '-' || substr(t, 7, 2)
            WHEN t ~ '^\d{2}\.\d{2}\.\d{2}$'    THEN
                CASE WHEN is_birth AND substr(t, 1, 2)::int > 26 THEN '19' ELSE '20' END
                || substr(t, 1, 2) || '-' || substr(t, 4, 2) || '-' || substr(t, 7, 2)
        END AS s
    )
    SELECT CASE WHEN pg_input_is_valid(s, 'date') THEN s::date END FROM n
$$;

-- 여러 형식이 섞인 일시 문자열 → timestamptz(한국 시각 기준, 해석 불가면 NULL)
--   YYYY-MM-DD HH:MI:SS, YYYY/MM/DD HH:MI, YYYYMMDDHHMISS, 날짜만 있으면 00:00:00
CREATE FUNCTION pg_temp.mig_ts(t text) RETURNS timestamptz
LANGUAGE sql STABLE AS $$
    WITH n AS (
        SELECT CASE
            WHEN t ~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$' THEN t
            WHEN t ~ '^\d{4}/\d{2}/\d{2} \d{2}:\d{2}$'       THEN replace(t, '/', '-') || ':00'
            WHEN t ~ '^\d{14}$' THEN substr(t, 1, 4) || '-' || substr(t, 5, 2) || '-' || substr(t, 7, 2) || ' '
                                  || substr(t, 9, 2) || ':' || substr(t, 11, 2) || ':' || substr(t, 13, 2)
            ELSE pg_temp.mig_date(t)::text
        END AS s
    )
    SELECT CASE WHEN pg_input_is_valid(s, 'timestamp') THEN s::timestamp AT TIME ZONE 'Asia/Seoul' END FROM n
$$;

-- 전화번호 → 010-0000-0000 (앞자리 0이 빠졌으면 복원, 해석 불가면 NULL)
CREATE FUNCTION pg_temp.mig_phone(t text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    WITH d AS (SELECT regexp_replace(coalesce(t, ''), '\D', '', 'g') AS x),
         z AS (SELECT CASE WHEN x ~ '^1\d{8,9}$' THEN '0' || x ELSE x END AS y FROM d)
    SELECT CASE
        WHEN y ~ '^01\d{9}$' THEN substr(y, 1, 3) || '-' || substr(y, 4, 4) || '-' || substr(y, 8, 4)
        WHEN y ~ '^01\d{8}$' THEN substr(y, 1, 3) || '-' || substr(y, 4, 3) || '-' || substr(y, 7, 4)
    END FROM z
$$;


-- ============================================================================
-- 1. 이관 기록·보류 테이블 (techmarket_new에 영구 보관)
-- ============================================================================
CREATE TABLE migration_log (
    log_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    table_name  varchar(30)  NOT NULL,
    action      varchar(4)   NOT NULL CHECK (action IN ('원본', '고침', '삭제', '보류', '이관')),
    rule_id     varchar(10),
    description varchar(200) NOT NULL,
    row_count   integer      NOT NULL,
    logged_at   timestamptz  NOT NULL DEFAULT now()
);

-- 보류 테이블: 원본 컬럼 그대로 + 보류 사유
CREATE TABLE hold_member        (LIKE techmarket.member);
CREATE TABLE hold_coupon        (LIKE techmarket.coupon);
CREATE TABLE hold_orders        (LIKE techmarket.orders);
CREATE TABLE hold_order_detail  (LIKE techmarket.order_detail);
CREATE TABLE hold_payment       (LIKE techmarket.payment);
CREATE TABLE hold_delivery      (LIKE techmarket.delivery);
CREATE TABLE hold_review        (LIKE techmarket.review);
-- 음수 포인트: 회원은 이관하되 포인트 값만 보류(잔액 0으로 이관)
CREATE TABLE hold_member_point  (member_id integer, original_point varchar);
-- 보류된 쿠폰을 보유한 기록(member.coupon_list에서 분리한 값)
CREATE TABLE hold_member_coupon (member_id integer, coupon_id integer);

ALTER TABLE hold_member        ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_coupon        ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_orders        ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_order_detail  ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_payment       ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_delivery      ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_review        ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_member_point  ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();
ALTER TABLE hold_member_coupon ADD COLUMN hold_reason text NOT NULL, ADD COLUMN held_at timestamptz NOT NULL DEFAULT now();

-- 원본 건수 기록
INSERT INTO migration_log (table_name, action, description, row_count)
SELECT t, '원본', '기존 테이블 행 수', n FROM (VALUES
    ('member',       (SELECT count(*) FROM techmarket.member)),
    ('category',     (SELECT count(*) FROM techmarket.category)),
    ('product',      (SELECT count(*) FROM techmarket.product)),
    ('coupon',       (SELECT count(*) FROM techmarket.coupon)),
    ('cart',         (SELECT count(*) FROM techmarket.cart)),
    ('orders',       (SELECT count(*) FROM techmarket.orders)),
    ('order_detail', (SELECT count(*) FROM techmarket.order_detail)),
    ('payment',      (SELECT count(*) FROM techmarket.payment)),
    ('delivery',     (SELECT count(*) FROM techmarket.delivery)),
    ('review',       (SELECT count(*) FROM techmarket.review))
) v(t, n);


-- ============================================================================
-- 2. 회원
-- ============================================================================
CREATE TEMP TABLE s_member ON COMMIT DROP AS
SELECT m.ctid AS src_ctid,
       m.member_id,
       m.email                                         AS email_src,
       -- [M02] '@'가 빠진 이메일 보정(user95kakao.com → user95@kakao.com)
       CASE WHEN btrim(m.email) !~ '@'
            THEN regexp_replace(btrim(m.email), '^(.+?)(naver\.com|daum\.net|kakao\.com|gmail\.com)$', '\1@\2')
            ELSE btrim(m.email) END                    AS email,
       m.password,
       btrim(m.name)                                   AS name,
       pg_temp.mig_phone(m.phone::text)                AS phone,          -- [M04]
       m.birth                                         AS birth_src,
       pg_temp.mig_date(m.birth, true)                 AS birth,          -- [M05][M06]
       m.address,
       CASE upper(btrim(coalesce(m.grade, '')))                           -- [M09]
            WHEN 'VIP' THEN 'VIP' WHEN 'GOLD' THEN 'GOLD' WHEN '골드' THEN 'GOLD'
            WHEN 'SILVER' THEN 'SILVER' WHEN '실버' THEN 'SILVER'
            ELSE 'BRONZE' END                          AS grade_code,
       m.grade                                         AS grade_src,
       m.point                                         AS point_src,
       nullif(regexp_replace(coalesce(m.point, ''), '[^0-9-]', '', 'g'), '')::integer AS point_num,  -- [M10]
       pg_temp.mig_ts(m.join_date)                     AS joined_at,      -- [M07]
       m.join_date                                     AS join_src,
       false                                           AS joined_fixed,
       coalesce(m.is_deleted IN ('1', 'Y'), false)     AS is_deleted,     -- [M14]
       m.is_deleted                                    AS is_deleted_src,
       m.coupon_list,
       'MIGRATE'::text                                 AS action,
       '{}'::text[]                                    AS reasons
FROM techmarket.member m;

-- 보류: 고쳐도 이메일 형식이 맞지 않음
UPDATE s_member SET reasons = array_append(reasons, '[M02] 이메일 형식 오류')
WHERE email IS NULL OR email !~ '^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$';
-- 보류: 연락처·가입일을 해석할 수 없음
UPDATE s_member SET reasons = array_append(reasons, '[M04] 전화번호 해석 불가') WHERE phone IS NULL;
UPDATE s_member SET reasons = array_append(reasons, '[M07] 가입일 해석 불가') WHERE joined_at IS NULL;
-- 보류: [M01] 이메일 중복 → 대표 계정 1개만 이관(탈퇴하지 않은 계정 > 먼저 가입 > 작은 ID 순), 나머지는 병합 검토
UPDATE s_member s SET reasons = array_append(s.reasons, '[M01] 이메일 중복(대표 계정 아님, 병합 검토)')
FROM (SELECT member_id,
             row_number() OVER (PARTITION BY lower(email)
                                ORDER BY is_deleted, joined_at NULLS LAST, member_id) AS rn
      FROM s_member WHERE email IS NOT NULL) d
WHERE d.member_id = s.member_id AND d.rn > 1;
UPDATE s_member SET action = 'HOLD' WHERE cardinality(reasons) > 0;

-- [M07] 가입일이 첫 주문보다 늦으면 가입일 기록이 틀린 것으로 보고 첫 주문 일시로 보정
--       (주문은 결제·배송 기록이 뒷받침하는 사실이므로 주문이 아니라 가입일을 고친다)
UPDATE s_member m SET joined_at = x.first_order, joined_fixed = true
FROM (SELECT member_id, min(pg_temp.mig_ts(order_date)) AS first_order
      FROM techmarket.orders GROUP BY member_id) x
WHERE x.member_id = m.member_id AND m.action = 'MIGRATE' AND x.first_order < m.joined_at;

INSERT INTO hold_member
SELECT t.*, array_to_string(s.reasons, ', ')
FROM techmarket.member t JOIN s_member s ON s.src_ctid = t.ctid
WHERE s.action = 'HOLD';

-- 이관 (포인트는 0으로 넣고 아래에서 포인트 이력으로 잔액을 만든다)
INSERT INTO member (member_id, email, password_hash, name, phone, birth, address,
                    grade_code, point, joined_at, is_deleted, deleted_at)
OVERRIDING SYSTEM VALUE
SELECT member_id, email,
       crypt(password, gen_salt('bf', 8)),                                  -- [M03] bcrypt 해시
       name, phone,
       CASE WHEN birth BETWEEN DATE '1900-01-01' AND CURRENT_DATE THEN birth END,
       address, grade_code, 0, joined_at, is_deleted,
       CASE WHEN is_deleted THEN now() END                                  -- 탈퇴일 미상 → 이관 시각
FROM s_member WHERE action = 'MIGRATE';

-- [M11] 포인트: 양수 잔액은 이력으로 생성(트리거가 member.point에 반영), 음수는 보류
INSERT INTO point_history (member_id, amount, reason, created_at)
SELECT member_id, point_num, '이관 시점 잔액', now()
FROM s_member WHERE action = 'MIGRATE' AND point_num > 0;

INSERT INTO hold_member_point (member_id, original_point, hold_reason)
SELECT member_id, point_src, '[M11] 음수 포인트 - 원인 확인 전까지 0으로 이관'
FROM s_member WHERE action = 'MIGRATE' AND point_num < 0;

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT 'member', '고침', r, d, n FROM (VALUES
    ('M02', '이메일의 빠진 @ 보정',                    (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND email IS DISTINCT FROM email_src)),
    ('M03', '평문 비밀번호 → bcrypt 해시',              (SELECT count(*) FROM s_member WHERE action = 'MIGRATE')),
    ('M04', '전화번호 앞자리 0 복원·하이픈 형식',       (SELECT count(*) FROM s_member WHERE action = 'MIGRATE')),
    ('M05', '생년월일 형식 정규화(YYYY-MM-DD 외 형식)',  (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND birth IS NOT NULL AND birth_src !~ '^\d{4}-\d{2}-\d{2}$')),
    ('M06', '해석 불가 생년월일(미입력, 0000-00-00) → NULL', (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND birth_src IS NOT NULL AND birth IS NULL)),
    ('M07', '가입일이 첫 주문보다 늦어 첫 주문 일시로 보정', (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND joined_fixed)),
    ('M07', '가입일 형식 정규화',                        (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND join_src !~ '^\d{4}-\d{2}-\d{2}$')),
    ('M09', '등급 표기 통일(골드/Gold→GOLD, 일반·빈값·NULL→BRONZE 등)', (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND grade_src IS DISTINCT FROM grade_code)),
    ('M10', '포인트 문자 제거(콤마·P)·NULL→0',          (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND (point_src IS NULL OR point_src !~ '^-?\d+$'))),
    ('M11', '음수 포인트 → 0 (원래 값은 hold_member_point)', (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND point_num < 0)),
    ('M14', '탈퇴 여부 0/1/Y/N/NULL → boolean',          (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND is_deleted_src IS DISTINCT FROM 'N' AND is_deleted_src IS DISTINCT FROM 'Y')),
    ('M14', '탈퇴 회원의 탈퇴일(미상) → 이관 시각',      (SELECT count(*) FROM s_member WHERE action = 'MIGRATE' AND is_deleted))
) v(r, d, n);


-- ============================================================================
-- 3. 카테고리 (31행: 개별 판단으로 병합)
-- ============================================================================
-- 병합 규칙
--   [C01][C03] cat_id 3이 두 행('노트북(중복ID)' 상위 2, '노트북' 상위 29)이고
--              29('노트북 ')는 상위가 3이라 3↔29 순환 → 셋 모두 같은 '노트북'이므로 3 하나로 병합, 상위는 '디지털'(2)
--   [C04] 27 '가전'은 1 '가전'과 같은 최상위 카테고리 → 1로 병합
--   [C02] 30 '기타'의 상위 99는 존재하지 않음 → 최상위로
--   [C05] 이름 앞뒤 공백 제거, [C06] 사용 여부 1/Y/y → true, N → false
--   상품 이관용으로 '미분류'(사용 중지) 카테고리를 새로 만든다(ID 31)
CREATE TEMP TABLE cat_map ON COMMIT DROP AS
SELECT DISTINCT cat_id AS old_id,
       CASE cat_id WHEN 27 THEN 1 WHEN 29 THEN 3 ELSE cat_id END AS new_id
FROM techmarket.category;

INSERT INTO category (cat_id, cat_name, parent_id, use_yn)
OVERRIDING SYSTEM VALUE
SELECT c.cat_id,
       btrim(c.cat_name),
       CASE WHEN c.cat_id = 3 THEN 2
            WHEN c.parent_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM techmarket.category p WHERE p.cat_id = c.parent_id) THEN NULL
            ELSE (SELECT new_id FROM cat_map WHERE old_id = c.parent_id) END,
       upper(c.use_yn) IN ('Y', '1')
FROM techmarket.category c
WHERE c.cat_id NOT IN (27, 29)
  AND c.cat_name NOT LIKE '%(중복ID)%'
ORDER BY c.parent_id NULLS FIRST;

INSERT INTO category (cat_id, cat_name, parent_id, use_yn)
OVERRIDING SYSTEM VALUE VALUES (31, '미분류', NULL, false);

INSERT INTO migration_log (table_name, action, rule_id, description, row_count) VALUES
    ('category', '고침', 'C01', 'cat_id 3 중복 행(노트북(중복ID))을 노트북(3)으로 병합', 1),
    ('category', '고침', 'C03', '순환 참조 노트북(29)을 노트북(3)으로 병합, 3의 상위를 디지털(2)로', 1),
    ('category', '고침', 'C04', '중복 최상위 가전(27)을 가전(1)으로 병합', 1),
    ('category', '고침', 'C02', '존재하지 않는 상위(99) → 최상위', 1),
    ('category', '고침', 'C05', '이름 앞뒤 공백 제거', (SELECT count(*) FROM techmarket.category WHERE cat_name <> btrim(cat_name) AND cat_id NOT IN (27, 29))),
    ('category', '고침', 'C06', '사용 여부 1/y → boolean', (SELECT count(*) FROM techmarket.category WHERE use_yn NOT IN ('Y', 'N') AND cat_id NOT IN (27, 29) AND cat_name NOT LIKE '%(중복ID)%')),
    ('category', '고침', NULL,  '상품 이관용 미분류 카테고리 추가(사용 중지)', 1);


-- ============================================================================
-- 4. 상품 (보류 없음: 주문이 참조하므로 판단이 필요한 상품은 '판매중지'로 이관)
-- ============================================================================
CREATE TEMP TABLE leaf_cat ON COMMIT DROP AS
SELECT c.cat_id, c.cat_name, c.parent_id, c.use_yn FROM category c
WHERE c.cat_id <> 31 AND NOT EXISTS (SELECT 1 FROM category x WHERE x.parent_id = c.cat_id);

CREATE TEMP TABLE s_product ON COMMIT DROP AS
SELECT p.product_id,
       btrim(p.product_name)                                  AS product_name,
       p.cat_id                                               AS cat_src,
       p.category                                             AS cat_text,
       -- [P01][P02][P03][P04] 카테고리 결정:
       --   1) category 텍스트가 실제 하위(말단) 카테고리 이름과 같으면 그것(표본 확인 결과 텍스트가 맞음)
       --      단, '기타'·'가전' 같은 최상위 이름은 너무 넓어 텍스트 매칭에서 제외
       --   2) 아니면 cat_id(병합 반영)가 말단 카테고리면 그것
       --   3) 둘 다 아니면 '미분류'(31)
       coalesce((SELECT l.cat_id FROM leaf_cat l WHERE l.parent_id IS NOT NULL AND l.cat_name = btrim(p.category)),
                (SELECT l.cat_id FROM leaf_cat l JOIN cat_map m ON m.new_id = l.cat_id WHERE m.old_id = p.cat_id),
                31)                                           AS cat_id,
       p.price                                                AS price_src,
       regexp_replace(p.price, '[^0-9]', '', 'g')::integer    AS price,        -- [P06]
       p.sale_price,
       p.stock                                                AS stock_src,
       greatest(p.stock, 0)                                   AS stock,        -- [P08]
       p.status                                               AS status_src,
       CASE p.status WHEN '판매중' THEN '판매중' WHEN 'SALE' THEN '판매중'
                     WHEN '품절' THEN '품절' WHEN 'soldout' THEN '품절'
                     ELSE '판매중지' END                     AS status_base,  -- [P09] 중지·'1'(의미 불명) → 판매중지
       p.seller_name,
       p.reg_date                                             AS reg_src,
       pg_temp.mig_ts(p.reg_date)                             AS reg_at        -- [P11]
FROM techmarket.product p;

INSERT INTO product (product_id, product_name, cat_id, price, sale_price, stock, seller_name, status, reg_at)
OVERRIDING SYSTEM VALUE
SELECT s.product_id, s.product_name, s.cat_id, s.price,
       CASE WHEN s.sale_price BETWEEN 0 AND s.price THEN s.sale_price ELSE s.price END,  -- [P07] 판매가가 0~정가 밖이면 정가로
       s.stock, s.seller_name,
       CASE
           -- 가격 오류·미분류·사용 중지 카테고리 상품은 확인 전까지 판매하지 않음 [P05][P07]
           WHEN s.status_base = '판매중지' OR s.sale_price NOT BETWEEN 0 AND s.price OR s.cat_id = 31 OR NOT l.use_yn THEN '판매중지'
           -- [P10] 판매 상태는 재고에서 결정
           WHEN s.stock = 0 THEN '품절'
           ELSE '판매중'
       END,
       coalesce(s.reg_at, now())
FROM s_product s LEFT JOIN leaf_cat l ON l.cat_id = s.cat_id;

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT 'product', '고침', r, d, n FROM (VALUES
    ('P01', 'category 텍스트가 실제 말단 카테고리와 같아 텍스트 기준으로 카테고리 변경', (SELECT count(*) FROM s_product s WHERE s.cat_id <> 31 AND s.cat_id IS DISTINCT FROM (SELECT new_id FROM cat_map WHERE old_id = s.cat_src))),
    ('P04', '카테고리를 결정할 수 없어 미분류(판매중지)로', (SELECT count(*) FROM s_product WHERE cat_id = 31)),
    ('P06', '정가 문자(콤마·원) 제거 → 정수',            (SELECT count(*) FROM s_product WHERE price_src !~ '^\d+$')),
    ('P07', '판매가가 정가보다 크거나 음수 → 판매가=정가, 판매중지', (SELECT count(*) FROM s_product WHERE sale_price NOT BETWEEN 0 AND price)),
    ('P08', '음수 재고 → 0',                              (SELECT count(*) FROM s_product WHERE stock_src < 0)),
    ('P09', '판매 상태 표기 통일(SALE/soldout/중지/1)',    (SELECT count(*) FROM s_product WHERE status_src NOT IN ('판매중', '품절', '판매중지'))),
    ('P05', '사용 중지 카테고리의 판매중 상품 → 판매중지', (SELECT count(*) FROM s_product s JOIN leaf_cat l ON l.cat_id = s.cat_id WHERE NOT l.use_yn AND s.status_base = '판매중')),
    ('P10', '상태를 재고 기준으로 재계산(품절↔판매중)',    (SELECT count(*) FROM product p JOIN s_product s ON s.product_id = p.product_id WHERE p.status <> s.status_base AND p.status IN ('품절', '판매중') AND s.status_base IN ('품절', '판매중'))),
    ('P11', '등록일 형식 정규화',                          (SELECT count(*) FROM s_product WHERE reg_src !~ '^\d{4}-\d{2}-\d{2}$'))
) v(r, d, n);


-- ============================================================================
-- 5. 쿠폰
-- ============================================================================
CREATE TEMP TABLE s_coupon ON COMMIT DROP AS
SELECT c.ctid AS src_ctid,
       c.coupon_id,
       btrim(c.coupon_name)                                      AS coupon_name,
       c.discount_type                                           AS type_src,
       CASE WHEN c.discount_type IN ('RATE', 'rate', '%') THEN 'RATE'
            WHEN c.discount_type IN ('AMT', '원') THEN 'AMT' END AS discount_type,  -- [CP01]
       c.discount_rate                                           AS discount_value,
       c.min_order                                               AS min_src,
       greatest(coalesce(c.min_order, 0), 0)                     AS min_order,      -- [CP05]
       c.start_date AS start_src, c.end_date AS end_src,
       pg_temp.mig_date(c.start_date)                            AS start_date,     -- [CP06]
       pg_temp.mig_date(c.end_date)                              AS end_date,
       'MIGRATE'::text AS action, '{}'::text[] AS reasons
FROM techmarket.coupon c;

UPDATE s_coupon SET reasons = array_append(reasons, '[CP01] coupon_id 중복')
WHERE coupon_id IN (SELECT coupon_id FROM s_coupon GROUP BY coupon_id HAVING count(*) > 1);
UPDATE s_coupon SET reasons = array_append(reasons, '[CP01] 할인 유형 해석 불가') WHERE discount_type IS NULL;
UPDATE s_coupon SET reasons = array_append(reasons, '[CP02] 할인값 범위 오류')
WHERE discount_value IS NULL OR discount_value <= 0 OR (discount_type = 'RATE' AND discount_value > 100);
UPDATE s_coupon SET reasons = array_append(reasons, '[CP06] 유효기간 해석 불가') WHERE start_date IS NULL OR end_date IS NULL;
UPDATE s_coupon SET reasons = array_append(reasons, '[CP03] 시작일 > 종료일') WHERE start_date > end_date;
UPDATE s_coupon SET reasons = array_append(reasons, '[CP04] 정액 할인액 ≥ 최소 주문금액')
WHERE discount_type = 'AMT' AND discount_value >= min_order;
UPDATE s_coupon SET action = 'HOLD' WHERE cardinality(reasons) > 0;

INSERT INTO hold_coupon
SELECT t.*, array_to_string(s.reasons, ', ')
FROM techmarket.coupon t JOIN s_coupon s ON s.src_ctid = t.ctid WHERE s.action = 'HOLD';

INSERT INTO coupon (coupon_id, coupon_name, discount_type, discount_value, min_order, start_date, end_date)
OVERRIDING SYSTEM VALUE
SELECT coupon_id, coupon_name, discount_type, discount_value, min_order, start_date, end_date
FROM s_coupon WHERE action = 'MIGRATE';

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT 'coupon', '고침', r, d, n FROM (VALUES
    ('CP01', '할인 유형 통일(%·rate→RATE, 원→AMT)', (SELECT count(*) FROM s_coupon WHERE action = 'MIGRATE' AND type_src <> discount_type)),
    ('CP05', '최소 주문금액 NULL·음수 → 0',          (SELECT count(*) FROM s_coupon WHERE action = 'MIGRATE' AND min_src IS DISTINCT FROM min_order)),
    ('CP06', '유효기간 형식 정규화',                  (SELECT count(*) FROM s_coupon WHERE action = 'MIGRATE' AND (start_src !~ '^\d{4}-\d{2}-\d{2}$' OR end_src !~ '^\d{4}-\d{2}-\d{2}$')))
) v(r, d, n);


-- ============================================================================
-- 6. 주문 묶음(주문 + 주문상세 + 결제) 분류
-- ============================================================================
CREATE TEMP TABLE s_orders ON COMMIT DROP AS
SELECT o.ctid AS src_ctid,
       o.order_id,
       o.member_id,
       o.order_date                                               AS order_src,
       pg_temp.mig_ts(o.order_date)                               AS order_at,        -- [O05]
       coalesce(nullif(btrim(o.member_name), ''), m.name)         AS receiver_name,   -- [O03] 배송지 스냅샷으로
       o.member_phone                                             AS phone_src,
       coalesce(pg_temp.mig_phone(o.member_phone), m.phone)       AS receiver_phone,  -- [O04]
       o.ship_address,
       o.total_price,
       o.coupon_id,
       coalesce(o.discount, 0)                                    AS discount,
       o.status                                                   AS status_src,
       CASE o.status                                                                  -- [O07]
            WHEN '주문완료' THEN '주문완료' WHEN '결제완료' THEN '결제완료' WHEN 'PAID' THEN '결제완료'
            WHEN '배송준비' THEN '배송준비' WHEN '배송중' THEN '배송중' WHEN 'SHIPPING' THEN '배송중'
            WHEN '배송완료' THEN '배송완료' WHEN 'DONE' THEN '배송완료'
            WHEN '취소' THEN '취소' WHEN '반품' THEN '반품' END   AS status,
       'MIGRATE'::text AS action, '{}'::text[] AS reasons
FROM techmarket.orders o
LEFT JOIN s_member m ON m.member_id = o.member_id AND m.action = 'MIGRATE';

CREATE TEMP TABLE s_detail ON COMMIT DROP AS
SELECT d.ctid AS src_ctid, d.detail_id, d.order_id, d.product_id,
       btrim(d.product_name) AS product_name, d.price AS unit_price, d.qty, d.subtotal,
       'MIGRATE'::text AS action, '{}'::text[] AS reasons
FROM techmarket.order_detail d;

CREATE TEMP TABLE s_payment ON COMMIT DROP AS
SELECT p.ctid AS src_ctid, p.pay_id, p.order_id,
       p.pay_method AS method_src,
       CASE WHEN p.pay_method IN ('card', 'CARD', '카드') THEN '카드'                   -- [PY05]
            WHEN p.pay_method IN ('kakaopay', '카카오페이') THEN '카카오페이'
            ELSE p.pay_method END                                AS pay_method,
       p.amount,
       p.pay_status AS status_src,
       CASE WHEN p.pay_status IN ('완료', 'SUCCESS', 'Y') THEN '완료'                   -- [PY06]
            ELSE p.pay_status END                                AS status,
       pg_temp.mig_ts(p.pay_date)                                AS paid_at,
       p.card_no,
       'MIGRATE'::text AS action, '{}'::text[] AS reasons
FROM techmarket.payment p;

-- ---- 주문상세 단위 문제 ----
UPDATE s_detail SET reasons = array_append(reasons, '[OD01] 주문 없음(고아)')
WHERE NOT EXISTS (SELECT 1 FROM s_orders o WHERE o.order_id = s_detail.order_id);
UPDATE s_detail SET reasons = array_append(reasons, '[OD02] 존재하지 않는 상품')
WHERE NOT EXISTS (SELECT 1 FROM s_product p WHERE p.product_id = s_detail.product_id);
UPDATE s_detail SET reasons = array_append(reasons, '[OD04] 수량 0 이하')
WHERE qty IS NULL OR qty <= 0;
UPDATE s_detail SET reasons = array_append(reasons, '[OD04] 단가 음수')
WHERE unit_price IS NULL OR unit_price < 0;
UPDATE s_detail SET reasons = array_append(reasons, '[OD05] 같은 주문에 같은 상품 중복')
WHERE (order_id, product_id) IN (SELECT order_id, product_id FROM s_detail GROUP BY 1, 2 HAVING count(*) > 1);

-- ---- 결제 단위 문제 ----
UPDATE s_payment SET reasons = array_append(reasons, '[PY01] pay_id 중복')
WHERE pay_id IN (SELECT pay_id FROM s_payment GROUP BY pay_id HAVING count(*) > 1);
UPDATE s_payment SET reasons = array_append(reasons, '[PY02] 주문 없음(고아)')
WHERE NOT EXISTS (SELECT 1 FROM s_orders o WHERE o.order_id = s_payment.order_id);
UPDATE s_payment SET reasons = array_append(reasons, '[PY05] 결제 수단 해석 불가')
WHERE pay_method NOT IN ('카드', '계좌이체', '무통장', '카카오페이', '네이버페이', '토스', '휴대폰');
UPDATE s_payment SET reasons = array_append(reasons, '[PY04] 결제 금액 음수')
WHERE amount IS NULL OR amount < 0;
UPDATE s_payment SET reasons = array_append(reasons, '[PY09] 결제일시 해석 불가') WHERE paid_at IS NULL;
UPDATE s_payment p SET reasons = array_append(p.reasons, '[PY09] 결제일시가 주문일시보다 빠름')
FROM s_orders o WHERE o.order_id = p.order_id AND p.paid_at < o.order_at;

-- ---- 주문 단위 문제 ----
UPDATE s_orders SET reasons = array_append(reasons, '[O01] order_id 중복')
WHERE order_id IN (SELECT order_id FROM s_orders GROUP BY order_id HAVING count(*) > 1);
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O02] 존재하지 않는 회원')
WHERE o.member_id IS NULL OR NOT EXISTS (SELECT 1 FROM s_member m WHERE m.member_id = o.member_id);
UPDATE s_orders o SET reasons = array_append(o.reasons, '회원 보류에 따름')
WHERE EXISTS (SELECT 1 FROM s_member m WHERE m.member_id = o.member_id AND m.action = 'HOLD');
UPDATE s_orders SET reasons = array_append(reasons, '[O05] 주문일시 해석 불가') WHERE order_at IS NULL;
UPDATE s_orders SET reasons = array_append(reasons, ('[O08] 상태 코드 의미 불명(' || status_src || ')')) WHERE status IS NULL;
UPDATE s_orders SET reasons = array_append(reasons, '[O04] 배송지 정보 없음')
WHERE receiver_name IS NULL OR receiver_phone IS NULL OR ship_address IS NULL;
UPDATE s_orders o SET reasons = array_append(o.reasons, '[R09] 회원 가입 전 주문')
FROM s_member m WHERE m.member_id = o.member_id AND o.order_at < m.joined_at;
-- 상세
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O10] 주문상세 없음')
WHERE NOT EXISTS (SELECT 1 FROM s_detail d WHERE d.order_id = o.order_id);
UPDATE s_orders o SET reasons = array_append(o.reasons, ('주문상세 문제(' || x.r || ')'))
FROM (SELECT order_id, string_agg(DISTINCT u, ', ') AS r
      FROM s_detail, unnest(reasons) u WHERE cardinality(reasons) > 0 GROUP BY order_id) x
WHERE x.order_id = o.order_id;
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O09] 총액 ≠ 상세 (단가×수량) 합')
FROM (SELECT order_id, sum(unit_price::bigint * qty) AS s FROM s_detail GROUP BY order_id) x
WHERE x.order_id = o.order_id AND o.total_price <> x.s;
-- 쿠폰·할인
UPDATE s_orders SET reasons = array_append(reasons, '[O12] 쿠폰 없이 할인') WHERE coupon_id IS NULL AND discount <> 0;
UPDATE s_orders SET reasons = array_append(reasons, '[O13] 할인액 범위 오류') WHERE discount < 0 OR discount > total_price;
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O11] 존재하지 않는 쿠폰')
WHERE o.coupon_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM s_coupon c WHERE c.coupon_id = o.coupon_id);
UPDATE s_orders o SET reasons = array_append(o.reasons, '쿠폰 보류에 따름')
WHERE EXISTS (SELECT 1 FROM s_coupon c WHERE c.coupon_id = o.coupon_id AND c.action = 'HOLD');
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O14] 쿠폰 유효기간 밖 사용')
FROM s_coupon c
WHERE c.coupon_id = o.coupon_id AND c.action = 'MIGRATE'
  AND (o.order_at AT TIME ZONE 'Asia/Seoul')::date NOT BETWEEN c.start_date AND c.end_date;
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O15] 최소 주문금액 미달')
FROM s_coupon c WHERE c.coupon_id = o.coupon_id AND c.action = 'MIGRATE' AND o.total_price < c.min_order;
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O16] 할인액 ≠ 쿠폰 계산값')
FROM s_coupon c
WHERE c.coupon_id = o.coupon_id AND c.action = 'MIGRATE'
  AND o.discount <> CASE c.discount_type WHEN 'RATE' THEN floor(o.total_price * c.discount_value / 100.0)
                                         ELSE least(c.discount_value, o.total_price) END;
-- 결제(완료 결제만 주문 묶음에 영향)
UPDATE s_orders o SET reasons = array_append(o.reasons, '[PY03] 완료 결제 2건 이상')
WHERE (SELECT count(*) FROM s_payment p WHERE p.order_id = o.order_id AND p.status = '완료') > 1;
UPDATE s_orders o SET reasons = array_append(o.reasons, ('완료 결제에 문제(' || x.r || ')'))
FROM (SELECT order_id, string_agg(DISTINCT u, ', ') AS r
      FROM s_payment, unnest(reasons) u WHERE status = '완료' AND cardinality(reasons) > 0 GROUP BY order_id) x
WHERE x.order_id = o.order_id;
UPDATE s_orders o SET reasons = array_append(o.reasons, '[PY04] 완료 결제 금액 ≠ 총액 − 할인')
WHERE EXISTS (SELECT 1 FROM s_payment p WHERE p.order_id = o.order_id AND p.status = '완료'
                AND p.amount <> o.total_price - o.discount);
UPDATE s_orders o SET reasons = array_append(o.reasons, '[PY10] 결제 이후 상태인데 완료 결제 없음')
WHERE o.status IN ('결제완료', '배송준비', '배송중', '배송완료')
  AND NOT EXISTS (SELECT 1 FROM s_payment p WHERE p.order_id = o.order_id AND p.status = '완료');
UPDATE s_orders o SET reasons = array_append(o.reasons, '[PY11] 취소 주문에 완료 결제 남음')
WHERE o.status = '취소'
  AND EXISTS (SELECT 1 FROM s_payment p WHERE p.order_id = o.order_id AND p.status = '완료');
-- [O18] 보유 쿠폰 1회 사용: 같은 회원·쿠폰으로 취소되지 않은 주문이 여럿이면 가장 이른 주문만 이관
UPDATE s_orders o SET reasons = array_append(o.reasons, '[O18] 같은 쿠폰 중복 사용(첫 사용 아님)')
FROM (SELECT src_ctid, row_number() OVER (PARTITION BY member_id, coupon_id ORDER BY order_at, order_id) AS rn
      FROM s_orders
      WHERE coupon_id IS NOT NULL AND status IS DISTINCT FROM '취소' AND cardinality(reasons) = 0) x
WHERE x.src_ctid = o.src_ctid AND x.rn > 1;

UPDATE s_orders SET action = 'HOLD' WHERE cardinality(reasons) > 0;

-- 묶음 전파: 보류 주문의 상세·결제도 보류
UPDATE s_detail d SET reasons = array_append(d.reasons, '주문 보류에 따름')
WHERE EXISTS (SELECT 1 FROM s_orders o WHERE o.order_id = d.order_id AND o.action = 'HOLD');
UPDATE s_detail SET action = 'HOLD' WHERE cardinality(reasons) > 0;
UPDATE s_payment p SET reasons = array_append(p.reasons, '주문 보류에 따름')
WHERE EXISTS (SELECT 1 FROM s_orders o WHERE o.order_id = p.order_id AND o.action = 'HOLD');
UPDATE s_payment SET action = 'HOLD' WHERE cardinality(reasons) > 0;


-- ============================================================================
-- 7. 보유 쿠폰(member_coupon): coupon_list 문자열 + 이관 주문에서 실제 사용한 쿠폰
-- ============================================================================
CREATE TEMP TABLE s_mc ON COMMIT DROP AS
SELECT DISTINCT m.member_id, btrim(u)::integer AS coupon_id, 'list'::text AS src
FROM s_member m, unnest(string_to_array(m.coupon_list, ',')) u
WHERE m.action = 'MIGRATE' AND btrim(u) ~ '^\d+$';

-- [M13] 존재하지 않는 쿠폰 → 삭제 / 보류된 쿠폰 → 보류
INSERT INTO hold_member_coupon (member_id, coupon_id, hold_reason)
SELECT s.member_id, s.coupon_id, '쿠폰 보류에 따름'
FROM s_mc s WHERE EXISTS (SELECT 1 FROM s_coupon c WHERE c.coupon_id = s.coupon_id AND c.action = 'HOLD');

INSERT INTO member_coupon (member_id, coupon_id, issued_at)
SELECT member_id, coupon_id, min(issued_at)
FROM (
    -- 목록에 있는 쿠폰: 발급일 미상 → 이관 시각
    SELECT s.member_id, s.coupon_id, now() AS issued_at
    FROM s_mc s WHERE EXISTS (SELECT 1 FROM s_coupon c WHERE c.coupon_id = s.coupon_id AND c.action = 'MIGRATE')
    UNION ALL
    -- [O17] 주문에서 사용했지만 목록에 없던 쿠폰: 사용 사실을 근거로 발급 기록 생성(발급일 = 주문일시)
    SELECT o.member_id, o.coupon_id, o.order_at
    FROM s_orders o WHERE o.action = 'MIGRATE' AND o.coupon_id IS NOT NULL
) x
GROUP BY member_id, coupon_id;

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT 'member_coupon', a, r, d, n FROM (VALUES
    ('고침', 'M12', 'coupon_list 콤마 문자열 → member_coupon 행으로 분리', (SELECT count(*) FROM s_mc WHERE EXISTS (SELECT 1 FROM s_coupon c WHERE c.coupon_id = s_mc.coupon_id AND c.action = 'MIGRATE'))),
    ('고침', 'O17', '주문에 쓴 쿠폰이 목록에 없어 발급 기록 생성', (SELECT count(*) FROM (SELECT DISTINCT member_id, coupon_id FROM s_orders o WHERE action = 'MIGRATE' AND coupon_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM s_mc s WHERE s.member_id = o.member_id AND s.coupon_id = o.coupon_id)) z)),
    ('삭제', 'M13', '존재하지 않는 쿠폰 ID(coupon_list)',          (SELECT count(*) FROM s_mc WHERE NOT EXISTS (SELECT 1 FROM s_coupon c WHERE c.coupon_id = s_mc.coupon_id))),
    ('보류', NULL,  '보류된 쿠폰의 보유 기록(hold_member_coupon)',  (SELECT count(*) FROM hold_member_coupon))
) v(a, r, d, n);


-- ============================================================================
-- 8. 주문 묶음 이관
-- ============================================================================
INSERT INTO hold_orders
SELECT t.*, array_to_string(s.reasons, ', ')
FROM techmarket.orders t JOIN s_orders s ON s.src_ctid = t.ctid WHERE s.action = 'HOLD';
INSERT INTO hold_order_detail
SELECT t.*, array_to_string(s.reasons, ', ')
FROM techmarket.order_detail t JOIN s_detail s ON s.src_ctid = t.ctid WHERE s.action = 'HOLD';
INSERT INTO hold_payment
SELECT t.*, array_to_string(s.reasons, ', ')
FROM techmarket.payment t JOIN s_payment s ON s.src_ctid = t.ctid WHERE s.action = 'HOLD';

INSERT INTO orders (order_id, member_id, order_at, receiver_name, receiver_phone, ship_address,
                    total_price, member_coupon_id, discount, status)
OVERRIDING SYSTEM VALUE
SELECT o.order_id, o.member_id, o.order_at, o.receiver_name, o.receiver_phone, o.ship_address,
       o.total_price, mc.member_coupon_id, o.discount, o.status
FROM s_orders o
LEFT JOIN member_coupon mc ON mc.member_id = o.member_id AND mc.coupon_id = o.coupon_id
WHERE o.action = 'MIGRATE';

INSERT INTO order_detail (detail_id, order_id, product_id, product_name, unit_price, qty)
OVERRIDING SYSTEM VALUE
SELECT detail_id, order_id, product_id, product_name, unit_price, qty      -- [OD03] 소계는 생성 컬럼이 다시 계산
FROM s_detail WHERE action = 'MIGRATE';

INSERT INTO payment (pay_id, order_id, pay_method, amount, status, paid_at, card_masked)
OVERRIDING SYSTEM VALUE
SELECT pay_id, order_id, pay_method, amount, status, paid_at,
       CASE WHEN pay_method = '카드' AND card_no ~ '^\d{4}-?\d{4}-?\d{4}-?\d{4}$'       -- [PY07] 마스킹
            THEN substr(regexp_replace(card_no, '\D', '', 'g'), 1, 4) || '-'
              || substr(regexp_replace(card_no, '\D', '', 'g'), 5, 2) || '**-****-'
              || substr(regexp_replace(card_no, '\D', '', 'g'), 13, 4)
       END                                                                    -- [PY08] 카드 외 결제의 카드번호는 버림
FROM s_payment WHERE action = 'MIGRATE';

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT t, '고침', r, d, n FROM (VALUES
    ('orders', 'O05', '주문일시 형식 정규화(4가지 → TIMESTAMPTZ)', (SELECT count(*) FROM s_orders WHERE action = 'MIGRATE' AND order_src !~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$')),
    ('orders', 'O04', '연락처 형식 통일(0 복원·하이픈)',            (SELECT count(*) FROM s_orders WHERE action = 'MIGRATE' AND phone_src IS DISTINCT FROM receiver_phone)),
    ('orders', 'O07', '상태 표기 통일(PAID/SHIPPING/DONE)',          (SELECT count(*) FROM s_orders WHERE action = 'MIGRATE' AND status_src <> status)),
    ('orders', 'O03', '주문자명·연락처를 배송지 스냅샷(receiver_*)으로 전환', (SELECT count(*) FROM s_orders WHERE action = 'MIGRATE')),
    ('order_detail', 'OD03', '소계를 단가×수량으로 재계산(원본 소계가 틀린 행)', (SELECT count(*) FROM s_detail WHERE action = 'MIGRATE' AND subtotal IS DISTINCT FROM unit_price::bigint * qty)),
    ('payment', 'PY05', '결제 수단 표기 통일(card/CARD/kakaopay)', (SELECT count(*) FROM s_payment WHERE action = 'MIGRATE' AND method_src <> pay_method)),
    ('payment', 'PY06', '결제 상태 표기 통일(SUCCESS/Y → 완료)',    (SELECT count(*) FROM s_payment WHERE action = 'MIGRATE' AND status_src <> status)),
    ('payment', 'PY07', '카드번호 마스킹',                          (SELECT count(*) FROM s_payment WHERE action = 'MIGRATE' AND pay_method = '카드' AND card_no IS NOT NULL)),
    ('payment', 'PY08', '카드 외 결제의 카드번호 제거',              (SELECT count(*) FROM s_payment WHERE action = 'MIGRATE' AND pay_method <> '카드' AND card_no IS NOT NULL))
) v(t, r, d, n);


-- ============================================================================
-- 9. 배송 (행 단위: 배송 기록에 문제가 있어도 주문은 이관하고 배송 행만 보류)
-- ============================================================================
CREATE TEMP TABLE s_delivery ON COMMIT DROP AS
SELECT d.ctid AS src_ctid, d.delivery_id, d.order_id,
       CASE d.courier WHEN 'CJ' THEN 'CJ' WHEN 'CJ대한통운' THEN 'CJ' WHEN '롯데택배' THEN 'LOTTE'      -- [D06]
                      WHEN '한진택배' THEN 'HANJIN' WHEN '우체국' THEN 'EPOST' WHEN '로젠' THEN 'LOGEN'
                      WHEN '쿠팡' THEN 'COUPANG' END                  AS courier_code,
       d.courier AS courier_src,
       btrim(d.tracking_no)                                            AS tracking_no,
       d.status                                                        AS status_src,
       d.ship_date AS ship_src, d.arrive_date AS arrive_src,
       pg_temp.mig_date(d.ship_date)                                   AS shipped_at,  -- [D14]
       pg_temp.mig_date(d.arrive_date)                                 AS arrived_at,
       'MIGRATE'::text AS action, '{}'::text[] AS reasons
FROM techmarket.delivery d;

UPDATE s_delivery SET reasons = array_append(reasons, '[D01] delivery_id 중복')
WHERE delivery_id IN (SELECT delivery_id FROM s_delivery GROUP BY 1 HAVING count(*) > 1);
UPDATE s_delivery d SET reasons = array_append(d.reasons, '[D02] 주문 없음(고아)')
WHERE NOT EXISTS (SELECT 1 FROM s_orders o WHERE o.order_id = d.order_id);
UPDATE s_delivery d SET reasons = array_append(d.reasons, '주문 보류에 따름')
WHERE EXISTS (SELECT 1 FROM s_orders o WHERE o.order_id = d.order_id AND o.action = 'HOLD');
UPDATE s_delivery SET reasons = array_append(reasons, '[D03] 한 주문에 배송 여러 건')
WHERE order_id IN (SELECT order_id FROM s_delivery GROUP BY 1 HAVING count(*) > 1);
UPDATE s_delivery d SET reasons = array_append(d.reasons, '[D04] 다른 주문과 송장번호 중복')
WHERE EXISTS (SELECT 1 FROM s_delivery x WHERE x.tracking_no = d.tracking_no AND x.order_id <> d.order_id);
UPDATE s_delivery SET reasons = array_append(reasons, '[D06] 택배사 해석 불가') WHERE courier_code IS NULL;
UPDATE s_delivery SET reasons = array_append(reasons, '[D14] 발송일 해석 불가') WHERE shipped_at IS NULL;
UPDATE s_delivery SET reasons = array_append(reasons, '[D14] 도착일 해석 불가') WHERE arrive_src IS NOT NULL AND arrived_at IS NULL;
UPDATE s_delivery SET reasons = array_append(reasons, '[D07] 도착일 < 발송일') WHERE arrived_at < shipped_at;
UPDATE s_delivery SET reasons = array_append(reasons, '[D11] 도착일이 미래') WHERE arrived_at > CURRENT_DATE;
UPDATE s_delivery SET reasons = array_append(reasons, '[D05] 발송일이 미래') WHERE shipped_at > CURRENT_DATE;
UPDATE s_delivery d SET reasons = array_append(d.reasons, '[D10] 발송일 < 주문일')
FROM s_orders o WHERE o.order_id = d.order_id AND o.action = 'MIGRATE'
  AND d.shipped_at < (o.order_at AT TIME ZONE 'Asia/Seoul')::date;
UPDATE s_delivery d SET reasons = array_append(d.reasons, '[D12] 취소 주문의 배송')
FROM s_orders o WHERE o.order_id = d.order_id AND o.action = 'MIGRATE' AND o.status = '취소';
UPDATE s_delivery d SET reasons = array_append(d.reasons, '[D13] 완료 결제 없는 주문의 발송')
WHERE NOT EXISTS (SELECT 1 FROM s_payment p WHERE p.order_id = d.order_id AND p.action = 'MIGRATE' AND p.status = '완료');
UPDATE s_delivery SET action = 'HOLD' WHERE cardinality(reasons) > 0;

INSERT INTO hold_delivery
SELECT t.*, array_to_string(s.reasons, ', ')
FROM techmarket.delivery t JOIN s_delivery s ON s.src_ctid = t.ctid WHERE s.action = 'HOLD';

-- [D08][D09] 배송 상태는 날짜로 결정: 반송은 유지, 도착일이 있으면 배송완료, 없으면 배송중
INSERT INTO delivery (delivery_id, order_id, courier_code, tracking_no, status, shipped_at, arrived_at)
OVERRIDING SYSTEM VALUE
SELECT delivery_id, order_id, courier_code, tracking_no,
       CASE WHEN status_src = '반송' THEN '반송'
            WHEN arrived_at IS NOT NULL THEN '배송완료'
            ELSE '배송중' END,
       shipped_at, arrived_at
FROM s_delivery WHERE action = 'MIGRATE';

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT 'delivery', '고침', r, d, n FROM (VALUES
    ('D06', '택배사 코드화(CJ·CJ대한통운 → CJ 등)', (SELECT count(*) FROM s_delivery WHERE action = 'MIGRATE')),
    ('D14', '배송 날짜 형식 정규화',               (SELECT count(*) FROM s_delivery WHERE action = 'MIGRATE' AND (ship_src !~ '^\d{4}-\d{2}-\d{2}$' OR arrive_src !~ '^\d{4}-\d{2}-\d{2}$'))),
    ('D05', '상태 표기 통일 및 날짜 기준 재계산(DELIVERED/완료/배송준비 등)', (SELECT count(*) FROM delivery d JOIN s_delivery s ON s.delivery_id = d.delivery_id AND s.action = 'MIGRATE' WHERE d.status <> s.status_src)),
    ('O03', '배송의 받는 사람·주소 컬럼 제거(주문 배송지 사용) - 주문과 값이 달랐던 행', (SELECT count(*) FROM techmarket.delivery t JOIN s_delivery s ON s.src_ctid = t.ctid AND s.action = 'MIGRATE' JOIN techmarket.orders o ON o.order_id = t.order_id WHERE t.address IS DISTINCT FROM o.ship_address OR t.receiver IS DISTINCT FROM o.member_name))
) v(r, d, n);


-- ============================================================================
-- 10. 리뷰 (행 단위)
-- ============================================================================
CREATE TEMP TABLE s_review ON COMMIT DROP AS
SELECT r.ctid AS src_ctid, r.review_id, r.member_id, r.product_id, r.rating, r.content,
       r.write_date AS written_src,
       pg_temp.mig_ts(r.write_date) AS written_at,                                      -- [R10]
       NULL::bigint AS detail_id,
       'MIGRATE'::text AS action, '{}'::text[] AS reasons
FROM techmarket.review r;

-- 삭제: 규칙상 존재할 수 없고 복구 근거가 없는 리뷰
UPDATE s_review r SET action = 'DROP', reasons = array_append(r.reasons, '[R05] 존재하지 않는 회원·상품')
WHERE NOT EXISTS (SELECT 1 FROM s_member m WHERE m.member_id = r.member_id)
   OR NOT EXISTS (SELECT 1 FROM s_product p WHERE p.product_id = r.product_id);
UPDATE s_review r SET action = 'DROP', reasons = array_append(r.reasons, '[R03] 구매 이력 없음')
WHERE action = 'MIGRATE'
  AND NOT EXISTS (SELECT 1 FROM s_orders o JOIN s_detail d ON d.order_id = o.order_id
                  WHERE o.member_id = r.member_id AND d.product_id = r.product_id
                    AND o.status IS DISTINCT FROM '취소');
UPDATE s_review SET action = 'DROP', reasons = array_append(reasons, '[R07] 내용 없음')
WHERE action = 'MIGRATE' AND (content IS NULL OR btrim(content) = '');

-- 보류: 사람이 판단해야 하는 리뷰
UPDATE s_review SET reasons = array_append(reasons, '[R01] review_id 중복')
WHERE action = 'MIGRATE' AND review_id IN (SELECT review_id FROM s_review GROUP BY 1 HAVING count(*) > 1);
UPDATE s_review SET reasons = array_append(reasons, '[R02] 평점 범위 밖(척도 확인 필요)')
WHERE action = 'MIGRATE' AND (rating IS NULL OR rating NOT BETWEEN 1 AND 5);
UPDATE s_review SET reasons = array_append(reasons, '[R10] 작성일 해석 불가') WHERE action = 'MIGRATE' AND written_at IS NULL;
UPDATE s_review SET reasons = array_append(reasons, '[R08] 작성일이 미래') WHERE action = 'MIGRATE' AND written_at > now();

-- 구매 건(주문상세) 연결: 작성일 이전의 가장 최근 이관 구매 건
UPDATE s_review r SET detail_id = x.detail_id
FROM (SELECT DISTINCT ON (r2.src_ctid) r2.src_ctid, d.detail_id
      FROM s_review r2
      JOIN s_orders o ON o.member_id = r2.member_id AND o.action = 'MIGRATE' AND o.status <> '취소'
      JOIN s_detail d ON d.order_id = o.order_id AND d.product_id = r2.product_id AND d.action = 'MIGRATE'
      WHERE r2.action = 'MIGRATE' AND cardinality(r2.reasons) = 0 AND o.order_at <= r2.written_at
      ORDER BY r2.src_ctid, o.order_at DESC) x
WHERE x.src_ctid = r.src_ctid;

UPDATE s_review r SET reasons = array_append(r.reasons,
    CASE WHEN EXISTS (SELECT 1 FROM s_orders o JOIN s_detail d ON d.order_id = o.order_id
                      WHERE o.member_id = r.member_id AND d.product_id = r.product_id
                        AND o.action = 'MIGRATE' AND o.status <> '취소' AND d.action = 'MIGRATE')
         THEN '[R09] 작성일이 구매(주문)일보다 빠름'
         ELSE '구매 주문 보류에 따름' END)
WHERE action = 'MIGRATE' AND cardinality(reasons) = 0 AND detail_id IS NULL;

-- [R04] 같은 구매 건에 리뷰가 여럿이면 가장 먼저 쓴 리뷰만 이관, 나머지는 삭제
UPDATE s_review r SET action = 'DROP', reasons = array_append(r.reasons, '[R04] 같은 구매 건의 중복 리뷰')
FROM (SELECT src_ctid, row_number() OVER (PARTITION BY detail_id ORDER BY written_at, review_id) AS rn
      FROM s_review WHERE detail_id IS NOT NULL AND action = 'MIGRATE' AND cardinality(reasons) = 0) x
WHERE x.src_ctid = r.src_ctid AND x.rn > 1;

UPDATE s_review SET action = 'HOLD' WHERE action = 'MIGRATE' AND cardinality(reasons) > 0;

INSERT INTO hold_review
SELECT t.*, array_to_string(s.reasons, ', ')
FROM techmarket.review t JOIN s_review s ON s.src_ctid = t.ctid WHERE s.action = 'HOLD';

INSERT INTO review (review_id, detail_id, rating, content, written_at)
OVERRIDING SYSTEM VALUE
SELECT review_id, detail_id, rating, btrim(content), written_at
FROM s_review WHERE action = 'MIGRATE';

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT 'review', '고침', r, d, n FROM (VALUES
    ('R03', '회원·상품 대신 구매 건(주문상세)에 연결',      (SELECT count(*) FROM s_review WHERE action = 'MIGRATE')),
    ('R06', '작성자명 컬럼 제거(회원 정보에서 조회)',        (SELECT count(*) FROM s_review WHERE action = 'MIGRATE')),
    ('R10', '작성일 형식 정규화',                            (SELECT count(*) FROM s_review WHERE action = 'MIGRATE' AND written_src !~ '^\d{4}-\d{2}-\d{2}$'))
) v(r, d, n);


-- ============================================================================
-- 11. 장바구니 (보류 없음: 고치거나 삭제)
-- ============================================================================
CREATE TEMP TABLE s_cart ON COMMIT DROP AS
SELECT c.member_id, c.product_id, c.qty, c.add_date,
       pg_temp.mig_ts(c.add_date) AS added_at,                                     -- [CA06]
       'MIGRATE'::text AS action, '{}'::text[] AS reasons
FROM techmarket.cart c;

UPDATE s_cart c SET action = 'DROP', reasons = array_append(c.reasons, '[CA03] 존재하지 않는 회원')
WHERE NOT EXISTS (SELECT 1 FROM s_member m WHERE m.member_id = c.member_id);
UPDATE s_cart c SET action = 'DROP', reasons = array_append(c.reasons, '보류 회원의 장바구니')
WHERE action = 'MIGRATE' AND EXISTS (SELECT 1 FROM s_member m WHERE m.member_id = c.member_id AND m.action = 'HOLD');
UPDATE s_cart c SET action = 'DROP', reasons = array_append(c.reasons, '[CA05] 탈퇴 회원의 장바구니')
WHERE action = 'MIGRATE' AND EXISTS (SELECT 1 FROM s_member m WHERE m.member_id = c.member_id AND m.is_deleted);
UPDATE s_cart c SET action = 'DROP', reasons = array_append(c.reasons, '[CA04] 존재하지 않는 상품')
WHERE action = 'MIGRATE' AND NOT EXISTS (SELECT 1 FROM s_product p WHERE p.product_id = c.product_id);
UPDATE s_cart SET action = 'DROP', reasons = array_append(reasons, '[CA02] 수량 0 이하')
WHERE action = 'MIGRATE' AND (qty IS NULL OR qty <= 0);

-- [CA01] 같은 회원·상품 중복 행은 수량을 합쳐 1행으로(담은 날짜는 가장 이른 날)
INSERT INTO cart (member_id, product_id, qty, added_at)
SELECT member_id, product_id, sum(qty), coalesce(min(added_at), now())
FROM s_cart WHERE action = 'MIGRATE'
GROUP BY member_id, product_id;

INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT 'cart', '고침', r, d, n FROM (VALUES
    ('CA01', '같은 회원·상품 중복 행을 수량 합산으로 병합(줄어든 행 수)',
        (SELECT count(*) FROM s_cart WHERE action = 'MIGRATE') - (SELECT count(*) FROM cart)),
    ('CA06', '담은 날짜 형식 정규화', (SELECT count(*) FROM s_cart WHERE action = 'MIGRATE' AND add_date !~ '^\d{4}-\d{2}-\d{2}$'))
) v(r, d, n);


-- ============================================================================
-- 12. 삭제·보류 사유별 건수 기록 (행마다 첫 번째 사유 기준)
-- ============================================================================
INSERT INTO migration_log (table_name, action, rule_id, description, row_count)
SELECT tbl, act, substring(reason FROM '^\[([A-Z]+\d+)\]'), left(reason, 200), count(*)
FROM (
    SELECT 'member' AS tbl, '보류' AS act, reasons[1] AS reason FROM s_member WHERE action = 'HOLD'
    UNION ALL SELECT 'member_point', '보류', hold_reason FROM hold_member_point
    UNION ALL SELECT 'coupon', '보류', reasons[1] FROM s_coupon WHERE action = 'HOLD'
    UNION ALL SELECT 'orders', '보류', reasons[1] FROM s_orders WHERE action = 'HOLD'
    UNION ALL SELECT 'order_detail', '보류', reasons[1] FROM s_detail WHERE action = 'HOLD'
    UNION ALL SELECT 'payment', '보류', reasons[1] FROM s_payment WHERE action = 'HOLD'
    UNION ALL SELECT 'delivery', '보류', reasons[1] FROM s_delivery WHERE action = 'HOLD'
    UNION ALL SELECT 'review', CASE action WHEN 'DROP' THEN '삭제' ELSE '보류' END, reasons[1] FROM s_review WHERE action IN ('HOLD', 'DROP')
    UNION ALL SELECT 'cart', '삭제', reasons[1] FROM s_cart WHERE action = 'DROP'
) x
GROUP BY tbl, act, reason;

-- 이관 결과 건수
INSERT INTO migration_log (table_name, action, description, row_count)
SELECT t, '이관', '신규 테이블 행 수', n FROM (VALUES
    ('member',        (SELECT count(*) FROM member)),
    ('point_history', (SELECT count(*) FROM point_history)),
    ('category',      (SELECT count(*) FROM category)),
    ('product',       (SELECT count(*) FROM product)),
    ('coupon',        (SELECT count(*) FROM coupon)),
    ('member_coupon', (SELECT count(*) FROM member_coupon)),
    ('cart',          (SELECT count(*) FROM cart)),
    ('orders',        (SELECT count(*) FROM orders)),
    ('order_detail',  (SELECT count(*) FROM order_detail)),
    ('payment',       (SELECT count(*) FROM payment)),
    ('delivery',      (SELECT count(*) FROM delivery)),
    ('review',        (SELECT count(*) FROM review))
) v(t, n);


-- ============================================================================
-- 13. IDENTITY 시퀀스를 이관된 최대 ID 다음으로 맞춤
-- ============================================================================
SELECT setval(pg_get_serial_sequence('techmarket_new.' || t, c), coalesce(m, 0) + 1, false)
FROM (VALUES
    ('member', 'member_id', (SELECT max(member_id) FROM member)),
    ('point_history', 'history_id', (SELECT max(history_id) FROM point_history)),
    ('category', 'cat_id', (SELECT max(cat_id) FROM category)),
    ('product', 'product_id', (SELECT max(product_id) FROM product)),
    ('coupon', 'coupon_id', (SELECT max(coupon_id) FROM coupon)),
    ('member_coupon', 'member_coupon_id', (SELECT max(member_coupon_id) FROM member_coupon)),
    ('orders', 'order_id', (SELECT max(order_id) FROM orders)),
    ('order_detail', 'detail_id', (SELECT max(detail_id) FROM order_detail)),
    ('payment', 'pay_id', (SELECT max(pay_id) FROM payment)),
    ('delivery', 'delivery_id', (SELECT max(delivery_id) FROM delivery)),
    ('review', 'review_id', (SELECT max(review_id) FROM review))
) v(t, c, m);

-- 지연 제약 트리거(주문 총액·할인·결제 정합성)를 커밋 전에 검사해 실패 원인을 바로 드러낸다
SET CONSTRAINTS ALL IMMEDIATE;

COMMIT;
