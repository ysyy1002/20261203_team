-- ============================================================
-- problems.sql — 기존 DB(techmarket) 문제점 탐지
-- ------------------------------------------------------------
-- 비즈니스 규칙 하나하나를 "위반 건수를 세는 쿼리"로 바꿔서 실행한다.
-- 결과는 audit.problem 테이블에 쌓이고, 마지막 SELECT 가 보고서 표가 된다.
--
-- 선행: sql/clean_schema.sql (clean.parse_ts 등 정제 함수)
-- 실행: psql -d techmarket -f sql/problems.sql
--
-- 컬럼 설명
--   code    : 문제 번호 (보고서·이관 로그에서 같은 번호를 쓴다)
--   tbl     : 기존 테이블
--   problem : 무엇이 잘못됐나
--   rule    : 어떤 비즈니스 규칙/설계 원칙을 어겼나
--   cnt     : 위반 건수 (행 수 기준. 그룹 기준이면 problem 에 적음)
--   action  : 이관 시 처리 방향 — 고침 / 지움 / 보류 (clean_schema.sql 에서 실제 처리)
-- ============================================================

SET search_path TO techmarket;

DROP SCHEMA IF EXISTS audit CASCADE;
CREATE SCHEMA audit;

CREATE TABLE audit.problem (
  code    text PRIMARY KEY,
  tbl     text,
  problem text,
  rule    text,
  cnt     bigint,
  action  text
);

-- 공통으로 쓰는 판정: "결제 완료"로 볼 수 있는 결제 행
--   (VIEW : 자주 쓰는 SELECT 에 이름을 붙여 테이블처럼 쓰는 것. 데이터는 복사하지 않는다)
CREATE VIEW audit.v_pay_done AS
SELECT * FROM payment WHERE clean.map_pay_status(pay_status) = 'DONE';

-- ============================================================
-- [공통] 스키마 설계 자체의 문제
-- ============================================================
INSERT INTO audit.problem
SELECT 'G1', '전체', 'PK 없는 테이블 (중복 행을 막을 수 없음)',
       '설계: 모든 테이블은 식별자(PK)가 있어야 함',
       count(*), '고침: 새 스키마에서 전 테이블 PK'
FROM information_schema.tables t
WHERE t.table_schema = 'techmarket'
  AND NOT EXISTS (SELECT 1 FROM information_schema.table_constraints c
                  WHERE c.table_schema = t.table_schema AND c.table_name = t.table_name
                    AND c.constraint_type = 'PRIMARY KEY');

INSERT INTO audit.problem
SELECT 'G2', '전체', 'FK(외래키) 제약 0개 → 고아 데이터 발생',
       '설계: 참조 무결성',
       count(*), '고침: 새 스키마에서 FK 전부 선언'
FROM information_schema.table_constraints
WHERE table_schema = 'techmarket' AND constraint_type = 'FOREIGN KEY';
-- ↑ cnt 가 0 이면 "FK 가 하나도 없다"는 뜻

INSERT INTO audit.problem
SELECT 'G3', '전체', '날짜·금액·포인트를 VARCHAR 로 저장 (형식 혼재, 계산 불가)',
       '설계: 값에 맞는 타입(date/timestamp/int)',
       count(*), '고침: 형식 해석 후 타입 변환'
FROM information_schema.columns
WHERE table_schema = 'techmarket'
  AND data_type = 'character varying'
  AND (column_name ~ '(date|price|point)$');

-- ============================================================
-- [회원] member
-- ============================================================
INSERT INTO audit.problem
SELECT 'M1', 'member', format('이메일 중복 (%s개 주소에 %s명)', count(DISTINCT e), count(*)),
       '이메일은 회원마다 하나뿐',
       count(*), '고침+잠금: 먼저 가입한 1명만 이메일 유지, 나머지는 계정 잠금(본인확인 후 재등록)'
FROM (SELECT lower(email) e FROM member) m
WHERE e IN (SELECT lower(email) FROM member GROUP BY 1 HAVING count(*) > 1);

INSERT INTO audit.problem
SELECT 'M2', 'member', '이메일 형식 오류 (@ 없음)',
       '이메일로 로그인',
       count(*), '잠금: 이메일 비우고 계정 잠금, 원본은 보류함에 보관'
FROM member WHERE email !~ '^[^@\s]+@[^@\s]+\.[a-z]+$';

INSERT INTO audit.problem
SELECT 'M3', 'member', '비밀번호 원문(평문) 저장',
       '비밀번호는 원문으로 저장하지 않는다',
       count(*), '고침: bcrypt 해시로 변환 + 전원 비밀번호 재설정 안내'
FROM member WHERE password IS NOT NULL;

INSERT INTO audit.problem
SELECT 'M4', 'member', '등급 표기 혼재 (일반/실버/골드/Gold/vip/빈값/NULL)',
       '등급은 BRONZE/SILVER/GOLD/VIP 네 가지',
       count(*), '고침: 표준 코드로 매핑, 빈값은 BRONZE → R3 에서 규칙대로 재산정'
FROM member WHERE grade IS NULL OR grade NOT IN ('BRONZE','SILVER','GOLD','VIP');

INSERT INTO audit.problem
SELECT 'M5a', 'member', '포인트가 문자열 (쉼표, P 접미사)',
       '포인트는 정수',
       count(*), '고침: 숫자만 추출'
FROM member WHERE point ~ '[^0-9-]';

INSERT INTO audit.problem
SELECT 'M5b', 'member', '포인트 음수 (-500)',
       '포인트는 0 이상',
       count(*), '고침: 0 으로 보정 (보정 대상은 clean.member 의 M5b 로 추적)'
FROM member WHERE clean.parse_int(point) < 0;

INSERT INTO audit.problem
SELECT 'M5c', 'member', '포인트 적립·사용 내역 테이블 없음 (잔액만 존재)',
       '적립·사용 내역을 추적할 수 있어야 함',
       count(*), '고침: point_history 신설, 이관 잔액을 기초잔액으로 기록'
FROM member;

INSERT INTO audit.problem
SELECT 'M6a', 'member', '보유 쿠폰을 "20,53" 처럼 콤마 문자열로 저장 (1정규형 위반)',
       '회원별로 쿠폰을 발급 (발급 단위 관리)',
       count(*), '고침: member_coupon 테이블로 분해'
FROM member WHERE coupon_list IS NOT NULL;

INSERT INTO audit.problem
SELECT 'M6b', 'member', '보유 쿠폰 목록에 존재하지 않는 쿠폰 번호',
       '참조 무결성',
       count(*), '지움: 발급 내역에서 제외'
FROM member, unnest(string_to_array(coupon_list, ',')) cid   -- unnest : 배열을 여러 행으로 펼침
WHERE cid::int NOT IN (SELECT coupon_id FROM coupon);

INSERT INTO audit.problem
SELECT 'M7', 'member', '탈퇴여부 표기 혼재 (Y/N/1/0/NULL)',
       '탈퇴 회원 로그인 차단을 판단할 수 없음',
       count(*), '고침: status(ACTIVE/LOCKED/WITHDRAWN) 로 통일'
FROM member WHERE is_deleted IS NULL OR is_deleted NOT IN ('Y','N');

INSERT INTO audit.problem
SELECT 'M8', 'member', '생년월일 해석 불가 (미입력, 0000-00-00)',
       '설계: 날짜 타입',
       count(*), '고침: NULL 처리'
FROM member WHERE clean.parse_date(birth) IS NULL;

INSERT INTO audit.problem
SELECT 'M9', 'member', '전화번호를 BIGINT 로 저장 → 맨 앞 0 손실 (1043308443)',
       '설계: 전화번호는 문자열',
       count(*), '고침: 0 복원 후 010-0000-0000 형식'
FROM member WHERE phone::text !~ '^0';

-- ============================================================
-- [카테고리] category
-- ============================================================
INSERT INTO audit.problem
SELECT 'C1', 'category', 'cat_id 중복 (PK 없음): ' || string_agg(DISTINCT cat_id::text, ','),
       '식별자 유일',
       count(*), '고침: 중복 ID 행을 원래 카테고리로 병합'
FROM category WHERE cat_id IN (SELECT cat_id FROM category GROUP BY 1 HAVING count(*) > 1);

INSERT INTO audit.problem
SELECT 'C2', 'category', '순환 참조 (서로를 부모로 지정: 3↔29)',
       '자기 자신/하위 카테고리를 부모로 둘 수 없음',
       count(*), '고침: 29("노트북 ")를 3(노트북)에 병합, 3 의 부모는 디지털(2)'
FROM category a JOIN category b ON a.parent_id = b.cat_id AND b.parent_id = a.cat_id;

INSERT INTO audit.problem
SELECT 'C3', 'category', '존재하지 않는 부모를 가리킴',
       '참조 무결성',
       count(*), '고침: 부모 없음(대분류)으로 변경'
FROM category c WHERE parent_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM category p WHERE p.cat_id = c.parent_id);

INSERT INTO audit.problem
SELECT 'C4', 'category', '같은 이름의 카테고리 중복 (가전, 노트북, 디지털/디지털기기)',
       '중복 없는 분류 체계',
       count(*), '고침: 하나로 병합, 상품의 cat_id 재지정'
FROM category c
WHERE EXISTS (SELECT 1 FROM category d
              WHERE d.ctid <> c.ctid
                AND (btrim(d.cat_name) = btrim(c.cat_name) OR d.cat_name || '기기' = c.cat_name));

INSERT INTO audit.problem
SELECT 'C5', 'category', '사용여부 표기 혼재 (1/Y/y/N)',
       '설계: boolean',
       count(*), '고침: true/false'
FROM category WHERE use_yn NOT IN ('Y','N');

-- ============================================================
-- [상품] product
-- ============================================================
INSERT INTO audit.problem
SELECT 'P1', 'product', '정가가 문자열 ("1,290,000원")',
       '설계: 금액은 정수',
       count(*), '고침: 숫자만 추출'
FROM product WHERE price !~ '^\d+$';

INSERT INTO audit.problem
SELECT 'P2', 'product', '판매가 > 정가',
       '판매가는 정가를 넘을 수 없음',
       count(*), '고침: 판매가를 정가로 낮춤(고객에게 불리하지 않게) + MD 검토 목록'
FROM product WHERE sale_price > clean.parse_int(price);

INSERT INTO audit.problem
SELECT 'P3', 'product', '판매가 0 이하',
       '판매가는 0원보다 큼',
       count(*), '고침: 판매가=정가, 상태=판매중지 (MD 가 가격 확정 후 재개)'
FROM product WHERE sale_price <= 0;

INSERT INTO audit.problem
SELECT 'P4', 'product', '재고 음수',
       '재고는 음수가 될 수 없음',
       count(*), '고침: 0 으로 보정(=품절), 재고 실사 목록'
FROM product WHERE stock < 0;

INSERT INTO audit.problem
SELECT 'P5a', 'product', '상태 표기 혼재/의미불명 (SALE, soldout, 중지, 1)',
       '상품 상태: 판매중/품절/판매중지',
       count(*), '고침: 표준 코드, "1" 은 재고로 판정'
FROM product WHERE status NOT IN ('판매중','품절','판매중지');

INSERT INTO audit.problem
SELECT 'P5b', 'product', '재고가 있는데 품절 상태',
       '재고가 0 이면 품절 (재고 기준 자동 상태)',
       count(*), '고침: 재고 기준으로 상태 재계산'
FROM product WHERE stock > 0 AND clean.map_product_status(status) = 'SOLD_OUT';

INSERT INTO audit.problem
SELECT 'P6a', 'product', '카테고리를 이름(category)과 번호(cat_id)로 이중 저장, 서로 다름',
       '상품은 하나의 카테고리에 속함 (중복 저장 금지)',
       count(*), '고침: 이름이 실제 카테고리면 이름, 쓰레기값(PC·옷·책·전자·기타)이면 번호 기준 → 이름 컬럼 삭제'
FROM product p
JOIN (SELECT DISTINCT ON (cat_id) cat_id, cat_name FROM category ORDER BY cat_id) c USING (cat_id)
WHERE btrim(c.cat_name) <> p.category;

INSERT INTO audit.problem
SELECT 'P6b', 'product', '존재하지 않는 cat_id',
       '상품은 반드시 하나의 카테고리에 속함',
       count(*), '고침: category 이름으로 재매칭 (실패 시 보류)'
FROM product p WHERE NOT EXISTS (SELECT 1 FROM category c WHERE c.cat_id = p.cat_id);

INSERT INTO audit.problem
SELECT 'P7', 'product', format('같은 업체가 여러 이름으로 등록 (%s개 표기 → %s개 업체)',
                               count(DISTINCT seller_name), count(DISTINCT clean.seller_key(seller_name))),
       '같은 업체가 여러 이름으로 등록되면 안 됨',
       count(*) FILTER (WHERE clean.seller_key(seller_name) IN
                          (SELECT clean.seller_key(seller_name) FROM product
                           GROUP BY 1 HAVING count(DISTINCT seller_name) > 1)),
       '고침: seller 테이블로 분리, 정규화 키(공백·(주) 제거) UNIQUE'
FROM product;

-- ============================================================
-- [쿠폰] coupon
-- ============================================================
INSERT INTO audit.problem
SELECT 'CP1', 'coupon', 'coupon_id 중복 (24 가 2개, 25 는 없음)',
       '식별자 유일',
       count(*), '고침: "쿠폰 25" 이름을 근거로 id 25 로 교정'
FROM coupon WHERE coupon_id IN (SELECT coupon_id FROM coupon GROUP BY 1 HAVING count(*) > 1);

INSERT INTO audit.problem
SELECT 'CP2', 'coupon', '할인유형 표기 혼재 (%, RATE, rate, AMT, 원)',
       '정률 또는 정액',
       count(*), '고침: RATE/AMOUNT'
FROM coupon WHERE discount_type NOT IN ('RATE','AMOUNT');

INSERT INTO audit.problem
SELECT 'CP3', 'coupon', '정률 할인율 범위 밖 (150%, 120%, -10%)',
       '정률은 1~100%',
       count(*), '보류: 쿠폰과 이 쿠폰을 쓴 주문 보류 (마케팅팀 확인)'
FROM coupon WHERE clean.map_discount_type(discount_type) = 'RATE' AND discount_rate NOT BETWEEN 1 AND 100;

INSERT INTO audit.problem
SELECT 'CP4', 'coupon', '시작일 > 종료일',
       '시작일 ≤ 종료일',
       count(*), '고침: 입력 순서 뒤바뀜으로 보고 교환'
FROM coupon WHERE clean.parse_date(start_date) > clean.parse_date(end_date);

INSERT INTO audit.problem
SELECT 'CP5', 'coupon', '최소주문금액 NULL',
       '조건 없음은 0 으로 명시',
       count(*), '고침: 0'
FROM coupon WHERE min_order IS NULL;

-- ============================================================
-- [주문] orders
-- ============================================================
INSERT INTO audit.problem
SELECT 'O1', 'orders', 'order_id 중복 (서로 다른 주문이 같은 번호)',
       '식별자 유일',
       count(*), '보류: 어느 주문이 진짜인지 확인 필요'
FROM orders WHERE order_id IN (SELECT order_id FROM orders GROUP BY 1 HAVING count(*) > 1);

INSERT INTO audit.problem
SELECT 'O2', 'orders', '회원 없는 주문 (member_id NULL 또는 존재하지 않는 회원)',
       '주문은 회원만 할 수 있음',
       count(*), '보류: 회원 원장 복구 필요 (주문·결제는 법정 보관 대상이라 삭제 불가)'
FROM orders o
WHERE member_id IS NULL OR NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = o.member_id);

INSERT INTO audit.problem
SELECT 'O3', 'orders', '회원 이름·전화를 주문에 중복 저장, 회원 정보와 불일치',
       '설계: 중복 저장 금지(정규화)',
       count(*), '고침: 주문자 정보는 회원 테이블 참조, 수령인 정보만 주문에 저장'
FROM orders o JOIN member m USING (member_id) WHERE o.member_name <> m.name;

INSERT INTO audit.problem
SELECT 'O4', 'orders', '주문일시 형식 4종 혼재 (시각 없는 날짜 포함)',
       '설계: timestamp',
       count(*), '고침: timestamp 변환 (날짜만 있으면 00:00)'
FROM orders WHERE order_date !~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$';

INSERT INTO audit.problem
SELECT 'O5', 'orders', '주문상태 표기 혼재 (8개 상태를 12가지로: 3, 5, DONE, PAID…) + 상태 이력 없음',
       '정해진 상태 흐름, 상태 이력이 남아야 함',
       count(*), '고침: 표준 코드 + order_status_history 생성'
FROM orders WHERE status NOT IN ('주문접수','결제완료','배송준비','배송중','배송완료','구매확정','취소','반품');

INSERT INTO audit.problem
SELECT 'O6', 'orders', '존재하지 않는 쿠폰 사용',
       '참조 무결성',
       count(*), '보류: 할인 근거 불명 (마케팅팀 확인)'
FROM orders WHERE coupon_id IS NOT NULL AND coupon_id NOT IN (SELECT coupon_id FROM coupon);

INSERT INTO audit.problem
SELECT 'O7a', 'orders', '할인액 > 주문총액',
       '할인액은 주문금액을 넘을 수 없음',
       count(*), '보류'
FROM orders WHERE discount > total_price;

INSERT INTO audit.problem
SELECT 'O7b', 'orders', '쿠폰 없이 할인액 존재 / 할인액 음수',
       '할인은 쿠폰으로만',
       count(*), '보류'
FROM orders WHERE (coupon_id IS NULL AND discount > 0) OR discount < 0;

INSERT INTO audit.problem
SELECT 'O8', 'orders', '주문총액 ≠ 주문상품 금액 합계',
       '주문 총액 = 주문 상품 금액 합계',
       count(*), '고침: 단가×수량으로 재계산 → 결제금액과 안 맞으면 보류'
FROM orders o
JOIN (SELECT order_id, sum(price * qty) s FROM order_detail GROUP BY 1) d USING (order_id)
WHERE o.total_price <> d.s;

INSERT INTO audit.problem
SELECT 'O9', 'orders', '결제완료 이후 상태(결제완료~구매확정, 반품)인데 완료된 결제가 없음',
       '"배송완료인데 결제가 없는 주문" 민원 / 결제가 끝난 주문만 배송',
       count(*), '보류: PG(결제대행사) 대사 후 재이관'
FROM orders o
WHERE clean.map_order_status(status) IN ('PAID','PREPARING','SHIPPING','DELIVERED','CONFIRMED','RETURNED')
  AND NOT EXISTS (SELECT 1 FROM audit.v_pay_done p WHERE p.order_id = o.order_id AND p.amount > 0);

INSERT INTO audit.problem
SELECT 'O10a', 'orders', '쿠폰 사용기간 밖에서 사용',
       '쿠폰 사용 기간',
       count(*), '경고: 이미 확정된 거래라 금액은 유지, 이관 로그에 기록'
FROM orders o JOIN coupon c USING (coupon_id)
WHERE clean.parse_ts(o.order_date)::date NOT BETWEEN least(clean.parse_date(c.start_date), clean.parse_date(c.end_date))
                                               AND greatest(clean.parse_date(c.start_date), clean.parse_date(c.end_date));

INSERT INTO audit.problem
SELECT 'O10b', 'orders', '발급받지 않은 쿠폰 사용 (회원 쿠폰목록에 없음)',
       '회원별로 발급한 쿠폰만 사용',
       count(*), '고침: 사용 이력으로 발급 내역 복원 + 경고'
FROM orders o JOIN member m USING (member_id)
WHERE o.coupon_id IS NOT NULL
  AND NOT (o.coupon_id::text = ANY (string_to_array(coalesce(m.coupon_list, ''), ',')));

INSERT INTO audit.problem
SELECT 'O10c', 'orders', '최소 주문금액 미달인데 쿠폰 적용',
       '최소 주문금액 조건',
       count(*), '경고'
FROM orders o JOIN coupon c USING (coupon_id) WHERE o.total_price < coalesce(c.min_order, 0);

-- ============================================================
-- [주문상품] order_detail
-- ============================================================
INSERT INTO audit.problem
SELECT 'D1', 'order_detail', '수량 0 이하 또는 999 (입력 오류)',
       '주문 1건에 상품 1개 이상 / 수량은 양수',
       count(*), '보류: 해당 주문 전체 (금액 확정 불가)'
FROM order_detail WHERE qty <= 0 OR qty = 999;

INSERT INTO audit.problem
SELECT 'D2', 'order_detail', 'subtotal ≠ price × qty',
       '주문상품 금액 = 주문시점 판매가 × 수량',
       count(*), '고침: subtotal 컬럼 삭제, 단가×수량 자동계산(GENERATED)'
FROM order_detail WHERE subtotal <> price * qty;

INSERT INTO audit.problem
SELECT 'D3', 'order_detail', '존재하지 않는 상품 (product_id 301~400, "알수없는상품")',
       '참조 무결성',
       count(*), '보류: 해당 주문 (상품 원장 복구 필요)'
FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = d.product_id);

INSERT INTO audit.problem
SELECT 'D4', 'order_detail', '존재하지 않는 주문의 상세',
       '참조 무결성',
       count(*), '보류'
FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id);

INSERT INTO audit.problem
SELECT 'D5', 'order_detail', '한 주문에 같은 상품이 여러 줄',
       '주문 상품 1개당 리뷰 1번 → 상품당 한 줄이어야 함',
       count(*), '고침: 단가 같으면 수량 합침'
FROM order_detail
WHERE (order_id, product_id) IN (SELECT order_id, product_id FROM order_detail GROUP BY 1,2 HAVING count(*) > 1);

-- ============================================================
-- [결제] payment
-- ============================================================
INSERT INTO audit.problem
SELECT 'Y1', 'payment', '테스트성 데이터 (9,900원 · 2026-01-01 00:00 · pay_id 중복 원인)',
       '운영 DB 에 테스트 데이터 금지',
       count(*), '지움'
FROM payment WHERE amount = 9900 AND pay_date = '2026-01-01 00:00:00';

INSERT INTO audit.problem
SELECT 'Y2', 'payment', 'pay_id 중복',
       '식별자 유일',
       count(*), '고침: 테스트 데이터 삭제로 해소, 새 PK 발급'
FROM payment WHERE pay_id IN (SELECT pay_id FROM payment GROUP BY 1 HAVING count(*) > 1);

INSERT INTO audit.problem
SELECT 'Y3a', 'payment', '실패·대기 결제 시도가 결제 테이블에 섞임',
       '주문 1건에 결제 1건',
       count(*), '지움: 돈이 오가지 않은 시도 (원본 스키마에 보관)'
FROM payment WHERE clean.map_pay_status(pay_status) IN ('FAILED','PENDING');

INSERT INTO audit.problem
SELECT 'Y3b', 'payment', '한 주문에 "완료" 결제가 2건 이상 (이중결제 의심) — 주문 수',
       '주문 1건에 결제 1건',
       count(*), '보류: 이중 청구 여부 확인 후 환불 처리'
FROM (SELECT order_id FROM audit.v_pay_done WHERE amount > 0
      AND NOT (amount = 9900 AND pay_date = '2026-01-01 00:00:00')
      GROUP BY 1 HAVING count(*) > 1) x;

INSERT INTO audit.problem
SELECT 'Y4a', 'payment', '결제금액 음수 (환불을 음수 결제로 기록)',
       '결제 금액은 0보다 큼 / 환불은 별도 기록',
       count(*), '고침: 원결제가 있으면 환불 테이블로, 없으면 보류'
FROM payment WHERE amount < 0;

INSERT INTO audit.problem
SELECT 'Y4b', 'payment', '결제금액 0원',
       '결제 금액은 0보다 큼',
       count(*), '완료건은 보류, 실패·대기·취소건은 지움'
FROM payment WHERE amount = 0;

INSERT INTO audit.problem
SELECT 'Y5', 'payment', '결제 시각 < 주문 시각',
       '결제 시각은 주문 시각보다 이를 수 없음',
       count(*), '보류'
FROM payment p JOIN orders o USING (order_id)
WHERE clean.parse_ts(p.pay_date) < clean.parse_ts(o.order_date);

INSERT INTO audit.problem
SELECT 'Y6', 'payment', '완료 결제금액 ≠ 주문총액 − 할인액 (2배 청구, 0원 등)',
       '결제 금액 = 주문 총액 − 할인액 ("정산 금액이 맞지 않음" 민원)',
       count(*), '보류: PG 대사'
FROM audit.v_pay_done p JOIN orders o USING (order_id)
WHERE p.amount <> o.total_price - o.discount;

INSERT INTO audit.problem
SELECT 'Y7a', 'payment', '카드번호 16자리 전체 저장',
       '카드번호 전체를 저장하지 않음',
       count(*), '고침: 끝 4자리만 남김'
FROM payment WHERE card_no ~ '^\d{4}-\d{4}-\d{4}-\d{4}$';

INSERT INTO audit.problem
SELECT 'Y7b', 'payment', '카드 결제가 아닌데 카드번호 존재',
       '데이터 정합성',
       count(*), '지움: 해당 값만 삭제'
FROM payment WHERE card_no IS NOT NULL AND clean.map_pay_method(pay_method) IS DISTINCT FROM 'CARD';

INSERT INTO audit.problem
SELECT 'Y8', 'payment', '허용되지 않은 결제수단 (휴대폰) + 표기 혼재 (카드/CARD/card, kakaopay…)',
       '결제수단: 카드/계좌이체/간편결제(카카오·네이버·토스)',
       count(*) FILTER (WHERE clean.map_pay_method(pay_method) IS NULL),
       '휴대폰 완료건 보류, 표기는 고침 (무통장 → 계좌이체)'
FROM payment;

INSERT INTO audit.problem
SELECT 'Y9', 'payment', '존재하지 않는 주문의 결제',
       '참조 무결성',
       count(*), '보류: 돈은 받았는데 주문이 없음'
FROM payment p WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = p.order_id);

-- ============================================================
-- [배송] delivery
-- ============================================================
INSERT INTO audit.problem
SELECT 'S1', 'delivery', '완료된 결제가 없는 주문에 배송 생성',
       '결제가 끝난 주문만 배송이 생긴다',
       count(*), '보류 (주문과 함께)'
FROM delivery d
WHERE NOT EXISTS (SELECT 1 FROM audit.v_pay_done p WHERE p.order_id = d.order_id AND p.amount > 0);

INSERT INTO audit.problem
SELECT 'S2', 'delivery', '주문 1건에 배송 여러 건 — 주문 수',
       '주문 1건에 배송 1건',
       count(*), '보류'
FROM (SELECT order_id FROM delivery GROUP BY 1 HAVING count(*) > 1) x;

INSERT INTO audit.problem
SELECT 'S3', 'delivery', '같은 택배사 안에서 운송장 번호 중복 — 번호 수',
       '운송장 번호는 택배사 안에서 중복 불가',
       count(*), '보류'
FROM (SELECT clean.map_courier(courier), tracking_no FROM delivery GROUP BY 1,2 HAVING count(*) > 1) x;

INSERT INTO audit.problem
SELECT 'S4', 'delivery', '택배사 표기 혼재 (CJ / CJ대한통운)',
       '택배사는 정해진 목록에서 선택',
       count(*), '고침: courier 코드 테이블'
FROM delivery WHERE courier = 'CJ';

INSERT INTO audit.problem
SELECT 'S5', 'delivery', '출고일 < 결제일',
       '출고일 ≥ 결제일',
       count(*), '보류'
FROM delivery d JOIN audit.v_pay_done p USING (order_id)
WHERE clean.parse_date(d.ship_date) < clean.parse_ts(p.pay_date)::date;

INSERT INTO audit.problem
SELECT 'S6', 'delivery', '도착일 < 출고일',
       '도착일 ≥ 출고일',
       count(*), '보류'
FROM delivery WHERE clean.parse_date(arrive_date) < clean.parse_date(ship_date);

INSERT INTO audit.problem
SELECT 'S7', 'delivery', '배송상태 ↔ 도착일 모순 (완료인데 도착일 없음 / 미완료인데 도착일 있음)',
       '설계: 같은 사실을 두 곳에 저장하지 않음',
       count(*), '고침: 상태 컬럼 삭제, 출고일·도착일로 판정'
FROM delivery
WHERE (clean.map_delivery_status(status) = 'DELIVERED') <> (arrive_date IS NOT NULL);

INSERT INTO audit.problem
SELECT 'S8', 'delivery', '존재하지 않는 주문의 배송',
       '참조 무결성',
       count(*), '보류'
FROM delivery d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id);

INSERT INTO audit.problem
SELECT 'S9', 'delivery', '배송지가 주문 배송지와 다름 (같은 정보 이중 저장)',
       '배송지는 주문할 때 받는다',
       count(*), '고침: 주문의 배송지로 단일화'
FROM delivery d JOIN orders o USING (order_id) WHERE d.address <> o.ship_address;

-- ============================================================
-- [리뷰] review
-- ============================================================
INSERT INTO audit.problem
SELECT 'R1', 'review', '평점 범위 밖 (-1, 0, 6~10)',
       '평점은 1~5 정수',
       count(*), '보류 (10점 척도인지 확인 필요)'
FROM review WHERE rating NOT BETWEEN 1 AND 5;

INSERT INTO audit.problem
SELECT 'R2', 'review', '구매 이력 없는 회원의 리뷰',
       '실제로 산 회원만 리뷰',
       count(*), '지움 (규칙상 존재할 수 없는 리뷰)'
FROM review r
WHERE NOT EXISTS (SELECT 1 FROM orders o JOIN order_detail d USING (order_id)
                  WHERE o.member_id = r.member_id AND d.product_id = r.product_id);

INSERT INTO audit.problem
SELECT 'R3', 'review', '샀지만 배송완료 전인 주문의 리뷰',
       '배송완료된 회원만 리뷰',
       count(*), '보류'
FROM review r
WHERE EXISTS (SELECT 1 FROM orders o JOIN order_detail d USING (order_id)
              WHERE o.member_id = r.member_id AND d.product_id = r.product_id)
  AND NOT EXISTS (SELECT 1 FROM orders o JOIN order_detail d USING (order_id)
                  WHERE o.member_id = r.member_id AND d.product_id = r.product_id
                    AND clean.map_order_status(o.status) IN ('DELIVERED','CONFIRMED','RETURNED'));

INSERT INTO audit.problem
SELECT 'R4', 'review', '탈퇴 회원의 리뷰가 노출됨',
       '"탈퇴 회원의 리뷰" 민원',
       count(*), '고침: 이관하되 공개 뷰에서 숨김'
FROM review r JOIN member m USING (member_id) WHERE clean.map_deleted(m.is_deleted);

INSERT INTO audit.problem
SELECT 'R5', 'review', '같은 회원이 같은 상품에 리뷰 여러 개 — 회원·상품 쌍',
       '주문 상품 1개당 1번',
       count(*), '고침: 주문상품마다 1개씩 연결, 남는 리뷰는 지움'
FROM (SELECT member_id, product_id FROM review GROUP BY 1,2 HAVING count(*) > 1) x;

INSERT INTO audit.problem
SELECT 'R6', 'review', 'review_id 중복',
       '식별자 유일',
       count(*), '고침: 새 PK 발급'
FROM review WHERE review_id IN (SELECT review_id FROM review GROUP BY 1 HAVING count(*) > 1);

INSERT INTO audit.problem
SELECT 'R7', 'review', '존재하지 않는 회원 또는 상품의 리뷰',
       '참조 무결성',
       count(*), '지움'
FROM review r
WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = r.member_id)
   OR NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = r.product_id);

INSERT INTO audit.problem
SELECT 'R8', 'review', '작성일이 미래 (기준일 2026-12-03 이후)',
       '데이터 정합성',
       count(*), '보류'
FROM review WHERE clean.parse_date(write_date) > DATE '2026-12-03';

INSERT INTO audit.problem
SELECT 'R9', 'review', '작성자명을 리뷰에 중복 저장, 회원 이름과 불일치',
       '설계: 중복 저장 금지',
       count(*), '고침: 컬럼 삭제 (회원 테이블 참조)'
FROM review r JOIN member m USING (member_id) WHERE r.writer_name <> m.name;

-- ============================================================
-- [장바구니] cart
-- ============================================================
INSERT INTO audit.problem
SELECT 'K1', 'cart', '같은 회원·상품이 여러 줄 (PK 없음)',
       '같은 상품은 한 줄로 합치고 수량만 변경',
       count(*), '고침: 수량 합치고 담은 날짜는 가장 이른 날'
FROM cart WHERE (member_id, product_id) IN (SELECT member_id, product_id FROM cart GROUP BY 1,2 HAVING count(*) > 1);

INSERT INTO audit.problem
SELECT 'K2', 'cart', '수량 0 이하',
       '수량은 1 이상',
       count(*), '지움'
FROM cart WHERE qty <= 0;

INSERT INTO audit.problem
SELECT 'K3', 'cart', '비회원(member_id NULL)·없는 회원·없는 상품',
       '회원만 장바구니 사용 / 참조 무결성',
       count(*), '지움'
FROM cart c
WHERE member_id IS NULL
   OR NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = c.member_id)
   OR NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = c.product_id);

INSERT INTO audit.problem
SELECT 'K4', 'cart', '탈퇴 회원의 장바구니',
       '탈퇴 회원은 로그인 불가 → 장바구니 무의미',
       count(*), '지움'
FROM cart c JOIN member m USING (member_id) WHERE clean.map_deleted(m.is_deleted);

-- ============================================================
-- 결과 출력 (보고서 표)
-- ============================================================
SELECT code, tbl, problem, cnt, action
FROM audit.problem
-- 정렬: 영문 접두어(테이블 순서) → 번호(숫자로) → 코드
--   array_position(배열, 값) : 배열에서 값의 위치(1부터)
--   substring(code from '정규식') : 정규식과 일치하는 부분만 꺼냄
ORDER BY array_position(ARRAY['G','M','C','P','CP','O','D','Y','S','R','K'],
                        substring(code from '^[A-Z]+')),
         substring(code from '\d+')::int,
         code;
