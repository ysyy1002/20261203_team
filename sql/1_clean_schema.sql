-- ============================================================
-- clean_schema.sql — ② 정제 + ③ 정제 계층 적재 (clean 스키마)
-- ------------------------------------------------------------
-- 원본(techmarket 스키마)은 읽기만 한다. UPDATE/DELETE/ALTER 하지 않는다.
--
--   techmarket.x ──(정제 함수로 타입 변환)──▶ clean.x   원본 테이블 1개 = 정제 테이블 1개
--                                         └─▶ clean.rejected  PK/FK 를 만족할 수 없는 행 (사유와 함께 보관)
--
-- 정제 테이블의 공통 컬럼
--   src_ctid : 원본 행의 물리 위치(ctid). 원본에 PK 가 없어도 이 값으로 원본 행을 다시 찾을 수 있다.
--              예) SELECT * FROM techmarket.orders WHERE ctid = '(3,15)';
--   issues   : 이 행에서 발견한 문제 코드 목록 (problems.sql · 보고서와 같은 코드)
--   action   : 문제 코드 중 가장 무거운 처리 방향  HOLD(보류) > DROP(지움) > WARN(경고) > FIX(고침) > OK
--   is_valid : action 이 OK/FIX/WARN 이면 true → core 로 이관된다
--              false 인 행도 지우지 않고 남겨 둔다 (보류함 = action 'HOLD' 인 행 + clean.rejected)
--
-- 실행: refine.py 가 core_schema.sql, normalize.sql 과 함께 한 트랜잭션으로 실행한다.
--       단독 실행도 가능: psql -d techmarket -f sql/clean_schema.sql
-- 외부 라이브러리 없음. pgcrypto 확장(비밀번호 bcrypt 해시) 사용 — PostgreSQL 에 기본 포함
-- ============================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;   -- crypt(), gen_salt() 제공 (public 스키마에 설치됨)

DROP SCHEMA IF EXISTS clean CASCADE;       -- CASCADE : 스키마 안의 테이블·함수까지 함께 삭제 → 몇 번이든 다시 실행 가능
CREATE SCHEMA clean;


-- ============================================================
-- 1. 정제 함수 (변환에 실패하면 에러 대신 NULL)
-- ============================================================

-- ------------------------------------------------------------
-- clean.parse_ts(text) : 여러 형식의 날짜/일시 문자열 → timestamp
-- ------------------------------------------------------------
-- 원본에서 발견한 형식 8가지
--   2024-01-07            YYYY-MM-DD
--   2024/01/07            YYYY/MM/DD
--   20240107              YYYYMMDD
--   01-07-2024            MM-DD-YYYY  ('11-30-2025' 처럼 둘째 자리가 12를 넘는 값이 있어 월-일 순서로 확정)
--   24.01.07              YY.MM.DD    (연도 2자리)
--   2024-01-07 13:35:00   YYYY-MM-DD HH24:MI:SS
--   2024/01/07 13:35      YYYY/MM/DD HH24:MI
--   20240107133500        YYYYMMDDHH24MISS (14자리)
-- '미입력', '0000-00-00' 처럼 해석할 수 없는 값은 NULL.
CREATE FUNCTION clean.parse_ts(s text)
RETURNS timestamp
LANGUAGE plpgsql
IMMUTABLE              -- 같은 입력이면 항상 같은 결과라는 표시 (최적화·인덱스에 사용 가능)
AS $$
DECLARE
  v  text := btrim(s); -- btrim : 앞뒤 공백 제거
  yy int;
BEGIN
  IF v IS NULL OR v = '' THEN
    RETURN NULL;
  END IF;

  -- ~ 는 정규표현식 일치 연산자. ^ 시작, $ 끝, \d 숫자, {4} 4번 반복
  IF v ~ '^\d{14}$' THEN
    RETURN to_timestamp(v, 'YYYYMMDDHH24MISS')::timestamp;
  ELSIF v ~ '^\d{4}[-/]\d{2}[-/]\d{2}( \d{2}:\d{2}(:\d{2})?)?$' THEN
    RETURN replace(v, '/', '-')::timestamp;          -- '/' → '-' 로 바꾸면 표준 형식으로 바로 읽힘
  ELSIF v ~ '^\d{8}$' THEN
    RETURN to_timestamp(v, 'YYYYMMDD')::timestamp;
  ELSIF v ~ '^\d{2}-\d{2}-\d{4}$' THEN
    RETURN to_timestamp(v, 'MM-DD-YYYY')::timestamp;
  ELSIF v ~ '^\d{2}\.\d{2}\.\d{2}$' THEN
    -- 연도 2자리 : 26(올해)보다 크면 1900년대, 아니면 2000년대 ('60.10.28' → 1960, '25.10.30' → 2025)
    yy := split_part(v, '.', 1)::int;
    RETURN make_date(CASE WHEN yy > 26 THEN 1900 + yy ELSE 2000 + yy END,
                     split_part(v, '.', 2)::int,
                     split_part(v, '.', 3)::int)::timestamp;
  END IF;
  RETURN NULL;
EXCEPTION
  -- to_timestamp 는 '0000-00-00' 이나 13월 같은 값에 오류를 낸다 → 오류를 잡아 NULL 로
  WHEN others THEN
    RETURN NULL;
END;
$$;

CREATE FUNCTION clean.parse_date(s text)
RETURNS date LANGUAGE sql IMMUTABLE
AS $$ SELECT clean.parse_ts(s)::date $$;

-- 날짜만 있고 시각이 없는 값인가? ('2024-01-07' 같은 주문일시 → 시각 비교를 날짜 단위로 해야 함)
CREATE FUNCTION clean.is_date_only(s text)
RETURNS boolean LANGUAGE sql IMMUTABLE
AS $$ SELECT btrim(s) !~ '\d{2}:\d{2}' AND btrim(s) !~ '^\d{14}$' $$;

-- ------------------------------------------------------------
-- clean.parse_int(text) : '35,905' '1889P' '29,000원' → 정수
-- ------------------------------------------------------------
CREATE FUNCTION clean.parse_int(s text)
RETURNS bigint LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE
           WHEN s ~ '\d'
           -- regexp_replace(원본, 패턴, 바꿀값, 'g') : 'g' 는 일치하는 곳을 모두 바꾼다는 옵션
           THEN regexp_replace(s, '[^0-9-]', '', 'g')::bigint
         END
$$;

-- ------------------------------------------------------------
-- clean.norm_text(text) : 앞뒤 공백 제거, 빈 문자열 → NULL
-- ------------------------------------------------------------
CREATE FUNCTION clean.norm_text(s text)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$ SELECT nullif(btrim(s), '') $$;     -- nullif(a, b) : a = b 이면 NULL

-- ------------------------------------------------------------
-- clean.fmt_phone(text) : 전화번호 → '010-1234-5678'
-- ------------------------------------------------------------
-- member.phone 이 BIGINT 라서 맨 앞 0 이 사라진 값(1043308443)을 복원한다.
CREATE FUNCTION clean.fmt_phone(s text)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  WITH d AS (SELECT regexp_replace(s, '\D', '', 'g') AS n),          -- \D : 숫자가 아닌 글자
       p AS (SELECT CASE WHEN n ~ '^1\d{9}$' THEN '0' || n ELSE n END AS n FROM d)
  SELECT CASE WHEN n ~ '^01\d{9}$'
              THEN substr(n, 1, 3) || '-' || substr(n, 4, 4) || '-' || substr(n, 8, 4)
         END
  FROM p
$$;

-- ------------------------------------------------------------
-- 코드값 표기 통일 함수 (매핑할 수 없으면 NULL)
-- ------------------------------------------------------------
CREATE FUNCTION clean.map_grade(s text)          -- 일반 → BRONZE, 실버 → SILVER ...
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE upper(btrim(s))
           WHEN 'BRONZE' THEN 'BRONZE' WHEN '일반' THEN 'BRONZE'
           WHEN 'SILVER' THEN 'SILVER' WHEN '실버' THEN 'SILVER'
           WHEN 'GOLD'   THEN 'GOLD'   WHEN '골드' THEN 'GOLD'
           WHEN 'VIP'    THEN 'VIP'
         END
$$;

CREATE FUNCTION clean.map_deleted(s text)        -- Y/1 → 탈퇴, N/0/NULL → 정상
RETURNS boolean LANGUAGE sql IMMUTABLE
AS $$ SELECT upper(btrim(coalesce(s, 'N'))) IN ('Y', '1') $$;

CREATE FUNCTION clean.map_bool_yn(s text)        -- 카테고리 사용여부 : 1/Y/y → true, N → false
RETURNS boolean LANGUAGE sql IMMUTABLE
AS $$ SELECT CASE upper(btrim(s)) WHEN 'Y' THEN true WHEN '1' THEN true WHEN 'N' THEN false WHEN '0' THEN false END $$;

CREATE FUNCTION clean.map_product_status(s text) -- '1' 은 의미 불명 → NULL (재고로 판정)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE lower(btrim(s))
           WHEN 'sale' THEN 'ON_SALE'     WHEN '판매중' THEN 'ON_SALE'
           WHEN 'soldout' THEN 'SOLD_OUT' WHEN '품절' THEN 'SOLD_OUT'
           WHEN '중지' THEN 'STOPPED'     WHEN '판매중지' THEN 'STOPPED'
         END
$$;

-- 주문 상태 : 숫자 3/5 는 정상 흐름 순서(1 접수 2 결제 3 배송준비 4 배송중 5 배송완료 6 구매확정)로 해석.
--   DONE 은 '배송완료'(5)가 따로 있으므로 그다음 단계인 '구매확정'으로 해석 (가정 A-3)
CREATE FUNCTION clean.map_order_status(s text)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE upper(btrim(s))
           WHEN '주문완료' THEN 'ORDERED'   WHEN '주문접수' THEN 'ORDERED'
           WHEN '결제완료' THEN 'PAID'      WHEN 'PAID' THEN 'PAID'
           WHEN '배송준비' THEN 'PREPARING' WHEN '3' THEN 'PREPARING'
           WHEN '배송중'   THEN 'SHIPPING'  WHEN 'SHIPPING' THEN 'SHIPPING'
           WHEN '배송완료' THEN 'DELIVERED' WHEN '5' THEN 'DELIVERED'
           WHEN 'DONE'     THEN 'CONFIRMED' WHEN '구매확정' THEN 'CONFIRMED'
           WHEN '취소'     THEN 'CANCELLED'
           WHEN '반품'     THEN 'RETURNED'
         END
$$;

-- 상태의 정상 흐름 순서 (취소·반품은 흐름 밖이므로 NULL)
CREATE FUNCTION clean.status_step(s text)
RETURNS int LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE s WHEN 'ORDERED' THEN 1 WHEN 'PAID' THEN 2 WHEN 'PREPARING' THEN 3
                WHEN 'SHIPPING' THEN 4 WHEN 'DELIVERED' THEN 5 WHEN 'CONFIRMED' THEN 6 END
$$;

-- 결제수단 : 허용 = 카드 / 계좌이체 / 간편결제(카카오페이·네이버페이·토스)
--   무통장(입금)은 계좌이체의 한 형태로 본다 (가정 A-4). 휴대폰 결제는 허용 목록에 없음 → NULL
CREATE FUNCTION clean.map_pay_method(s text)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE lower(btrim(s))
           WHEN '카드' THEN 'CARD' WHEN 'card' THEN 'CARD'
           WHEN '계좌이체' THEN 'BANK_TRANSFER' WHEN '무통장' THEN 'BANK_TRANSFER'
           WHEN '카카오페이' THEN 'KAKAOPAY' WHEN 'kakaopay' THEN 'KAKAOPAY'
           WHEN '네이버페이' THEN 'NAVERPAY'
           WHEN '토스' THEN 'TOSSPAY'
         END
$$;

CREATE FUNCTION clean.map_pay_status(s text)     -- 완료/SUCCESS/Y → DONE
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE upper(btrim(s))
           WHEN '완료' THEN 'DONE' WHEN 'SUCCESS' THEN 'DONE' WHEN 'Y' THEN 'DONE'
           WHEN '대기' THEN 'PENDING'
           WHEN '실패' THEN 'FAILED'
           WHEN '취소' THEN 'CANCELLED'
         END
$$;

CREATE FUNCTION clean.map_courier(s text)        -- 'CJ' 는 'CJ대한통운'의 줄임말
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE btrim(s)
           WHEN 'CJ대한통운' THEN 'CJ' WHEN 'CJ' THEN 'CJ'
           WHEN '한진택배' THEN 'HANJIN'
           WHEN '롯데택배' THEN 'LOTTE'
           WHEN '로젠'     THEN 'LOGEN'
           WHEN '우체국'   THEN 'EPOST'
           WHEN '쿠팡'     THEN 'COUPANG'
         END
$$;

CREATE FUNCTION clean.map_delivery_status(s text)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE upper(btrim(s))
           WHEN '배송준비' THEN 'READY'
           WHEN '배송중' THEN 'SHIPPING'
           WHEN '배송완료' THEN 'DELIVERED' WHEN '완료' THEN 'DELIVERED' WHEN 'DELIVERED' THEN 'DELIVERED'
           WHEN '반송' THEN 'RETURNED'
         END
$$;

CREATE FUNCTION clean.map_discount_type(s text)  -- %/RATE/rate → RATE(정률), AMT/원 → AMOUNT(정액)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE upper(btrim(s))
           WHEN '%' THEN 'RATE' WHEN 'RATE' THEN 'RATE'
           WHEN 'AMT' THEN 'AMOUNT' WHEN '원' THEN 'AMOUNT'
         END
$$;

-- 판매자 같은 업체 판별 키 : 공백과 '(주)' 제거  ('테크샵 ' = '테크샵', '디지털 몰' = '디지털몰')
CREATE FUNCTION clean.seller_key(s text)
RETURNS text LANGUAGE sql IMMUTABLE
AS $$ SELECT regexp_replace(replace(s, '(주)', ''), '\s', '', 'g') $$;


-- ============================================================
-- 2. 문제 코드표 · 판정 함수 · 거부 행 보관함
-- ============================================================
-- 문제 코드마다 처리 방향을 한 번만 정의한다. 행의 action 은 이 표로 계산한다.
--   FIX  : 의미가 확실히 복원되므로 고쳐서 이관
--   WARN : 이미 끝난 거래라 바꾸지 않고 이관하되 기록
--   DROP : 업무적으로 의미 없는 행 (테스트·실패 시도·자격 없는 리뷰·장바구니 이상값) → 이관 안 함
--   HOLD : 돈·법적 기록인데 사실 확인이 필요한 행 → 이관 보류, 담당 부서 확인 후 재이관
CREATE TABLE clean.issue_rule (
  code   text PRIMARY KEY,
  tbl    text NOT NULL,
  action text NOT NULL CHECK (action IN ('FIX','WARN','DROP','HOLD')),
  title  text NOT NULL
);

INSERT INTO clean.issue_rule VALUES
-- 회원
('M1',  'member', 'FIX',  '이메일 중복 → 먼저 가입한 회원만 이메일 유지, 나머지 계정 잠금'),
('M2',  'member', 'FIX',  '이메일 형식 오류 → 이메일 비우고 계정 잠금'),
('M3',  'member', 'FIX',  '비밀번호 평문 → bcrypt 해시'),
('M4',  'member', 'FIX',  '등급 표기 통일 (빈 값은 BRONZE)'),
('M5a', 'member', 'FIX',  '포인트 문자열 → 정수'),
('M5b', 'member', 'FIX',  '포인트 음수 → 0'),
('M7',  'member', 'FIX',  '탈퇴여부 표기 통일'),
('M8',  'member', 'FIX',  '생년월일 해석 불가 → NULL'),
('M9',  'member', 'FIX',  '전화번호 앞자리 0 복원'),
-- 카테고리
('C1',  'category', 'DROP', 'cat_id 중복 행 (원래 카테고리로 병합)'),
('C2',  'category', 'FIX',  '순환 참조 해소'),
('C3',  'category', 'FIX',  '없는 부모 → 대분류'),
('C4',  'category', 'FIX',  '같은 카테고리 중복 → 병합'),
('C5',  'category', 'FIX',  '사용여부 표기 통일'),
-- 상품
('P1',  'product', 'FIX',  '정가 문자열 → 정수'),
('P2',  'product', 'FIX',  '판매가 > 정가 → 판매가를 정가로'),
('P3',  'product', 'FIX',  '판매가 0 이하 → 판매가=정가, 판매중지'),
('P4',  'product', 'FIX',  '재고 음수 → 0'),
('P5a', 'product', 'FIX',  '상태 표기 통일 / 의미불명은 재고로 판정'),
('P5b', 'product', 'FIX',  '재고 있는데 품절 → 재고 기준 재계산'),
('P6a', 'product', 'FIX',  '카테고리 이름·번호 불일치 → 이름이 실제 카테고리면 이름, 쓰레기값이면 번호 (상품명 계열 다수결로 검증)'),
('P6b', 'product', 'FIX',  '없는 cat_id → 카테고리 이름으로 재매칭'),
('P7',  'product', 'FIX',  '판매자 표기 통일'),
-- 쿠폰
('CP1', 'coupon', 'FIX',  'coupon_id 중복 → 이름 번호로 교정'),
('CP2', 'coupon', 'FIX',  '할인유형 표기 통일'),
('CP3', 'coupon', 'HOLD', '정률 할인율 범위 밖'),
('CP4', 'coupon', 'FIX',  '시작일 > 종료일 → 교환'),
('CP5', 'coupon', 'FIX',  '최소주문금액 NULL → 0'),
-- 주문
('O1',  'orders', 'HOLD', 'order_id 중복'),
('O2',  'orders', 'HOLD', '회원 없는 주문'),
('O3',  'orders', 'FIX',  '주문자명 중복저장 불일치 → 회원 기준'),
('O4',  'orders', 'FIX',  '주문일시 형식 통일'),
('O5',  'orders', 'FIX',  '주문상태 표기 통일'),
('O6',  'orders', 'HOLD', '존재하지 않는 쿠폰 사용'),
('O7a', 'orders', 'HOLD', '할인액 > 주문총액'),
('O7b', 'orders', 'HOLD', '쿠폰 없는 할인 / 음수 할인'),
('O8',  'orders', 'FIX',  '주문총액 ≠ 상품합계 → 재계산'),
('O8H', 'orders', 'HOLD', '재계산한 결제금액 ≠ 실제 결제금액 (정산 불일치)'),
('O9',  'orders', 'HOLD', '결제완료 이후 상태인데 완료된 결제 없음'),
('O10a','orders', 'WARN', '쿠폰 사용기간 밖 사용'),
('O10b','orders', 'WARN', '발급받지 않은 쿠폰 사용 → 발급 내역 복원'),
('O10c','orders', 'WARN', '최소 주문금액 미달 쿠폰 사용'),
('O11', 'orders', 'HOLD', '취소·반품인데 환불 기록 없음/부족'),
('O12', 'orders', 'HOLD', '전액 환불됐는데 주문이 정상 상태'),
('O13', 'orders', 'FIX',  '상태가 결제·배송 기록보다 뒤처짐 → 기록 기준으로 상태 보정'),
('CP3o','orders', 'HOLD', '보류된 쿠폰(할인율 범위 밖)을 쓴 주문'),
('D0',  'orders', 'HOLD', '유효한 주문 상품이 없음'),
-- 주문상품
('D1',  'order_detail', 'HOLD', '수량 0 이하 또는 999'),
('D2',  'order_detail', 'FIX',  'subtotal ≠ 단가×수량 → 단가×수량'),
('D3',  'order_detail', 'HOLD', '존재하지 않는 상품'),
('D4',  'order_detail', 'HOLD', '존재하지 않는 주문의 상세'),
('D5',  'order_detail', 'FIX',  '같은 상품 여러 줄 → 수량 합침'),
('D5H', 'order_detail', 'HOLD', '같은 상품 여러 줄인데 단가가 다름'),
-- 결제
('Y1',  'payment', 'DROP', '테스트성 데이터 (9,900원 · 2026-01-01 00:00)'),
('Y3a', 'payment', 'DROP', '실패·대기 결제 시도'),
('Y3b', 'payment', 'HOLD', '한 주문에 완료 결제 2건 이상 (이중결제 의심)'),
('Y3c', 'payment', 'DROP', '원결제 없는 취소 시도 / 0원 취소'),
('Y4a', 'payment', 'FIX',  '음수 결제 → 환불 기록'),
('Y4aH','payment', 'HOLD', '음수 결제인데 원결제 없음'),
('Y4b', 'payment', 'HOLD', '완료 결제금액 0원'),
('Y5',  'payment', 'HOLD', '결제 시각 < 주문 시각'),
('Y7a', 'payment', 'FIX',  '카드번호 전체 저장 → 끝 4자리'),
('Y7b', 'payment', 'FIX',  '카드 아닌 결제의 카드번호 삭제'),
('Y8',  'payment', 'HOLD', '허용되지 않은 결제수단 (휴대폰)'),
('Y9',  'payment', 'HOLD', '존재하지 않는 주문의 결제'),
('Y10', 'payment', 'FIX',  '취소 결제행 → 환불 기록'),
('Y11', 'payment', 'HOLD', '환불 시각 < 결제 시각'),
('Y12', 'payment', 'HOLD', '환불 합계 > 결제 금액'),
-- 배송
('S1',  'delivery', 'HOLD', '완료된 결제 없는 주문의 배송'),
('S2',  'delivery', 'HOLD', '주문 1건에 배송 여러 건'),
('S3',  'delivery', 'HOLD', '택배사 안에서 운송장 번호 중복'),
('S4',  'delivery', 'FIX',  '택배사 표기 통일'),
('S5',  'delivery', 'HOLD', '출고일 < 결제일'),
('S6',  'delivery', 'HOLD', '도착일 < 출고일'),
('S7',  'delivery', 'FIX',  '배송상태 ↔ 도착일 모순 → 날짜로 판정'),
('S8',  'delivery', 'HOLD', '존재하지 않는 주문의 배송'),
('S9',  'delivery', 'FIX',  '배송지 이중 저장 → 주문 배송지로 단일화'),
('S10', 'orders',   'HOLD', '배송완료 이후 상태인데 도착 기록 없음'),
('S11', 'orders',   'HOLD', '취소 주문인데 출고됨'),
-- 리뷰
('R1',  'review', 'HOLD', '평점 범위 밖'),
('R2',  'review', 'DROP', '구매 이력 없는 리뷰'),
('R3',  'review', 'HOLD', '배송완료 전 주문의 리뷰'),
('R4',  'review', 'FIX',  '탈퇴 회원 리뷰 → 공개 뷰에서 숨김'),
('R5',  'review', 'DROP', '주문상품보다 많은 중복 리뷰'),
('R6',  'review', 'FIX',  'review_id 중복 → 새 번호'),
('R7',  'review', 'DROP', '존재하지 않는 회원·상품의 리뷰'),
('R8',  'review', 'HOLD', '작성일이 미래'),
('R9',  'review', 'FIX',  '작성자명 중복 저장 → 회원 기준'),
('R10', 'review', 'HOLD', '구매한 주문이 보류됨'),
-- 장바구니
('K1',  'cart', 'FIX',  '같은 회원·상품 여러 줄 → 합침'),
('K2',  'cart', 'DROP', '수량 0 이하'),
('K3',  'cart', 'DROP', '비회원·없는 회원·없는 상품'),
('K4',  'cart', 'DROP', '탈퇴 회원의 장바구니'),
('K5',  'cart', 'WARN', '수량 100 이상 (이상치 의심)'),
-- 공통 : 상위 행 보류에 따른 연쇄 보류
('XO',  '*',    'HOLD', '상위 주문이 보류됨');

-- issues 배열 → 가장 무거운 action
--   array_position(배열, 값) : 배열 안의 위치 (작을수록 무거움)
CREATE FUNCTION clean.action_of(p_issues text[])
RETURNS text LANGUAGE sql STABLE
AS $$
  SELECT coalesce(
    (SELECT r.action FROM clean.issue_rule r
      WHERE r.code = ANY (p_issues)
      ORDER BY array_position(ARRAY['HOLD','DROP','WARN','FIX'], r.action)
      LIMIT 1),
    'OK')
$$;

-- PK/FK 를 만족할 수 없어 정제 테이블에 넣지 못한 원본 행 (지우지 않고 사유와 함께 보관)
--   row_data : 원본 행 전체를 JSON 으로 (to_jsonb(행))
CREATE TABLE clean.rejected (
  rejected_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  src_table   text  NOT NULL,
  src_ctid    tid   NOT NULL,
  code        text  NOT NULL REFERENCES clean.issue_rule,
  row_data    jsonb NOT NULL,
  UNIQUE (src_table, src_ctid)
);


-- ============================================================
-- 3. 회원 member
-- ============================================================
CREATE TABLE clean.member (
  member_id     integer PRIMARY KEY,
  src_ctid      tid NOT NULL UNIQUE,
  email         varchar(100),            -- 소문자·공백제거 (유일성 판단은 core 에서)
  keeps_email   boolean NOT NULL,        -- false 면 core 에서 이메일 비우고 잠금 (M1/M2)
  password_hash text NOT NULL,           -- 정제 계층부터 평문을 남기지 않는다
  name          varchar(50) NOT NULL,
  phone         varchar(13),
  birth_date    date,
  address       varchar(200),
  grade         varchar(10),             -- 표준 코드, 빈 값은 NULL
  point         bigint,                  -- 원본 숫자 그대로 (음수 포함, 보정은 core 에서)
  coupon_ids    integer[],               -- '20,53' → {20,53}
  joined_at     timestamp,
  is_withdrawn  boolean NOT NULL,
  issues        text[] NOT NULL DEFAULT '{}',
  action        text,
  is_valid      boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

INSERT INTO clean.member (member_id, src_ctid, email, keeps_email, password_hash, name, phone,
                          birth_date, address, grade, point, coupon_ids, joined_at, is_withdrawn, issues)
SELECT m.member_id,
       m.ctid,
       lower(btrim(m.email)),
       true,                                                     -- 아래 UPDATE 에서 판정
       -- crypt(평문, gen_salt('bf', 8)) : bcrypt(작업량 8) 해시. 같은 평문도 매번 다른 salt → 다른 해시
       public.crypt(m.password, public.gen_salt('bf', 8)),
       btrim(m.name),
       clean.fmt_phone(m.phone::text),
       clean.parse_date(m.birth),
       clean.norm_text(m.address),
       clean.map_grade(m.grade),
       clean.parse_int(m.point),
       -- string_to_array : '20,53' → {'20','53'},  ::int[] 로 정수 배열
       string_to_array(m.coupon_list, ',')::int[],
       clean.parse_ts(m.join_date),
       clean.map_deleted(m.is_deleted),
       -- array_remove(배열, NULL) : 조건에 안 맞아 NULL 이 된 원소를 제거 → 해당되는 코드만 남음
       array_remove(ARRAY[
         CASE WHEN m.email !~ '^[^@\s]+@[^@\s]+\.[a-z]+$' THEN 'M2' END,
         'M3',
         CASE WHEN m.grade IS NULL OR m.grade NOT IN ('BRONZE','SILVER','GOLD','VIP') THEN 'M4' END,
         CASE WHEN m.point ~ '[^0-9-]' THEN 'M5a' END,
         CASE WHEN clean.parse_int(m.point) < 0 THEN 'M5b' END,
         CASE WHEN m.is_deleted IS NULL OR m.is_deleted NOT IN ('Y','N') THEN 'M7' END,
         CASE WHEN clean.parse_date(m.birth) IS NULL THEN 'M8' END,
         CASE WHEN m.phone::text !~ '^0' THEN 'M9' END
       ], NULL)
FROM techmarket.member m;

-- M1 이메일 중복 : 같은 이메일 중 가장 먼저 가입한 회원만 유지
--   row_number() OVER (PARTITION BY 그룹 ORDER BY 순서) : 그룹 안에서 1, 2, 3 … 번호를 매기는 창 함수
UPDATE clean.member c
   SET keeps_email = false,
       issues = issues || 'M1'::text
  FROM (SELECT member_id,
               row_number() OVER (PARTITION BY email ORDER BY joined_at, member_id) AS rn,
               count(*)     OVER (PARTITION BY email) AS cnt
          FROM clean.member) d
 WHERE c.member_id = d.member_id AND d.cnt > 1 AND d.rn > 1;

UPDATE clean.member SET keeps_email = false WHERE 'M2' = ANY (issues);


-- ============================================================
-- 4. 카테고리 category
-- ============================================================
CREATE TABLE clean.category (
  cat_id        integer PRIMARY KEY,
  src_ctid      tid NOT NULL UNIQUE,
  cat_name      varchar(50) NOT NULL,
  parent_id     integer,                -- 원본 부모 (없는 부모는 NULL)
  is_active     boolean,
  merge_into    integer,                -- 다른 카테고리와 같은 것이면 그 번호 (core 에는 병합 대상만 생성)
  fixed_parent  integer,                -- 순환 등을 고친 부모 (core 에서 사용)
  issues        text[] NOT NULL DEFAULT '{}',
  action        text,
  is_valid      boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

-- cat_id 3 이 두 행 → 이름이 정상인 '노트북' 행을 남기고 '노트북(중복ID)' 행은 rejected (C1)
INSERT INTO clean.rejected (src_table, src_ctid, code, row_data)
SELECT 'category', c.ctid, 'C1', to_jsonb(c)
FROM techmarket.category c
WHERE c.cat_id IN (SELECT cat_id FROM techmarket.category GROUP BY 1 HAVING count(*) > 1)
  AND c.cat_name LIKE '%중복ID%';

INSERT INTO clean.category (cat_id, src_ctid, cat_name, parent_id, is_active, fixed_parent, issues)
SELECT c.cat_id, c.ctid, btrim(c.cat_name),
       p.cat_id,                                                -- 부모가 실제로 있을 때만
       clean.map_bool_yn(c.use_yn),
       p.cat_id,
       array_remove(ARRAY[
         CASE WHEN c.parent_id IS NOT NULL AND p.cat_id IS NULL THEN 'C3' END,
         CASE WHEN c.use_yn NOT IN ('Y','N') THEN 'C5' END
       ], NULL)
FROM techmarket.category c
LEFT JOIN (SELECT DISTINCT cat_id FROM techmarket.category) p ON p.cat_id = c.parent_id
WHERE NOT EXISTS (SELECT 1 FROM clean.rejected r WHERE r.src_table = 'category' AND r.src_ctid = c.ctid);

ALTER TABLE clean.category ADD FOREIGN KEY (parent_id) REFERENCES clean.category;

-- 병합 대상 (C4) : 이름이 같거나(공백 차이 포함) 같은 개념인 대분류
--   29 '노트북 ' → 3 '노트북',  27 '가전' → 1 '가전',  28 '디지털기기' → 2 '디지털'
-- 판단 근거가 이름이라 자동 규칙 대신 표로 명시한다 (사람이 검토한 결정).
UPDATE clean.category c
   SET merge_into = m.target, issues = issues || 'C4'::text
  FROM (VALUES (29, 3), (27, 1), (28, 2)) AS m(src, target)
 WHERE c.cat_id = m.src;

-- 순환 참조 (C2) : 3 '노트북' 의 부모가 29('노트북 ', 3 의 자식) → 29 는 3 에 병합되므로
--   3 의 올바른 부모는 rejected 된 중복 행('노트북(중복ID)')이 가리키던 2 '디지털'
UPDATE clean.category
   SET fixed_parent = 2, issues = issues || 'C2'::text
 WHERE cat_id = 3;
UPDATE clean.category SET issues = issues || 'C2'::text WHERE cat_id = 29;


-- ============================================================
-- 5. 쿠폰 coupon
-- ============================================================
CREATE TABLE clean.coupon (
  coupon_id      integer PRIMARY KEY,
  coupon_id_raw  integer NOT NULL,
  src_ctid       tid NOT NULL UNIQUE,
  coupon_name    varchar(50) NOT NULL,
  discount_type  varchar(10),
  discount_value integer,
  min_order      integer,
  valid_from     date,
  valid_to       date,
  issues         text[] NOT NULL DEFAULT '{}',
  action         text,
  is_valid       boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

INSERT INTO clean.coupon (coupon_id, coupon_id_raw, src_ctid, coupon_name, discount_type,
                          discount_value, min_order, valid_from, valid_to, issues)
SELECT CASE WHEN d.dup AND name_no <> c.coupon_id THEN name_no ELSE c.coupon_id END,   -- CP1
       c.coupon_id, c.ctid, c.coupon_name,
       clean.map_discount_type(c.discount_type),
       c.discount_rate,
       coalesce(c.min_order, 0),
       least(clean.parse_date(c.start_date), clean.parse_date(c.end_date)),      -- CP4 : 작은 날짜가 시작일
       greatest(clean.parse_date(c.start_date), clean.parse_date(c.end_date)),
       array_remove(ARRAY[
         CASE WHEN d.dup AND name_no <> c.coupon_id THEN 'CP1' END,
         CASE WHEN c.discount_type NOT IN ('RATE','AMOUNT') THEN 'CP2' END,
         CASE WHEN clean.map_discount_type(c.discount_type) = 'RATE'
               AND c.discount_rate NOT BETWEEN 1 AND 100 THEN 'CP3' END,
         CASE WHEN clean.parse_date(c.start_date) > clean.parse_date(c.end_date) THEN 'CP4' END,
         CASE WHEN c.min_order IS NULL THEN 'CP5' END
       ], NULL)
FROM techmarket.coupon c
-- 쿠폰 이름 끝의 번호('블랙프라이데이 쿠폰 25' → 25)
CROSS JOIN LATERAL (SELECT substring(c.coupon_name from '(\d+)$')::int AS name_no) n
CROSS JOIN LATERAL (SELECT (SELECT count(*) FROM techmarket.coupon x WHERE x.coupon_id = c.coupon_id) > 1 AS dup) d;
-- CROSS JOIN LATERAL (서브쿼리) : 바깥 행(c)의 값을 쓰는 계산 결과를 컬럼처럼 붙인다


-- ============================================================
-- 6. 상품 product
-- ============================================================
CREATE TABLE clean.product (
  product_id    integer PRIMARY KEY,
  src_ctid      tid NOT NULL UNIQUE,
  product_name  varchar(100) NOT NULL,
  category_id   integer REFERENCES clean.category,   -- cat_id (없으면 이름으로 재매칭)
  list_price    integer,                            -- 정가 (원본 '1,290,000원' → 1290000)
  sale_price    integer,                            -- 원본 그대로 (보정은 core 에서)
  stock         integer,                            -- 원본 그대로 (음수 포함)
  status        varchar(10),                        -- 표준 코드 ('1' 은 NULL)
  seller_name   varchar(50) NOT NULL,
  seller_key    varchar(50) NOT NULL,
  registered_at timestamp,
  issues        text[] NOT NULL DEFAULT '{}',
  action        text,
  is_valid      boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

INSERT INTO clean.product (product_id, src_ctid, product_name, category_id, list_price, sale_price,
                           stock, status, seller_name, seller_key, registered_at, issues)
SELECT p.product_id, p.ctid, btrim(p.product_name),
       coalesce(cn.cat_id, cc.cat_id),          -- 이름이 실제 카테고리면 이름 우선, 쓰레기값(PC·옷·책·전자·기타)이면 번호
       clean.parse_int(p.price), p.sale_price, p.stock,
       clean.map_product_status(p.status),
       btrim(p.seller_name), clean.seller_key(p.seller_name),
       clean.parse_ts(p.reg_date),
       array_remove(ARRAY[
         CASE WHEN p.price !~ '^\d+$' THEN 'P1' END,
         CASE WHEN p.sale_price > clean.parse_int(p.price) THEN 'P2' END,
         CASE WHEN p.sale_price <= 0 THEN 'P3' END,
         CASE WHEN p.stock < 0 THEN 'P4' END,
         CASE WHEN p.status NOT IN ('판매중','품절','판매중지') THEN 'P5a' END,
         CASE WHEN p.stock > 0 AND clean.map_product_status(p.status) = 'SOLD_OUT' THEN 'P5b' END,
         CASE WHEN cc.cat_id IS NOT NULL AND cc.cat_name <> p.category THEN 'P6a' END,
         CASE WHEN cc.cat_id IS NULL THEN 'P6b' END,
         CASE WHEN p.seller_name <> btrim(p.seller_name)
                OR clean.seller_key(p.seller_name) IN (SELECT clean.seller_key(seller_name) FROM techmarket.product
                                                       GROUP BY 1 HAVING count(DISTINCT seller_name) > 1)
              THEN 'P7' END
       ], NULL)
FROM techmarket.product p
LEFT JOIN clean.category cc ON cc.cat_id = p.cat_id
-- 이름 매칭 : 병합되지 않은 실제 카테고리 이름과 같을 때만 ('기타'는 분류 불명이라 제외)
LEFT JOIN clean.category cn ON cn.cat_name = p.category AND cn.merge_into IS NULL AND cn.cat_name <> '기타';


-- ============================================================
-- 7. 주문 orders
-- ============================================================
CREATE TABLE clean.orders (
  order_id       integer PRIMARY KEY,
  src_ctid       tid NOT NULL UNIQUE,
  member_id      integer NOT NULL REFERENCES clean.member,
  coupon_id      integer REFERENCES clean.coupon,
  ordered_at     timestamp NOT NULL,
  date_only      boolean NOT NULL,          -- 원본에 시각이 없던 주문 (비교는 날짜 단위로)
  total_price    bigint,                    -- 원본 총액
  discount       bigint,
  status         varchar(10),               -- 원본 상태(표준 코드)
  receiver_phone varchar(13),
  ship_address   varchar(200),
  -- 아래는 주문 단위 판정 결과 (8절에서 채움)
  items_total    bigint,                    -- 유효한 주문상품의 단가×수량 합계 (재계산 총액)
  status_final   varchar(10),               -- 결제·배송 기록과 맞춘 최종 상태
  issues         text[] NOT NULL DEFAULT '{}',
  action         text,
  is_valid       boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

-- PK/FK 를 만족할 수 없는 주문 → rejected (O1 중복 번호, O2 회원 없음, O6 없는 쿠폰)
INSERT INTO clean.rejected (src_table, src_ctid, code, row_data)
SELECT 'orders', o.ctid,
       CASE WHEN dup.order_id IS NOT NULL THEN 'O1'
            WHEN m.member_id IS NULL      THEN 'O2'
            ELSE 'O6' END,
       to_jsonb(o)
FROM techmarket.orders o
LEFT JOIN (SELECT order_id FROM techmarket.orders GROUP BY 1 HAVING count(*) > 1) dup USING (order_id)
LEFT JOIN clean.member m ON m.member_id = o.member_id
WHERE dup.order_id IS NOT NULL
   OR m.member_id IS NULL
   OR (o.coupon_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM clean.coupon c WHERE c.coupon_id = o.coupon_id));

INSERT INTO clean.orders (order_id, src_ctid, member_id, coupon_id, ordered_at, date_only,
                          total_price, discount, status, receiver_phone, ship_address, issues)
SELECT o.order_id, o.ctid, o.member_id, o.coupon_id,
       clean.parse_ts(o.order_date), clean.is_date_only(o.order_date),
       o.total_price, o.discount,
       clean.map_order_status(o.status),
       clean.fmt_phone(o.member_phone),
       clean.norm_text(o.ship_address),
       array_remove(ARRAY[
         CASE WHEN o.member_name <> m.name THEN 'O3' END,
         CASE WHEN o.order_date !~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$' THEN 'O4' END,
         CASE WHEN o.status NOT IN ('주문접수','결제완료','배송준비','배송중','배송완료','구매확정','취소','반품') THEN 'O5' END,
         CASE WHEN o.discount > o.total_price THEN 'O7a' END,
         CASE WHEN (o.coupon_id IS NULL AND o.discount > 0) OR o.discount < 0 THEN 'O7b' END,
         CASE WHEN 'CP3' = ANY (c.issues) THEN 'CP3o' END
       ], NULL)
FROM techmarket.orders o
JOIN clean.member m ON m.member_id = o.member_id
LEFT JOIN clean.coupon c ON c.coupon_id = o.coupon_id
WHERE NOT EXISTS (SELECT 1 FROM clean.rejected r WHERE r.src_table = 'orders' AND r.src_ctid = o.ctid);


-- ============================================================
-- 8. 주문상품 order_detail
-- ============================================================
CREATE TABLE clean.order_detail (
  detail_id     integer PRIMARY KEY,
  src_ctid      tid NOT NULL UNIQUE,
  order_id      integer NOT NULL REFERENCES clean.orders,
  product_id    integer NOT NULL REFERENCES clean.product,
  product_name  varchar(100),
  price         bigint,
  qty           integer,
  subtotal      bigint,
  merged_into   integer,                  -- D5 : 같은 주문·같은 상품의 대표 줄 번호 (자신이 대표면 NULL)
  qty_merged    integer,                  -- 대표 줄에 합친 수량
  issues        text[] NOT NULL DEFAULT '{}',
  action        text,
  is_valid      boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

-- 주문이 없거나(D4) 보류된 주문(XO), 상품이 없는(D3) 상세 → rejected
INSERT INTO clean.rejected (src_table, src_ctid, code, row_data)
SELECT 'order_detail', d.ctid,
       CASE WHEN NOT EXISTS (SELECT 1 FROM techmarket.orders o WHERE o.order_id = d.order_id) THEN 'D4'
            WHEN NOT EXISTS (SELECT 1 FROM clean.orders o WHERE o.order_id = d.order_id) THEN 'XO'
            ELSE 'D3' END,
       to_jsonb(d)
FROM techmarket.order_detail d
WHERE NOT EXISTS (SELECT 1 FROM clean.orders o WHERE o.order_id = d.order_id)
   OR NOT EXISTS (SELECT 1 FROM clean.product p WHERE p.product_id = d.product_id);

INSERT INTO clean.order_detail (detail_id, src_ctid, order_id, product_id, product_name, price, qty, subtotal, issues)
SELECT d.detail_id, d.ctid, d.order_id, d.product_id, btrim(d.product_name), d.price, d.qty, d.subtotal,
       array_remove(ARRAY[
         CASE WHEN d.qty <= 0 OR d.qty = 999 THEN 'D1' END,
         CASE WHEN d.subtotal <> d.price * d.qty THEN 'D2' END
       ], NULL)
FROM techmarket.order_detail d
WHERE NOT EXISTS (SELECT 1 FROM clean.rejected r WHERE r.src_table = 'order_detail' AND r.src_ctid = d.ctid);

-- D5 : 같은 주문에 같은 상품이 여러 줄 → 단가가 같으면 가장 작은 detail_id 줄로 수량을 합침
--   GROUP BY 로 (주문, 상품) 묶음마다 대표 줄·수량 합·단가 종류 수를 구한 뒤 각 줄에 붙인다
WITH g AS (
  SELECT order_id, product_id,
         min(detail_id)        AS keep_id,
         sum(qty)              AS qty_sum,
         count(DISTINCT price) AS n_price
    FROM clean.order_detail
   GROUP BY order_id, product_id
  HAVING count(*) > 1
)
UPDATE clean.order_detail d
   SET issues = d.issues || CASE WHEN g.n_price = 1 THEN 'D5' ELSE 'D5H' END,
       merged_into = CASE WHEN g.n_price = 1 AND d.detail_id <> g.keep_id THEN g.keep_id END,
       qty_merged  = CASE WHEN g.n_price = 1 AND d.detail_id = g.keep_id THEN g.qty_sum END
  FROM g
 WHERE d.order_id = g.order_id AND d.product_id = g.product_id;


-- ============================================================
-- 9. 결제 payment
-- ============================================================
CREATE TABLE clean.payment (
  pay_seq      integer PRIMARY KEY,       -- 원본 pay_id 가 중복이라 정제 계층의 행 번호를 PK 로 사용
  pay_id       integer,
  src_ctid     tid NOT NULL UNIQUE,
  order_id     integer NOT NULL REFERENCES clean.orders,
  method       varchar(15),               -- 표준 코드 (휴대폰은 NULL)
  method_raw   varchar(20),
  amount       bigint,
  paid_at      timestamp,
  pay_status   varchar(10),               -- DONE / PENDING / FAILED / CANCELLED
  card_last4   char(4),                   -- 카드 결제일 때만 끝 4자리
  role         varchar(10),               -- PAYMENT(원결제) / REFUND(환불) / NONE(이관 안 함)
  issues       text[] NOT NULL DEFAULT '{}',
  action       text,
  is_valid     boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

-- 주문이 없거나(Y9) 보류된 주문(XO)의 결제 → rejected
INSERT INTO clean.rejected (src_table, src_ctid, code, row_data)
SELECT 'payment', p.ctid,
       CASE WHEN EXISTS (SELECT 1 FROM techmarket.orders o WHERE o.order_id = p.order_id) THEN 'XO' ELSE 'Y9' END,
       to_jsonb(p)
FROM techmarket.payment p
WHERE NOT EXISTS (SELECT 1 FROM clean.orders o WHERE o.order_id = p.order_id);

INSERT INTO clean.payment (pay_seq, pay_id, src_ctid, order_id, method, method_raw, amount, paid_at,
                           pay_status, card_last4, role, issues)
SELECT row_number() OVER (ORDER BY p.ctid),
       p.pay_id, p.ctid, p.order_id,
       clean.map_pay_method(p.pay_method), p.pay_method,
       p.amount, clean.parse_ts(p.pay_date),
       clean.map_pay_status(p.pay_status),
       CASE WHEN clean.map_pay_method(p.pay_method) = 'CARD' THEN right(p.card_no, 4) END,
       r.role,
       array_remove(ARRAY[
         CASE WHEN is_test THEN 'Y1' END,
         CASE WHEN NOT is_test AND st IN ('FAILED','PENDING') THEN 'Y3a' END,
         CASE WHEN NOT is_test AND st = 'CANCELLED' AND p.amount = 0 THEN 'Y3c' END,
         CASE WHEN NOT is_test AND st = 'DONE' AND p.amount = 0 THEN 'Y4b' END,
         CASE WHEN NOT is_test AND st = 'DONE' AND p.amount < 0 THEN 'Y4a' END,
         CASE WHEN NOT is_test AND st = 'CANCELLED' AND p.amount <> 0 THEN 'Y10' END,
         CASE WHEN p.card_no ~ '^\d{4}-\d{4}-\d{4}-\d{4}$' THEN 'Y7a' END,
         CASE WHEN p.card_no IS NOT NULL AND clean.map_pay_method(p.pay_method) IS DISTINCT FROM 'CARD' THEN 'Y7b' END,
         CASE WHEN r.role IN ('PAYMENT','REFUND') AND clean.map_pay_method(p.pay_method) IS NULL THEN 'Y8' END
       ], NULL)
FROM techmarket.payment p
CROSS JOIN LATERAL (SELECT clean.map_pay_status(p.pay_status) AS st,
                           (p.amount = 9900 AND p.pay_date = '2026-01-01 00:00:00') AS is_test) x
CROSS JOIN LATERAL (SELECT CASE
                             WHEN x.is_test THEN 'NONE'
                             WHEN x.st = 'DONE' AND p.amount > 0 THEN 'PAYMENT'
                             WHEN x.st = 'DONE' AND p.amount < 0 THEN 'REFUND'
                             WHEN x.st = 'CANCELLED' AND p.amount <> 0 THEN 'REFUND'
                             ELSE 'NONE' END AS role) r
WHERE EXISTS (SELECT 1 FROM clean.orders o WHERE o.order_id = p.order_id);


-- ============================================================
-- 10. 배송 delivery
-- ============================================================
CREATE TABLE clean.delivery (
  delivery_id   integer PRIMARY KEY,
  src_ctid      tid NOT NULL UNIQUE,
  order_id      integer NOT NULL REFERENCES clean.orders,
  courier_code  varchar(10),
  tracking_no   varchar(30),
  receiver      varchar(50),
  address       varchar(200),
  shipped_on    date,
  delivered_on  date,
  status_raw    varchar(20),
  issues        text[] NOT NULL DEFAULT '{}',
  action        text,
  is_valid      boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

INSERT INTO clean.rejected (src_table, src_ctid, code, row_data)
SELECT 'delivery', d.ctid,
       CASE WHEN EXISTS (SELECT 1 FROM techmarket.orders o WHERE o.order_id = d.order_id) THEN 'XO' ELSE 'S8' END,
       to_jsonb(d)
FROM techmarket.delivery d
WHERE NOT EXISTS (SELECT 1 FROM clean.orders o WHERE o.order_id = d.order_id);

INSERT INTO clean.delivery (delivery_id, src_ctid, order_id, courier_code, tracking_no, receiver, address,
                            shipped_on, delivered_on, status_raw, issues)
SELECT d.delivery_id, d.ctid, d.order_id, clean.map_courier(d.courier), btrim(d.tracking_no),
       btrim(d.receiver), clean.norm_text(d.address),
       clean.parse_date(d.ship_date), clean.parse_date(d.arrive_date), d.status,
       array_remove(ARRAY[
         CASE WHEN d.courier = 'CJ' THEN 'S4' END,
         CASE WHEN clean.parse_date(d.arrive_date) < clean.parse_date(d.ship_date) THEN 'S6' END,
         CASE WHEN (clean.map_delivery_status(d.status) = 'DELIVERED') <> (d.arrive_date IS NOT NULL) THEN 'S7' END,
         CASE WHEN d.address <> o.ship_address THEN 'S9' END
       ], NULL)
FROM techmarket.delivery d
JOIN clean.orders o0 ON o0.order_id = d.order_id
JOIN techmarket.orders o ON o.ctid = o0.src_ctid;

-- S2 : 주문 1건에 배송 여러 건
UPDATE clean.delivery SET issues = issues || 'S2'::text
 WHERE order_id IN (SELECT order_id FROM clean.delivery GROUP BY 1 HAVING count(*) > 1);
-- S3 : 같은 택배사 안에서 운송장 번호 중복 (원본 전체 기준으로 판단)
UPDATE clean.delivery d SET issues = d.issues || 'S3'::text
 WHERE (d.courier_code, d.tracking_no) IN (
        SELECT clean.map_courier(courier), btrim(tracking_no) FROM techmarket.delivery
         GROUP BY 1, 2 HAVING count(*) > 1);


-- ============================================================
-- 11. 주문 단위 판정 (주문 + 주문상품 + 결제 + 배송을 한꺼번에 대조)
-- ============================================================
-- 주문 1건의 돈·배송 기록이 서로 맞는지 보고, 맞지 않으면 주문 전체를 보류한다.
-- 판정에 쓰는 값을 임시 테이블 ord 에 모은다.
--   CREATE TEMP TABLE : 이 접속(세션)에서만 보이는 임시 테이블. 접속이 끝나면 사라진다
--   (이 절 끝에서 직접 DROP 한다)

-- 11-1. 상품 합계 재계산 : 대표 줄 기준 단가 × (합친) 수량
UPDATE clean.orders o
   SET items_total = s.total
  FROM (SELECT order_id, sum(price * coalesce(qty_merged, qty)) AS total
          FROM clean.order_detail
         WHERE merged_into IS NULL
         GROUP BY order_id) s
 WHERE o.order_id = s.order_id;

-- 상품이 하나도 남지 않은 주문 (상세가 모두 rejected)
UPDATE clean.orders SET issues = issues || 'D0'::text
 WHERE NOT EXISTS (SELECT 1 FROM clean.order_detail d WHERE d.order_id = orders.order_id);

-- 상품 줄에 보류 사유(D1 수량 이상, D5H)가 있거나 상품이 rejected(D3) 된 주문 → 주문도 보류
UPDATE clean.orders o SET issues = o.issues || x.codes
  FROM (SELECT order_id, array_agg(DISTINCT code) AS codes
          FROM (SELECT order_id, unnest(issues) AS code FROM clean.order_detail
                UNION ALL
                SELECT (row_data->>'order_id')::int, code FROM clean.rejected
                 WHERE src_table = 'order_detail' AND code = 'D3') u
         WHERE code IN ('D1','D3','D5H')
         GROUP BY order_id) x
 WHERE o.order_id = x.order_id;

-- 총액이 원본과 다르면 재계산 표시(O8), 재계산 총액보다 할인이 크면 보류(O7a)
UPDATE clean.orders SET issues = issues || 'O8'::text
 WHERE items_total IS DISTINCT FROM total_price AND NOT ('O8' = ANY (issues));
UPDATE clean.orders SET issues = issues || 'O7a'::text
 WHERE discount > items_total AND NOT ('O7a' = ANY (issues));

-- 11-2. 결제 묶음 : 원결제 후보 수, 원결제, 환불 합계
DROP TABLE IF EXISTS pg_temp.ord;      -- pg_temp : 임시 테이블이 있는 스키마
CREATE TEMP TABLE ord AS
SELECT o.order_id, o.status, o.ordered_at, o.date_only, o.items_total, o.discount,
       pay.n_pay, pay.pay_seq, pay.amount AS pay_amount, pay.paid_at, pay.method,
       coalesce(rf.refund_sum, 0)  AS refund_sum,
       rf.n_refund, rf.min_refunded_at,
       coalesce(y.has_zero, false) AS has_zero_done,
       dl.n_dl, dl.shipped_on, dl.delivered_on
FROM clean.orders o
LEFT JOIN LATERAL (
  SELECT count(*) AS n_pay,
         min(pay_seq) AS pay_seq,               -- 1건일 때만 의미 있음
         min(amount)  AS amount, min(paid_at) AS paid_at, min(method) AS method
    FROM clean.payment p WHERE p.order_id = o.order_id AND p.role = 'PAYMENT') pay ON true
LEFT JOIN LATERAL (
  SELECT sum(abs(amount)) AS refund_sum, count(*) AS n_refund, min(paid_at) AS min_refunded_at
    FROM clean.payment p WHERE p.order_id = o.order_id AND p.role = 'REFUND') rf ON true
LEFT JOIN LATERAL (
  SELECT bool_or('Y4b' = ANY (issues)) AS has_zero
    FROM clean.payment p WHERE p.order_id = o.order_id) y ON true
LEFT JOIN LATERAL (
  SELECT count(*) AS n_dl, min(shipped_on) AS shipped_on, min(delivered_on) AS delivered_on
    FROM clean.delivery d WHERE d.order_id = o.order_id) dl ON true;
-- LEFT JOIN LATERAL (...) ON true : 주문마다 서브쿼리를 실행해 결과를 옆에 붙인다 (결과가 없어도 주문은 남김)

-- 11-3. 결제 판정
--   ok_pay : 원결제가 정확히 1건이고, 허용된 결제수단이고, 주문 이후에 결제됐고, 금액이 맞음
ALTER TABLE ord ADD COLUMN codes text[] DEFAULT '{}';
ALTER TABLE ord ADD COLUMN ok_pay boolean;

UPDATE ord SET codes = array_remove(ARRAY[
    CASE WHEN n_pay > 1 THEN 'Y3b' END,
    CASE WHEN n_pay = 1 AND method IS NULL THEN 'Y8' END,
    CASE WHEN n_pay = 1 AND (CASE WHEN date_only THEN paid_at::date < ordered_at::date
                                  ELSE paid_at < ordered_at END) THEN 'Y5' END,
    CASE WHEN n_pay = 1 AND pay_amount <> items_total - discount THEN 'O8H' END,
    CASE WHEN has_zero_done THEN 'Y4b' END,
    -- 환불 : 원결제 없이 음수 결제만 있으면 보류
    CASE WHEN n_pay = 0 AND EXISTS (SELECT 1 FROM clean.payment p
                                     WHERE p.order_id = ord.order_id AND 'Y4a' = ANY (p.issues)) THEN 'Y4aH' END,
    CASE WHEN n_pay = 1 AND n_refund > 0 AND min_refunded_at < paid_at THEN 'Y11' END,
    CASE WHEN n_pay = 1 AND refund_sum > pay_amount THEN 'Y12' END
  ], NULL);

UPDATE ord SET ok_pay = (n_pay = 1 AND NOT (codes && ARRAY['Y3b','Y8','Y5','O8H','Y4b','Y11','Y12']));
-- && : 두 배열에 공통 원소가 하나라도 있으면 true

-- 원결제가 없는 주문의 "취소" 결제행은 승인 취소된 시도 → 지움(Y3c)
UPDATE clean.payment p SET issues = p.issues || 'Y3c'::text, role = 'NONE'
  FROM ord
 WHERE p.order_id = ord.order_id AND ord.n_pay = 0 AND 'Y10' = ANY (p.issues);

-- 11-4. 배송 판정
UPDATE ord SET codes = codes || array_remove(ARRAY[
    CASE WHEN n_dl > 0 AND NOT coalesce(ok_pay, false) THEN 'S1' END,
    CASE WHEN n_dl > 0 AND ok_pay AND shipped_on < paid_at::date THEN 'S5' END
  ], NULL);

UPDATE clean.delivery d SET issues = d.issues || 'S1'::text
  FROM ord WHERE d.order_id = ord.order_id AND 'S1' = ANY (ord.codes);
UPDATE clean.delivery d SET issues = d.issues || 'S5'::text
  FROM ord WHERE d.order_id = ord.order_id AND 'S5' = ANY (ord.codes);

-- 배송 행의 보류 사유(S2 S3 S6)도 주문으로 올린다
UPDATE ord SET codes = ord.codes || x.codes
  FROM (SELECT order_id, array_agg(DISTINCT code) AS codes
          FROM (SELECT order_id, unnest(issues) AS code FROM clean.delivery) u
         WHERE code IN ('S2','S3','S6') GROUP BY 1) x
 WHERE ord.order_id = x.order_id;

-- 11-5. 상태 판정 : 기록(결제·출고·도착)이 말해 주는 상태 vs 원본 상태
--   증거 상태 : 도착일 → 배송완료, 출고일 → 배송중, 배송행 → 배송준비, 결제 → 결제완료, 그 외 → 주문접수
ALTER TABLE ord ADD COLUMN evidence text;
ALTER TABLE ord ADD COLUMN status_final text;

UPDATE ord SET evidence = CASE
    WHEN n_dl = 1 AND delivered_on IS NOT NULL THEN 'DELIVERED'
    WHEN n_dl = 1 AND shipped_on   IS NOT NULL THEN 'SHIPPING'
    WHEN n_dl = 1                              THEN 'PREPARING'
    WHEN ok_pay                                THEN 'PAID'
    ELSE 'ORDERED' END;

UPDATE ord SET status_final = CASE
    -- 취소·반품·구매확정·배송완료는 원본 상태를 유지 (아래에서 기록과 맞는지 검사)
    WHEN status IN ('CANCELLED','RETURNED','CONFIRMED','DELIVERED') THEN status
    -- 그 외에는 원본 상태와 증거 상태 중 더 진행된 쪽 (상태 갱신 누락 보정 = O13)
    WHEN clean.status_step(evidence) > clean.status_step(status) THEN evidence
    ELSE status END;

UPDATE ord SET codes = codes || array_remove(ARRAY[
    CASE WHEN status_final <> status THEN 'O13' END,
    -- 결제완료 이후 상태인데 유효한 원결제가 없음 ("배송완료인데 결제 없음")
    CASE WHEN status_final NOT IN ('ORDERED','CANCELLED') AND NOT coalesce(ok_pay, false) THEN 'O9' END,
    -- 배송완료·구매확정·반품인데 도착일이 없음 / 배송중인데 출고일이 없음
    CASE WHEN status_final IN ('DELIVERED','CONFIRMED','RETURNED') AND delivered_on IS NULL THEN 'S10' END,
    CASE WHEN status_final = 'SHIPPING' AND shipped_on IS NULL THEN 'S10' END,
    -- 취소인데 출고됨
    CASE WHEN status_final = 'CANCELLED' AND shipped_on IS NOT NULL THEN 'S11' END,
    -- 결제된 주문의 취소는 전액 환불, 반품은 환불 기록이 있어야 함
    CASE WHEN ok_pay AND status_final = 'CANCELLED' AND refund_sum <> pay_amount THEN 'O11' END,
    CASE WHEN ok_pay AND status_final = 'RETURNED'  AND refund_sum = 0 THEN 'O11' END,
    -- 전액 환불인데 주문이 정상 진행 상태
    CASE WHEN ok_pay AND refund_sum = pay_amount AND status_final NOT IN ('CANCELLED','RETURNED') THEN 'O12' END
  ], NULL);

-- 판정 결과를 주문에 기록 (array 의 중복 코드는 DISTINCT 로 정리)
UPDATE clean.orders o
   SET issues = ARRAY(SELECT DISTINCT unnest(o.issues || ord.codes) ORDER BY 1),
       status_final = ord.status_final
  FROM ord
 WHERE o.order_id = ord.order_id;

-- 쿠폰 경고 (이미 끝난 거래라 금액은 바꾸지 않음)
UPDATE clean.orders o
   SET issues = o.issues || array_remove(ARRAY[
         CASE WHEN o.ordered_at::date NOT BETWEEN c.valid_from AND c.valid_to THEN 'O10a' END,
         CASE WHEN NOT (o.coupon_id = ANY (coalesce(m.coupon_ids, '{}'))) THEN 'O10b' END,
         CASE WHEN o.items_total < c.min_order THEN 'O10c' END
       ], NULL)
  FROM clean.coupon c, clean.member m
 WHERE c.coupon_id = o.coupon_id AND m.member_id = o.member_id;

DROP TABLE ord;


-- ============================================================
-- 12. action 계산 + 보류 주문의 하위 행 연쇄 보류(XO)
-- ============================================================
UPDATE clean.member       SET action = clean.action_of(issues);
UPDATE clean.category     SET action = clean.action_of(issues);
UPDATE clean.coupon       SET action = clean.action_of(issues);
UPDATE clean.product      SET action = clean.action_of(issues);
UPDATE clean.orders       SET action = clean.action_of(issues);

-- 주문이 보류면, 이관될 예정이던 상세·결제·배송도 보류 (지움 대상은 그대로 지움)
UPDATE clean.order_detail d SET issues = d.issues || 'XO'::text
  FROM clean.orders o WHERE o.order_id = d.order_id AND o.action = 'HOLD';
UPDATE clean.payment p SET issues = p.issues || 'XO'::text
  FROM clean.orders o WHERE o.order_id = p.order_id AND o.action = 'HOLD' AND p.role <> 'NONE';
UPDATE clean.delivery d SET issues = d.issues || 'XO'::text
  FROM clean.orders o WHERE o.order_id = d.order_id AND o.action = 'HOLD';

UPDATE clean.order_detail SET action = clean.action_of(issues);
UPDATE clean.payment      SET action = clean.action_of(issues);
UPDATE clean.delivery     SET action = clean.action_of(issues);


-- ============================================================
-- 13. 리뷰 review
-- ============================================================
CREATE TABLE clean.review (
  review_seq       integer PRIMARY KEY,    -- 원본 review_id 가 중복이라 행 번호를 PK 로 사용
  review_id        integer,
  src_ctid         tid NOT NULL UNIQUE,
  product_id       integer NOT NULL REFERENCES clean.product,
  member_id        integer NOT NULL REFERENCES clean.member,
  rating           integer,
  content          text,
  written_on       date,
  matched_detail   integer REFERENCES clean.order_detail,   -- 이 리뷰가 붙는 주문상품 (1:1)
  issues           text[] NOT NULL DEFAULT '{}',
  action           text,
  is_valid         boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

-- 회원·상품이 없는 리뷰 → rejected (R7, 지움)
INSERT INTO clean.rejected (src_table, src_ctid, code, row_data)
SELECT 'review', r.ctid, 'R7', to_jsonb(r)
FROM techmarket.review r
WHERE NOT EXISTS (SELECT 1 FROM clean.member m WHERE m.member_id = r.member_id)
   OR NOT EXISTS (SELECT 1 FROM clean.product p WHERE p.product_id = r.product_id);

INSERT INTO clean.review (review_seq, review_id, src_ctid, product_id, member_id, rating, content, written_on, issues)
SELECT row_number() OVER (ORDER BY r.ctid), r.review_id, r.ctid, r.product_id, r.member_id,
       r.rating, clean.norm_text(r.content), clean.parse_date(r.write_date),
       array_remove(ARRAY[
         CASE WHEN r.rating NOT BETWEEN 1 AND 5 THEN 'R1' END,
         CASE WHEN m.is_withdrawn THEN 'R4' END,
         CASE WHEN r.review_id IN (SELECT review_id FROM techmarket.review GROUP BY 1 HAVING count(*) > 1) THEN 'R6' END,
         CASE WHEN clean.parse_date(r.write_date) > DATE '2026-12-03' THEN 'R8' END,
         CASE WHEN r.writer_name <> m.name THEN 'R9' END
       ], NULL)
FROM techmarket.review r
JOIN clean.member m ON m.member_id = r.member_id
WHERE NOT EXISTS (SELECT 1 FROM clean.rejected x WHERE x.src_table = 'review' AND x.src_ctid = r.ctid);

-- 리뷰 ↔ 주문상품 1:1 연결
--   후보 주문상품 : 이관되는(유효) 주문의 대표 줄, 최종 상태가 배송완료·구매확정·반품, 도착일 ≤ 작성일
--   같은 회원·상품 안에서 리뷰를 작성일 순, 주문상품을 도착일 순으로 번호 매겨 같은 번호끼리 연결
WITH cand AS (
  SELECT d.detail_id, o.member_id, d.product_id, dl.delivered_on,
         row_number() OVER (PARTITION BY o.member_id, d.product_id ORDER BY dl.delivered_on, d.detail_id) AS rn
    FROM clean.order_detail d
    JOIN clean.orders o   ON o.order_id = d.order_id
    JOIN clean.delivery dl ON dl.order_id = d.order_id
   WHERE d.merged_into IS NULL AND d.is_valid AND o.is_valid AND dl.is_valid
     AND o.status_final IN ('DELIVERED','CONFIRMED','RETURNED')
),
rv AS (
  SELECT review_seq, member_id, product_id, written_on,
         row_number() OVER (PARTITION BY member_id, product_id ORDER BY written_on, review_seq) AS rn
    FROM clean.review
   WHERE NOT (issues && ARRAY['R1','R8'])          -- 이미 보류인 리뷰는 주문상품을 차지하지 않음
)
UPDATE clean.review r
   SET matched_detail = cand.detail_id
  FROM rv JOIN cand USING (member_id, product_id, rn)
 WHERE r.review_seq = rv.review_seq
   AND cand.delivered_on <= rv.written_on;

-- 연결되지 않은 리뷰의 사유
UPDATE clean.review r
   SET issues = r.issues || CASE
       -- 이 회원이 이 상품을 산 적이 없음 (원본 전체 기준)
       WHEN NOT EXISTS (SELECT 1 FROM techmarket.orders o JOIN techmarket.order_detail d USING (order_id)
                         WHERE o.member_id = r.member_id AND d.product_id = r.product_id) THEN 'R2'
       -- 배송완료된 주문상품은 있는데 이미 다른 리뷰가 다 차지함 → 중복 리뷰
       WHEN EXISTS (SELECT 1 FROM clean.review x
                     WHERE x.member_id = r.member_id AND x.product_id = r.product_id
                       AND x.matched_detail IS NOT NULL) THEN 'R5'
       -- 산 주문이 보류됨
       WHEN NOT EXISTS (SELECT 1 FROM clean.orders o JOIN clean.order_detail d USING (order_id)
                         WHERE o.member_id = r.member_id AND d.product_id = r.product_id AND o.is_valid) THEN 'R10'
       -- 샀지만 배송완료 전에 썼음
       ELSE 'R3' END
 WHERE r.matched_detail IS NULL AND NOT (r.issues && ARRAY['R1','R8']);

UPDATE clean.review SET action = clean.action_of(issues);


-- ============================================================
-- 14. 장바구니 cart
-- ============================================================
CREATE TABLE clean.cart (
  cart_seq    integer PRIMARY KEY,
  src_ctid    tid NOT NULL UNIQUE,
  member_id   integer NOT NULL REFERENCES clean.member,
  product_id  integer NOT NULL REFERENCES clean.product,
  qty         integer,
  added_on    date,
  issues      text[] NOT NULL DEFAULT '{}',
  action      text,
  is_valid    boolean GENERATED ALWAYS AS (action IN ('OK','FIX','WARN')) STORED
);

-- 비회원·없는 회원·없는 상품 → rejected (K3, 지움)
INSERT INTO clean.rejected (src_table, src_ctid, code, row_data)
SELECT 'cart', c.ctid, 'K3', to_jsonb(c)
FROM techmarket.cart c
WHERE c.member_id IS NULL
   OR NOT EXISTS (SELECT 1 FROM clean.member m WHERE m.member_id = c.member_id)
   OR NOT EXISTS (SELECT 1 FROM clean.product p WHERE p.product_id = c.product_id);

INSERT INTO clean.cart (cart_seq, src_ctid, member_id, product_id, qty, added_on, issues)
SELECT row_number() OVER (ORDER BY c.ctid), c.ctid, c.member_id, c.product_id, c.qty,
       clean.parse_date(c.add_date),
       array_remove(ARRAY[
         CASE WHEN c.qty <= 0 THEN 'K2' END,
         CASE WHEN m.is_withdrawn THEN 'K4' END,
         CASE WHEN c.qty >= 100 THEN 'K5' END
       ], NULL)
FROM techmarket.cart c
JOIN clean.member m ON m.member_id = c.member_id
WHERE NOT EXISTS (SELECT 1 FROM clean.rejected x WHERE x.src_table = 'cart' AND x.src_ctid = c.ctid);

-- K1 : 지우지 않을 줄 중에서 같은 회원·상품이 여러 줄 (core 에서 합침)
UPDATE clean.cart c SET issues = c.issues || 'K1'::text
 WHERE NOT (issues && ARRAY['K2','K4'])
   AND (member_id, product_id) IN (SELECT member_id, product_id FROM clean.cart
                                    WHERE NOT (issues && ARRAY['K2','K4'])
                                    GROUP BY 1, 2 HAVING count(*) > 1);

UPDATE clean.cart SET action = clean.action_of(issues);


-- ============================================================
-- 15. 보류함 뷰 : 담당 부서가 확인할 목록 (clean 의 HOLD 행 + rejected 의 HOLD 행)
-- ============================================================
CREATE VIEW clean.v_hold AS
SELECT 'orders' AS src_table, src_ctid, order_id AS key, issues FROM clean.orders WHERE action = 'HOLD'
UNION ALL SELECT 'order_detail', src_ctid, detail_id, issues FROM clean.order_detail WHERE action = 'HOLD'
UNION ALL SELECT 'payment', src_ctid, pay_seq, issues FROM clean.payment WHERE action = 'HOLD'
UNION ALL SELECT 'delivery', src_ctid, delivery_id, issues FROM clean.delivery WHERE action = 'HOLD'
UNION ALL SELECT 'review', src_ctid, review_seq, issues FROM clean.review WHERE action = 'HOLD'
UNION ALL SELECT 'coupon', src_ctid, coupon_id, issues FROM clean.coupon WHERE action = 'HOLD'
UNION ALL SELECT r.src_table, r.src_ctid, NULL, ARRAY[r.code]
            FROM clean.rejected r JOIN clean.issue_rule i USING (code) WHERE i.action = 'HOLD';

-- 테이블별 처리 결과 요약 (보고서·발표용)
CREATE VIEW clean.v_summary AS
SELECT src_table, action, count(*) AS rows
FROM (
  SELECT 'member' AS src_table, action FROM clean.member
  UNION ALL SELECT 'category', action FROM clean.category
  UNION ALL SELECT 'coupon', action FROM clean.coupon
  UNION ALL SELECT 'product', action FROM clean.product
  UNION ALL SELECT 'orders', action FROM clean.orders
  UNION ALL SELECT 'order_detail', action FROM clean.order_detail
  UNION ALL SELECT 'payment', action FROM clean.payment
  UNION ALL SELECT 'delivery', action FROM clean.delivery
  UNION ALL SELECT 'review', action FROM clean.review
  UNION ALL SELECT 'cart', action FROM clean.cart
  UNION ALL SELECT r.src_table, i.action || '(rejected)' FROM clean.rejected r JOIN clean.issue_rule i USING (code)
) t
GROUP BY 1, 2;
