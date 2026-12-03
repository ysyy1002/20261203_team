-- ============================================================
-- reports.sql — 필수 조회 리포트 R1~R7 (core 스키마에서 조회)
-- ------------------------------------------------------------
-- 기준일 : 2026-12-03 (결과를 다시 뽑아도 같게 하려고 now() 대신 고정값 사용)
--   운영에서는 params CTE 의 날짜를 current_date 로 바꾸면 된다.
-- 실행: psql -d techmarket -f sql/reports.sql
--       (refine.py --reports 는 결과를 output/reports/R1.csv … 로 저장)
-- 외부 라이브러리 없음
-- ============================================================

SET search_path TO core;

-- ------------------------------------------------------------
-- R1. 월별 매출 (결제완료 기준, 취소·환불 차감) + 전월 대비 증감률
-- ------------------------------------------------------------
-- 매출 = 그 달에 결제된 금액 − 그 달에 환불된 금액 (돈이 실제로 움직인 달 기준)
-- 결제가 없는 달도 0 으로 보이도록 generate_series 로 달력을 만든다
--   generate_series(시작, 끝, 간격) : 연속된 값(여기서는 매월 1일)을 행으로 만들어 줌
--   date_trunc('month', 시각)      : 그 달 1일 00:00 으로 자름
--   lag(값) OVER (ORDER BY 월)      : 바로 앞 달의 값
--   nullif(x, 0)                    : 전월 매출이 0 이면 NULL → 0 으로 나누기 오류 방지
--- R1
WITH months AS (
  -- 첫 결제 달 ~ 마지막 결제 달 (진행 중인 기준일의 달은 마지막 결제가 있을 때만 포함)
  SELECT generate_series(date_trunc('month', min(paid_at)), date_trunc('month', max(paid_at)), interval '1 month') AS m
  FROM payment
),
paid AS (
  SELECT date_trunc('month', paid_at) AS m, sum(amount) AS paid_amount, count(*) AS paid_cnt
  FROM payment GROUP BY 1
),
refunded AS (
  SELECT date_trunc('month', refunded_at) AS m, sum(amount) AS refund_amount
  FROM payment_refund GROUP BY 1
),
monthly AS (
  SELECT to_char(months.m, 'YYYY-MM')        AS month,
         coalesce(paid.paid_cnt, 0)          AS paid_orders,
         coalesce(paid.paid_amount, 0)       AS paid_amount,
         coalesce(refunded.refund_amount, 0) AS refund_amount,
         coalesce(paid.paid_amount, 0) - coalesce(refunded.refund_amount, 0) AS net_sales
  FROM months
  LEFT JOIN paid     ON paid.m = months.m
  LEFT JOIN refunded ON refunded.m = months.m
)
SELECT month, paid_orders, paid_amount, refund_amount, net_sales,
       round(100.0 * (net_sales - lag(net_sales) OVER (ORDER BY month))
                   / nullif(lag(net_sales) OVER (ORDER BY month), 0), 1) AS mom_pct   -- 전월 대비 %
FROM monthly
ORDER BY month;


-- ------------------------------------------------------------
-- R2. 대분류별 매출 TOP 5 상품
-- ------------------------------------------------------------
-- 매출 = 결제된 주문의 주문상품 금액(단가×수량). 취소·반품 주문은 매출에서 제외.
-- 상품의 대분류 : 카테고리를 부모 방향으로 거슬러 올라가 depth 1 인 조상 (최대 3단계)
--   rank() : 같은 매출이면 같은 순위 (그래서 5개를 넘을 수 있음)
--- R2
WITH RECURSIVE top_cat AS (
  SELECT category_id, category_id AS root_id FROM category WHERE parent_id IS NULL
  UNION ALL
  SELECT c.category_id, t.root_id FROM category c JOIN top_cat t ON c.parent_id = t.category_id
),
sales AS (
  SELECT t.root_id, oi.product_id,
         sum(oi.line_amount) AS sales_amount, sum(oi.qty) AS sales_qty
  FROM order_item oi
  JOIN orders  o USING (order_id)
  JOIN payment p USING (order_id)                          -- 결제완료된 주문만
  JOIN product pr ON pr.product_id = oi.product_id
  JOIN top_cat t  ON t.category_id = pr.category_id
  WHERE o.status NOT IN ('CANCELLED','RETURNED')
  GROUP BY 1, 2
),
ranked AS (
  SELECT s.*, rank() OVER (PARTITION BY root_id ORDER BY sales_amount DESC) AS rk
  FROM sales s
)
-- 같은 이름의 상품이 여러 개 등록되어 있어(옵션·판매자 차이) product_id 를 함께 보여 준다
SELECT c.category_name AS top_category, r.rk, pr.product_id, pr.product_name, r.sales_qty, r.sales_amount
FROM ranked r
JOIN category c  ON c.category_id = r.root_id
JOIN product  pr ON pr.product_id = r.product_id
WHERE r.rk <= 5
ORDER BY c.category_name, r.rk, pr.product_name;


-- ------------------------------------------------------------
-- R3. 회원 등급 재산정 — 현재 등급과 규칙상 등급이 다른 회원
-- ------------------------------------------------------------
-- 규칙상 등급 = 최근 1년(기준일 − 1년 < 구매확정 시각 ≤ 기준일) 구매확정 주문의 결제금액 합계로
--              member_grade.min_amount 이상인 가장 높은 등급
-- 구매확정 시각은 상태 이력의 CONFIRMED 시각 (이관분은 도착일+7일 추정)
-- 탈퇴 회원은 등급 관리 대상이 아니므로 제외
--- R3
WITH params AS (SELECT timestamp '2026-12-03 23:59:59' AS base_ts),
confirmed AS (
  SELECT o.member_id, sum(o.pay_amount) AS confirmed_amount, count(*) AS confirmed_orders
  FROM orders o
  JOIN order_status_history h ON h.order_id = o.order_id AND h.to_status = 'CONFIRMED'
  CROSS JOIN params
  WHERE o.status = 'CONFIRMED'
    AND h.changed_at >  params.base_ts - interval '1 year'
    AND h.changed_at <= params.base_ts
  GROUP BY o.member_id
),
calc AS (
  SELECT m.member_id, m.name, m.status, m.grade_code AS current_grade,
         coalesce(c.confirmed_amount, 0) AS confirmed_amount_1y,
         coalesce(c.confirmed_orders, 0) AS confirmed_orders_1y,
         -- 금액 이상인 등급 중 가장 높은 것
         (SELECT g.grade_code FROM member_grade g
           WHERE g.min_amount <= coalesce(c.confirmed_amount, 0)
           ORDER BY g.min_amount DESC LIMIT 1) AS rule_grade
  FROM member m
  LEFT JOIN confirmed c USING (member_id)
  WHERE m.status <> 'WITHDRAWN'
)
SELECT member_id, name, current_grade, rule_grade,
       CASE WHEN gc.sort_order > gr.sort_order THEN '하향' ELSE '상향' END AS change,
       confirmed_orders_1y, confirmed_amount_1y
FROM calc
JOIN member_grade gc ON gc.grade_code = calc.current_grade
JOIN member_grade gr ON gr.grade_code = calc.rule_grade
WHERE current_grade <> rule_grade
ORDER BY change, confirmed_amount_1y DESC, member_id;


-- ------------------------------------------------------------
-- R4. 쿠폰별 사용 건수, 총 할인액, 쿠폰 사용 주문의 평균 객단가
-- ------------------------------------------------------------
-- 사용 = 쿠폰을 적용한 주문 (취소 주문 제외). 객단가 = 고객이 실제 결제한 금액(pay_amount)의 평균
-- 발급만 되고 안 쓴 쿠폰도 보이도록 LEFT JOIN, 발급 대비 사용률도 함께
--- R4
WITH used AS (
  SELECT mc.coupon_id, o.order_id, o.discount_amount, o.pay_amount
  FROM orders o JOIN member_coupon mc USING (member_coupon_id)
  WHERE o.status <> 'CANCELLED'
)
SELECT c.coupon_id, c.coupon_name,
       CASE c.discount_type WHEN 'RATE' THEN c.discount_value || '%' ELSE c.discount_value || '원' END AS discount,
       (SELECT count(*) FROM member_coupon mc WHERE mc.coupon_id = c.coupon_id) AS issued,
       count(u.order_id)                         AS used_orders,
       coalesce(sum(u.discount_amount), 0)       AS total_discount,
       round(avg(u.pay_amount))                  AS avg_order_value,
       round(100.0 * count(u.order_id)
             / nullif((SELECT count(*) FROM member_coupon mc WHERE mc.coupon_id = c.coupon_id), 0), 1) AS use_rate_pct
FROM coupon c
LEFT JOIN used u USING (coupon_id)
GROUP BY c.coupon_id
ORDER BY used_orders DESC, total_discount DESC, c.coupon_id;


-- ------------------------------------------------------------
-- R5. 택배사별 평균 배송 소요일 (결제 → 도착)
-- ------------------------------------------------------------
-- 소요일 = 도착일 − 결제일 (날짜끼리 빼면 정수 일수)
--   percentile_cont(0.5) WITHIN GROUP (ORDER BY x) : 중앙값 (평균은 극단값에 끌리므로 함께 표시)
--- R5
SELECT cr.courier_name,
       count(*)                                    AS delivered,
       round(avg(d.delivered_on - p.paid_at::date), 2) AS avg_days,
       percentile_cont(0.5) WITHIN GROUP (ORDER BY d.delivered_on - p.paid_at::date) AS median_days,
       min(d.delivered_on - p.paid_at::date)       AS min_days,
       max(d.delivered_on - p.paid_at::date)       AS max_days
FROM delivery d
JOIN payment p USING (order_id)
JOIN courier cr USING (courier_code)
WHERE d.delivered_on IS NOT NULL
GROUP BY cr.courier_name
ORDER BY avg_days;


-- ------------------------------------------------------------
-- R6. 평점 4.5 이상 + 리뷰 10개 이상 상품
-- ------------------------------------------------------------
-- 공개 리뷰(v_review_public : 숨김·탈퇴회원 리뷰 제외) 기준
--- R6
SELECT p.product_id, p.product_name,
       count(*)                AS review_cnt,
       round(avg(r.rating), 2) AS avg_rating
FROM v_review_public r
JOIN product p USING (product_id)
GROUP BY p.product_id, p.product_name
HAVING count(*) >= 10 AND avg(r.rating) >= 4.5
ORDER BY avg_rating DESC, review_cnt DESC;

-- R6-참고 : 조건을 만족하는 상품이 없을 때 원인을 보기 위한 리뷰 수 분포
--- R6_ref
SELECT review_cnt, count(*) AS products, round(avg(avg_rating), 2) AS avg_of_avg_rating
FROM (SELECT product_id, count(*) AS review_cnt, avg(rating) AS avg_rating
        FROM v_review_public GROUP BY 1) t
GROUP BY review_cnt
ORDER BY review_cnt DESC;


-- ------------------------------------------------------------
-- R7. 장바구니에 7일 이상 담겨 있지만 구매하지 않은 상품 TOP 10
-- ------------------------------------------------------------
-- "구매하지 않음" = 담은 날 이후에 그 회원이 그 상품을 주문(취소 제외)한 적이 없음
-- 탈퇴·잠금 회원의 장바구니는 제외 (실제 구매 가능성이 없음)
-- 순위 기준 : 방치된 장바구니 줄 수(=회원 수) → 수량 합 → 방치 금액(현재 판매가 × 수량)
--- R7
WITH params AS (SELECT date '2026-12-03' AS base_date),
abandoned AS (
  SELECT ci.*
  FROM cart_item ci
  JOIN member m USING (member_id)
  CROSS JOIN params
  WHERE m.status = 'ACTIVE'
    AND ci.added_at <= params.base_date - 7
    AND NOT EXISTS (
          SELECT 1 FROM orders o JOIN order_item oi USING (order_id)
           WHERE o.member_id = ci.member_id AND oi.product_id = ci.product_id
             AND o.ordered_at >= ci.added_at AND o.status <> 'CANCELLED')
)
SELECT p.product_id, p.product_name, p.status,
       count(*)                       AS members,
       sum(a.qty)                     AS total_qty,
       sum(a.qty * p.sale_price)      AS abandoned_amount,
       round(avg(params.base_date - a.added_at::date))   AS avg_days_in_cart
FROM abandoned a
JOIN product p USING (product_id)
CROSS JOIN params
GROUP BY p.product_id, p.product_name, p.status
ORDER BY members DESC, total_qty DESC, abandoned_amount DESC
LIMIT 10;
