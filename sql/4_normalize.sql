-- ============================================================
-- normalize.sql — ④ 정규화 : clean → core (이관)
-- ------------------------------------------------------------
-- clean 스키마에서만 읽는다 (원본 techmarket 은 보지 않는다).
-- clean 에서 is_valid = true 인 행만 옮기고, "고침(FIX)" 규칙을 여기서 적용한다.
--   보류(HOLD)·지움(DROP) 행은 clean 에 그대로 남아 있다 → clean.v_hold 로 확인
--
-- 순서 : 코드표(core_schema.sql 에서 이미 생성) → 참조 테이블(카테고리·판매자·쿠폰·회원)
--        → 핵심 엔티티(상품·주문·주문상품·결제·배송) → 관계·이력(쿠폰발급·환불·상태이력·리뷰·장바구니)
--
-- 실행: refine.py 가 clean_schema.sql, core_schema.sql 과 같은 트랜잭션에서 실행
--       (주문 총액 검증 트리거가 COMMIT 시점에 동작하므로 반드시 한 트랜잭션으로 실행)
-- ============================================================

-- 이관 모드 : 새 주문용 검사(주문접수로 시작, 쿠폰 기간)를 건너뛰고 상태 이력을 직접 만든다
--   SET LOCAL : 이 트랜잭션 안에서만 유효한 설정
SET LOCAL core.migrating = 'on';


-- ============================================================
-- 1. 카테고리 : 병합 대상(merge_into)은 만들지 않고, 부모는 병합·순환 수정 결과를 따른다
-- ============================================================
-- 부모가 먼저 들어가야 depth 트리거가 부모 depth 를 읽을 수 있으므로 단계(level) 순서로 넣는다
--   WITH RECURSIVE : 대분류(level 1)에서 시작해 자식을 반복해서 찾아 내려가는 재귀 쿼리
INSERT INTO core.category (category_id, category_name, parent_id, depth, is_active)
WITH RECURSIVE src AS (
  SELECT c.cat_id, c.cat_name, c.is_active,
         coalesce(p.merge_into, c.fixed_parent) AS parent_id      -- 부모가 병합됐으면 병합 대상으로
    FROM clean.category c
    LEFT JOIN clean.category p ON p.cat_id = c.fixed_parent
   WHERE c.is_valid AND c.merge_into IS NULL
),
tree AS (
  SELECT src.*, 1 AS lvl FROM src WHERE parent_id IS NULL
  UNION ALL
  SELECT s.*, t.lvl + 1 FROM src s JOIN tree t ON s.parent_id = t.cat_id
)
SELECT cat_id, cat_name, parent_id, lvl, coalesce(is_active, true)
FROM tree
ORDER BY lvl, cat_id;

-- 번호를 직접 넣었으므로 자동 번호(identity)의 다음 값을 최댓값 뒤로 맞춘다
--   pg_get_serial_sequence : 컬럼에 연결된 시퀀스 이름,  setval : 시퀀스 현재값 설정
SELECT setval(pg_get_serial_sequence('core.category', 'category_id'), (SELECT max(category_id) FROM core.category));


-- ============================================================
-- 2. 판매자 : 같은 업체(정규화 키)는 하나로. 표시 이름은 가장 많이 쓰인 표기
-- ============================================================
INSERT INTO core.seller (seller_name)
SELECT mode() WITHIN GROUP (ORDER BY seller_name)        -- mode() : 가장 많이 나온 값 (최빈값)
FROM clean.product
WHERE is_valid
GROUP BY seller_key
ORDER BY 1;


-- ============================================================
-- 3. 상품 : 가격·재고·상태 보정 (P2 P3 P4 P5)
-- ============================================================
INSERT INTO core.product (product_id, category_id, seller_id, product_name, list_price, sale_price,
                          stock, status, registered_at)
SELECT p.product_id,
       coalesce(c.merge_into, p.category_id),                                  -- 병합된 카테고리면 병합 대상으로
       s.seller_id,
       p.product_name,
       p.list_price,
       CASE WHEN p.sale_price <= 0 OR p.sale_price > p.list_price THEN p.list_price   -- P2, P3
            ELSE p.sale_price END,
       greatest(p.stock, 0),                                                    -- P4 : 음수 → 0
       CASE WHEN p.sale_price <= 0 OR p.status = 'STOPPED' THEN 'STOPPED'      -- P3 : 가격 미정 → 판매중지
            WHEN p.stock > 0 THEN 'ON_SALE'                                     -- P5 : 재고 기준
            ELSE 'SOLD_OUT' END,
       coalesce(p.registered_at, now())
FROM clean.product p
JOIN clean.category c ON c.cat_id = p.category_id
JOIN core.seller s ON s.name_key = p.seller_key
WHERE p.is_valid;


-- ============================================================
-- 4. 쿠폰 (CP3 할인율 범위 밖은 보류라 제외)
-- ============================================================
INSERT INTO core.coupon (coupon_id, coupon_name, discount_type, discount_value, min_order_amount, valid_from, valid_to)
SELECT coupon_id, coupon_name, discount_type, discount_value, min_order, valid_from, valid_to
FROM clean.coupon
WHERE is_valid;

SELECT setval(pg_get_serial_sequence('core.coupon', 'coupon_id'), (SELECT max(coupon_id) FROM core.coupon));


-- ============================================================
-- 5. 회원 : 이메일 중복·오류 계정은 잠금, 등급 빈 값은 BRONZE
-- ============================================================
INSERT INTO core.member (member_id, email, password_hash, name, phone, birth_date, address,
                         grade_code, point_balance, status, joined_at)
SELECT member_id,
       CASE WHEN keeps_email THEN email END,
       password_hash, name, phone, birth_date, address,
       coalesce(grade, 'BRONZE'),
       0,                                      -- 잔액은 아래 포인트 이력(MIGRATION)이 들어가며 채워진다
       CASE WHEN is_withdrawn THEN 'WITHDRAWN'
            WHEN NOT keeps_email THEN 'LOCKED'
            ELSE 'ACTIVE' END,
       coalesce(joined_at, now())
FROM clean.member
WHERE is_valid;

SELECT setval(pg_get_serial_sequence('core.member', 'member_id'), (SELECT max(member_id) FROM core.member));

-- 포인트 기초잔액 : 원본 잔액을 이력 1건으로 기록 (음수는 0 으로 보정 = 이력 없음, clean.member 의 M5b 로 추적)
INSERT INTO core.point_history (member_id, change_amount, reason, memo, created_at)
SELECT member_id, point, 'MIGRATION', '기존 DB 잔액 이관', DATE '2026-12-03'
FROM clean.member
WHERE is_valid AND point > 0;


-- ============================================================
-- 6. 쿠폰 발급 (member_coupon) : 보유목록 문자열 분해 + 사용 이력으로 발급 복원
-- ============================================================
-- (1) 보유목록 '20,53' → 1장씩.  같은 번호가 두 번 적힌 경우('51,51')는 1장으로,
--     존재하지 않는 쿠폰 번호(M6b)는 core.coupon 과 JOIN 되지 않아 자동으로 빠진다
-- (2) 유효 주문이 쓴 쿠폰 : 보유목록에 있으면 그 쿠폰을 (같은 쿠폰 두 번째 사용부터는 새로) 발급 복원
-- member_coupon_id 를 미리 계산해 두고 넣어야 주문과 연결할 수 있으므로 임시 테이블을 쓴다
DROP TABLE IF EXISTS pg_temp.mc;
CREATE TEMP TABLE mc AS
WITH listed AS (
  SELECT DISTINCT m.member_id, cid AS coupon_id, m.joined_at
    FROM clean.member m
   CROSS JOIN LATERAL unnest(m.coupon_ids) AS cid            -- unnest : 배열을 행으로 펼침
    JOIN core.coupon c ON c.coupon_id = cid
   WHERE m.is_valid
),
used AS (
  SELECT o.order_id, o.member_id, o.coupon_id, o.ordered_at,
         row_number() OVER (PARTITION BY o.member_id, o.coupon_id ORDER BY o.ordered_at, o.order_id) AS rn
    FROM clean.orders o
   WHERE o.is_valid AND o.coupon_id IS NOT NULL
)
-- 보유목록 발급분 (그 쿠폰의 첫 번째 사용 주문이 있으면 연결)
SELECT l.member_id, l.coupon_id, l.joined_at AS issued_at, u.order_id,
       '이관: 보유목록' AS issue_note
  FROM listed l
  LEFT JOIN used u ON u.member_id = l.member_id AND u.coupon_id = l.coupon_id AND u.rn = 1
UNION ALL
-- 보유목록에 없거나 두 번째 이후 사용 → 사용 이력으로 발급 복원 (O10b 경고)
SELECT u.member_id, u.coupon_id, u.ordered_at, u.order_id, '이관: 사용이력으로 발급 복원'
  FROM used u
 WHERE NOT (u.rn = 1 AND EXISTS (SELECT 1 FROM listed l WHERE l.member_id = u.member_id AND l.coupon_id = u.coupon_id));

ALTER TABLE mc ADD COLUMN member_coupon_id bigint;
UPDATE mc SET member_coupon_id = x.rn
  FROM (SELECT ctid, row_number() OVER (ORDER BY issued_at, member_id, coupon_id, order_id) AS rn FROM mc) x
 WHERE mc.ctid = x.ctid;

-- GENERATED ALWAYS 컬럼에 값을 직접 넣을 때는 OVERRIDING SYSTEM VALUE 가 필요
INSERT INTO core.member_coupon (member_coupon_id, member_id, coupon_id, issued_at, issue_note)
OVERRIDING SYSTEM VALUE
SELECT member_coupon_id, member_id, coupon_id, issued_at, issue_note FROM mc;

SELECT setval(pg_get_serial_sequence('core.member_coupon', 'member_coupon_id'),
              (SELECT coalesce(max(member_coupon_id), 1) FROM core.member_coupon));


-- ============================================================
-- 7. 주문 · 주문상품
-- ============================================================
-- 수령인 : 배송 기록의 수령인 (배송 전이면 주문 회원 이름), 배송지 : 주문 때 받은 주소(S9)
INSERT INTO core.orders (order_id, member_id, member_coupon_id, ordered_at, status,
                         total_amount, discount_amount, receiver_name, receiver_phone, ship_address)
SELECT o.order_id, o.member_id, mc.member_coupon_id, o.ordered_at, o.status_final,
       o.items_total, o.discount,
       coalesce(d.receiver, m.name), o.receiver_phone, o.ship_address
FROM clean.orders o
JOIN clean.member m ON m.member_id = o.member_id
LEFT JOIN mc ON mc.order_id = o.order_id
LEFT JOIN clean.delivery d ON d.order_id = o.order_id AND d.is_valid
WHERE o.is_valid;

SELECT setval(pg_get_serial_sequence('core.orders', 'order_id'), (SELECT max(order_id) FROM core.orders));

-- 같은 상품 여러 줄(D5)은 대표 줄 하나로 (수량 합침). 단가·상품명은 주문 당시 값(스냅샷)
INSERT INTO core.order_item (order_item_id, order_id, product_id, product_name, unit_price, qty)
SELECT d.detail_id, d.order_id, d.product_id, d.product_name, d.price, coalesce(d.qty_merged, d.qty)
FROM clean.order_detail d
JOIN clean.orders o ON o.order_id = d.order_id AND o.is_valid
WHERE d.is_valid AND d.merged_into IS NULL;

SELECT setval(pg_get_serial_sequence('core.order_item', 'order_item_id'), (SELECT max(order_item_id) FROM core.order_item));


-- ============================================================
-- 8. 결제 · 환불
-- ============================================================
INSERT INTO core.payment (payment_id, order_id, method_code, amount, paid_at, card_last4)
SELECT p.pay_seq, p.order_id, p.method, p.amount, p.paid_at, p.card_last4
FROM clean.payment p
WHERE p.is_valid AND p.role = 'PAYMENT';

SELECT setval(pg_get_serial_sequence('core.payment', 'payment_id'), (SELECT max(payment_id) FROM core.payment));

-- 음수 결제(Y4a)·취소 결제행(Y10) → 환불 기록 (금액은 양수로)
INSERT INTO core.payment_refund (payment_id, amount, refunded_at, reason, note)
SELECT cp.payment_id, abs(r.amount), r.paid_at,
       CASE o.status WHEN 'CANCELLED' THEN 'CANCEL' WHEN 'RETURNED' THEN 'RETURN' ELSE 'PARTIAL' END,
       '이관: 원본 결제행 ' || r.pay_seq || ' (' || r.pay_status || ', ' || r.amount || ')'
FROM clean.payment r
JOIN core.payment cp ON cp.order_id = r.order_id
JOIN core.orders o ON o.order_id = r.order_id
WHERE r.is_valid AND r.role = 'REFUND'
ORDER BY r.paid_at;


-- ============================================================
-- 9. 배송 (상태 컬럼 없이 출고일·도착일만)
-- ============================================================
INSERT INTO core.delivery (delivery_id, order_id, courier_code, tracking_no, shipped_on, delivered_on)
SELECT d.delivery_id, d.order_id, d.courier_code, d.tracking_no, d.shipped_on, d.delivered_on
FROM clean.delivery d
JOIN core.orders o ON o.order_id = d.order_id
WHERE d.is_valid;

SELECT setval(pg_get_serial_sequence('core.delivery', 'delivery_id'), (SELECT max(delivery_id) FROM core.delivery));


-- ============================================================
-- 10. 주문 상태 이력 : 기록(주문·결제·출고·도착·환불 시각)으로 재구성
-- ============================================================
-- 원본에는 현재 상태만 있으므로, 시각이 남아 있는 사건으로 이력을 만든다.
-- 시각이 없는 단계는 추정하고 is_estimated = true 로 표시한다 (가정 A-5)
--   배송준비 : 결제 시각
--   구매확정 : 도착일 + 7일 (자동 구매확정 관행)
--   취소·반품 : 환불 시각 (환불이 없으면 주문/도착 시각)
WITH base AS (
  SELECT o.order_id, o.status, o.ordered_at, p.paid_at,
         d.shipped_on::timestamp AS shipped_at, d.delivered_on::timestamp AS delivered_at,
         (SELECT min(refunded_at) FROM core.payment_refund r WHERE r.payment_id = p.payment_id) AS refunded_at
    FROM core.orders o
    LEFT JOIN core.payment  p USING (order_id)
    LEFT JOIN core.delivery d USING (order_id)
),
ev AS (
  SELECT order_id, 1 AS seq, 'ORDERED' AS st, ordered_at AS at, false AS est FROM base
  UNION ALL
  SELECT order_id, 2, 'PAID', paid_at, false FROM base WHERE paid_at IS NOT NULL
  UNION ALL
  SELECT order_id, 3, 'PREPARING', paid_at, true FROM base
   WHERE clean.status_step(status) >= 3 OR status = 'RETURNED'
  UNION ALL
  SELECT order_id, 4, 'SHIPPING', greatest(shipped_at, paid_at), false FROM base WHERE shipped_at IS NOT NULL
  UNION ALL
  SELECT order_id, 5, 'DELIVERED', greatest(delivered_at, shipped_at, paid_at), false FROM base WHERE delivered_at IS NOT NULL
  UNION ALL
  SELECT order_id, 6, 'CONFIRMED', delivered_at + interval '7 days', true FROM base WHERE status = 'CONFIRMED'
  UNION ALL
  SELECT order_id, 9, status, coalesce(refunded_at, delivered_at, paid_at, ordered_at), refunded_at IS NULL
    FROM base WHERE status IN ('CANCELLED','RETURNED')
)
INSERT INTO core.order_status_history (order_id, from_status, to_status, changed_at, is_estimated, note)
SELECT order_id,
       lag(st) OVER (PARTITION BY order_id ORDER BY seq),     -- lag : 바로 앞 행의 값 (= 이전 상태)
       st, at, est, '이관: 기록으로 재구성'
FROM ev
ORDER BY order_id, seq;


-- ============================================================
-- 11. 리뷰 : 주문상품과 1:1 연결된 리뷰만
-- ============================================================
INSERT INTO core.review (order_item_id, member_id, product_id, rating, content, created_at)
SELECT r.matched_detail, r.member_id, r.product_id, r.rating, r.content, r.written_on
FROM clean.review r
WHERE r.is_valid AND r.matched_detail IS NOT NULL
ORDER BY r.review_seq;


-- ============================================================
-- 12. 장바구니 : 같은 회원·상품은 한 줄로 (K1)
-- ============================================================
INSERT INTO core.cart_item (member_id, product_id, qty, added_at, updated_at)
SELECT member_id, product_id, sum(qty), min(added_on), max(added_on)
FROM clean.cart
WHERE is_valid
GROUP BY member_id, product_id;

DROP TABLE mc;
