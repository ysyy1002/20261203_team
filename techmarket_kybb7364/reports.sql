-- ============================================================================
-- TechMarket 필수 조회 리포트 R1~R7 (techmarket_new 스키마, SELECT 전용)
-- ----------------------------------------------------------------------------
-- 공통 기준 (각 쿼리의 params CTE에서 바꿀 수 있다)
--   기준일          : 2026-12-03 (한국 시각, Asia/Seoul)
--   결제완료        : payment.status = '완료' 인 결제
--   매출 포함 주문  : 완료 결제가 있는 주문. 단 주문 상태가 '취소'·'반품'이면 차감(R1) 또는 제외(R2)
--   구매확정        : orders.status = '배송완료' (스키마에 '구매확정' 상태가 없어 배송완료를 구매확정으로 본다)
--   등급 기준 금액  : 최근 1년 구매확정 금액(할인 후 실결제액 pay_amount 합)
--                     VIP ≥ 3,000,000원 / GOLD ≥ 1,000,000원 / SILVER ≥ 300,000원 / BRONZE 그 외
--   최근 1년        : 2025-12-04 00:00 ~ 2026-12-03 24:00 (기준일 포함 365일)
--   장바구니 방치   : 담은 날짜가 기준일보다 7일 이상 이전(2026-11-26 이하)
-- 데이터 범위: 3단계 이관에서 techmarket_new로 옮겨진 데이터만 대상이다(보류 데이터 hold_* 제외).
-- ============================================================================

SET search_path TO techmarket_new;


-- name: R1 월별 매출(결제완료 기준, 취소·환불 차감)과 전월 대비 증감률
--   월 구분: 결제일시(paid_at)의 한국 시각 월
--   차감: 완료 결제가 있는 주문 중 주문 상태가 취소·반품인 주문의 결제액을 같은 결제월에서 뺀다
--         (환불일 컬럼이 없어 결제월 기준으로 차감)
--   매출이 없는 달도 0으로 표시해 전월 비교가 끊기지 않게 한다
WITH paid AS (
    SELECT date_trunc('month', p.paid_at AT TIME ZONE 'Asia/Seoul')::date AS month,
           p.amount,
           o.status AS order_status
    FROM payment p
    JOIN orders o ON o.order_id = p.order_id
    WHERE p.status = '완료'
),
months AS (
    SELECT generate_series(min(month), max(month), interval '1 month')::date AS month FROM paid
),
monthly AS (
    SELECT mo.month,
           coalesce(sum(pd.amount), 0)                                                    AS gross,
           coalesce(sum(pd.amount) FILTER (WHERE pd.order_status IN ('취소', '반품')), 0)  AS refund
    FROM months mo
    LEFT JOIN paid pd ON pd.month = mo.month
    GROUP BY mo.month
)
SELECT to_char(month, 'YYYY-MM')                                  AS "월",
       gross                                                      AS "결제완료액",
       refund                                                     AS "취소·환불 차감",
       gross - refund                                             AS "순매출",
       lag(gross - refund) OVER (ORDER BY month)                  AS "전월 순매출",
       CASE WHEN lag(gross - refund) OVER (ORDER BY month) > 0
            THEN round(((gross - refund) - lag(gross - refund) OVER (ORDER BY month)) * 100.0
                       / lag(gross - refund) OVER (ORDER BY month), 1)
       END                                                        AS "전월 대비 증감률(%)"
FROM monthly
ORDER BY month;


-- name: R2 카테고리(대분류)별 매출 TOP 5 상품
--   대분류: 카테고리 트리의 최상위. 최상위 자체가 말단인 카테고리(가전·기타 등)는 그 자신
--   상품 매출: 매출 포함 주문(완료 결제 있음, 취소·반품 제외)의 주문상세 소계 합(주문 단위 쿠폰 할인은 상품에 배분하지 않음)
--   순위: 매출 내림차순, 동률이면 판매 수량·상품 ID 순(대분류마다 정확히 최대 5개)
WITH RECURSIVE tree AS (
    SELECT cat_id, cat_id AS root_id FROM category WHERE parent_id IS NULL
    UNION ALL
    SELECT c.cat_id, t.root_id FROM category c JOIN tree t ON c.parent_id = t.cat_id
),
sales_orders AS (
    SELECT o.order_id FROM orders o
    WHERE o.status NOT IN ('취소', '반품')
      AND EXISTS (SELECT 1 FROM payment p WHERE p.order_id = o.order_id AND p.status = '완료')
),
product_sales AS (
    SELECT p.product_id, p.product_name, t.root_id,
           sum(d.subtotal) AS sales, sum(d.qty) AS qty
    FROM order_detail d
    JOIN sales_orders so ON so.order_id = d.order_id
    JOIN product p       ON p.product_id = d.product_id
    JOIN tree t          ON t.cat_id = p.cat_id
    GROUP BY p.product_id, p.product_name, t.root_id
),
ranked AS (
    SELECT ps.*, row_number() OVER (PARTITION BY root_id ORDER BY sales DESC, qty DESC, product_id) AS rn
    FROM product_sales ps
)
SELECT rc.cat_name    AS "대분류",
       r.rn           AS "순위",
       r.product_id   AS "상품ID",
       r.product_name AS "상품명",
       r.qty          AS "판매수량",
       r.sales        AS "매출"
FROM ranked r
JOIN category rc ON rc.cat_id = r.root_id
WHERE r.rn <= 5
ORDER BY rc.cat_name, r.rn;


-- name: R3 회원 등급 재산정 — 현재 등급과 규칙상 등급이 다른 회원
--   대상: 탈퇴하지 않은 회원
--   금액: 최근 1년(기준일 포함 365일) 구매확정(배송완료) 주문의 실결제액(pay_amount) 합
--   구매확정 주문이 없으면 0원 → BRONZE
WITH params AS (
    SELECT DATE '2026-12-03' AS base_date
),
grade_rule (grade_code, min_amount) AS (
    VALUES ('VIP', 3000000), ('GOLD', 1000000), ('SILVER', 300000), ('BRONZE', 0)
),
confirmed AS (
    SELECT m.member_id, m.name, m.grade_code AS current_grade,
           coalesce(sum(o.pay_amount), 0) AS amount_1y,
           count(o.order_id)              AS orders_1y
    FROM member m
    CROSS JOIN params pr
    LEFT JOIN orders o
           ON o.member_id = m.member_id
          AND o.status = '배송완료'
          AND (o.order_at AT TIME ZONE 'Asia/Seoul') >= pr.base_date - interval '1 year' + interval '1 day'
          AND (o.order_at AT TIME ZONE 'Asia/Seoul') <  pr.base_date + interval '1 day'
    WHERE NOT m.is_deleted
    GROUP BY m.member_id, m.name, m.grade_code
),
regraded AS (
    SELECT c.*,
           (SELECT g.grade_code FROM grade_rule g WHERE c.amount_1y >= g.min_amount
            ORDER BY g.min_amount DESC LIMIT 1) AS rule_grade
    FROM confirmed c
)
SELECT r.member_id                       AS "회원ID",
       r.name                            AS "이름",
       r.current_grade                   AS "현재 등급",
       r.rule_grade                      AS "규칙상 등급",
       CASE WHEN gr.sort_order > gc.sort_order THEN '상향' ELSE '하향' END AS "변동",
       r.orders_1y                       AS "1년 구매확정 건수",
       r.amount_1y                       AS "1년 구매확정 금액"
FROM regraded r
JOIN grade gc ON gc.grade_code = r.current_grade
JOIN grade gr ON gr.grade_code = r.rule_grade
WHERE r.current_grade <> r.rule_grade
ORDER BY "변동" DESC, r.amount_1y DESC, r.member_id;


-- name: R3-요약 등급 재산정 요약(현재 등급 × 규칙상 등급 인원수)
WITH params AS (
    SELECT DATE '2026-12-03' AS base_date
),
grade_rule (grade_code, min_amount) AS (
    VALUES ('VIP', 3000000), ('GOLD', 1000000), ('SILVER', 300000), ('BRONZE', 0)
),
confirmed AS (
    SELECT m.member_id, m.grade_code AS current_grade, coalesce(sum(o.pay_amount), 0) AS amount_1y
    FROM member m
    CROSS JOIN params pr
    LEFT JOIN orders o
           ON o.member_id = m.member_id
          AND o.status = '배송완료'
          AND (o.order_at AT TIME ZONE 'Asia/Seoul') >= pr.base_date - interval '1 year' + interval '1 day'
          AND (o.order_at AT TIME ZONE 'Asia/Seoul') <  pr.base_date + interval '1 day'
    WHERE NOT m.is_deleted
    GROUP BY m.member_id, m.grade_code
),
regraded AS (
    SELECT c.current_grade,
           (SELECT g.grade_code FROM grade_rule g WHERE c.amount_1y >= g.min_amount
            ORDER BY g.min_amount DESC LIMIT 1) AS rule_grade
    FROM confirmed c
)
SELECT gc.grade_code                                                AS "현재 등급",
       count(*) FILTER (WHERE r.rule_grade = 'BRONZE')              AS "→ BRONZE",
       count(*) FILTER (WHERE r.rule_grade = 'SILVER')              AS "→ SILVER",
       count(*) FILTER (WHERE r.rule_grade = 'GOLD')                AS "→ GOLD",
       count(*) FILTER (WHERE r.rule_grade = 'VIP')                 AS "→ VIP",
       count(*) FILTER (WHERE r.rule_grade <> r.current_grade)      AS "변경 대상",
       count(*)                                                     AS "합계"
FROM regraded r
JOIN grade gc ON gc.grade_code = r.current_grade
GROUP BY gc.grade_code, gc.sort_order
ORDER BY gc.sort_order;


-- name: R4 쿠폰별 사용 건수, 총 할인액, 쿠폰 사용 주문의 평균 객단가
--   사용: 쿠폰을 적용한 주문 중 취소되지 않은 주문(취소하면 쿠폰이 복원되므로 제외, 반품은 사용으로 셈)
--   평균 객단가: 쿠폰 사용 주문의 실결제액(총액 − 할인) 평균. 참고로 할인 전 주문금액 평균도 함께 표시
--   사용 실적이 있는 쿠폰만 표시
SELECT c.coupon_id                          AS "쿠폰ID",
       c.coupon_name                        AS "쿠폰명",
       c.discount_type || ' ' || c.discount_value
           || CASE c.discount_type WHEN 'RATE' THEN '%' ELSE '원' END AS "할인",
       count(o.order_id)                    AS "사용 건수",
       sum(o.discount)                      AS "총 할인액",
       round(avg(o.pay_amount))             AS "평균 객단가(실결제)",
       round(avg(o.total_price))            AS "평균 주문금액(할인 전)"
FROM coupon c
JOIN member_coupon mc ON mc.coupon_id = c.coupon_id
JOIN orders o         ON o.member_coupon_id = mc.member_coupon_id AND o.status <> '취소'
GROUP BY c.coupon_id, c.coupon_name, c.discount_type, c.discount_value
ORDER BY "사용 건수" DESC, "총 할인액" DESC, c.coupon_id;


-- name: R4-참고 쿠폰 사용 주문의 이관 상태(R4가 비어 있는 이유 확인용)
--   hold_orders는 3단계에서 보류한 원본 주문이다(규칙 검증을 통과하지 못한 데이터이므로 R4 집계에는 쓰지 않음)
SELECT '이관됨(orders)'          AS "구분", count(*) AS "쿠폰 사용 주문 수" FROM orders      WHERE member_coupon_id IS NOT NULL
UNION ALL
SELECT '보류됨(hold_orders)',     count(*)                                FROM hold_orders WHERE coupon_id IS NOT NULL;


-- name: R5 평균 배송 소요일(결제→도착) 택배사별 비교
--   대상: 배송완료(도착일 있음) 배송. 반송은 제외
--   소요일: 도착일 − 결제일(완료 결제의 한국 시각 날짜), 일 단위
SELECT coalesce(cr.courier_name, '전체')                                         AS "택배사",
       count(*)                                                                  AS "배송 건수",
       round(avg(d.arrived_at - (p.paid_at AT TIME ZONE 'Asia/Seoul')::date), 2) AS "평균 소요일",
       min(d.arrived_at - (p.paid_at AT TIME ZONE 'Asia/Seoul')::date)           AS "최소",
       max(d.arrived_at - (p.paid_at AT TIME ZONE 'Asia/Seoul')::date)           AS "최대"
FROM delivery d
JOIN payment p  ON p.order_id = d.order_id AND p.status = '완료'
JOIN courier cr ON cr.courier_code = d.courier_code
WHERE d.status = '배송완료'
GROUP BY GROUPING SETS ((cr.courier_name), ())
ORDER BY GROUPING(cr.courier_name), "평균 소요일", "택배사";


-- name: R6 평점 4.5 이상 + 리뷰 10개 이상 상품
--   리뷰는 구매 건(주문상세)에 연결되어 있으므로 주문상세의 상품으로 묶는다
SELECT p.product_id                  AS "상품ID",
       p.product_name                AS "상품명",
       count(*)                      AS "리뷰 수",
       round(avg(r.rating), 2)       AS "평균 평점"
FROM review r
JOIN order_detail d ON d.detail_id = r.detail_id
JOIN product p      ON p.product_id = d.product_id
GROUP BY p.product_id, p.product_name
HAVING count(*) >= 10 AND avg(r.rating) >= 4.5
ORDER BY "평균 평점" DESC, "리뷰 수" DESC, p.product_id;


-- name: R6-참고 리뷰 수 분포(R6 조건 충족 여부 확인용)
SELECT n                 AS "상품당 리뷰 수",
       count(*)          AS "상품 수",
       count(*) FILTER (WHERE avg_rating >= 4.5) AS "그중 평점 4.5 이상"
FROM (SELECT d.product_id, count(*) AS n, avg(r.rating) AS avg_rating
      FROM review r JOIN order_detail d ON d.detail_id = r.detail_id
      GROUP BY d.product_id) x
GROUP BY n
ORDER BY n;


-- name: R7 장바구니에 7일 이상 담겨 있지만 구매하지 않은 상품 TOP 10
--   방치: 담은 날짜(한국 시각)가 기준일 7일 전(2026-11-26) 이하
--   미구매: 담은 이후 해당 회원이 그 상품을 주문(취소 제외)한 적 없음
--   대상: 탈퇴하지 않은 회원
--   순위: 방치한 회원 수 → 총 수량 → 상품 ID
WITH params AS (
    SELECT DATE '2026-12-03' AS base_date
),
stale AS (
    SELECT c.member_id, c.product_id, c.qty,
           pr.base_date - (c.added_at AT TIME ZONE 'Asia/Seoul')::date AS days_in_cart
    FROM cart c
    CROSS JOIN params pr
    JOIN member m ON m.member_id = c.member_id AND NOT m.is_deleted
    WHERE (c.added_at AT TIME ZONE 'Asia/Seoul')::date <= pr.base_date - 7
      AND NOT EXISTS (
          SELECT 1 FROM orders o JOIN order_detail d ON d.order_id = o.order_id
          WHERE o.member_id = c.member_id AND d.product_id = c.product_id
            AND o.status <> '취소' AND o.order_at >= c.added_at)
)
SELECT p.product_id                 AS "상품ID",
       p.product_name               AS "상품명",
       p.status                     AS "판매 상태",
       count(*)                     AS "담아 둔 회원 수",
       sum(s.qty)                   AS "총 수량",
       round(avg(s.days_in_cart))   AS "평균 경과일"
FROM stale s
JOIN product p ON p.product_id = s.product_id
GROUP BY p.product_id, p.product_name, p.status
ORDER BY "담아 둔 회원 수" DESC, "총 수량" DESC, p.product_id
LIMIT 10;
