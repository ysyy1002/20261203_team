-- ============================================================
-- [제출물 4] 필수 조회 리포트 R1~R7  (신규 스키마 techmarket_v2 기준)
-- 실행: psql -d techmarket -f 04_reports.sql   또는  python 05_build_v2.py (결과 파일까지 생성)
-- 기준일: current_date
-- 각 리포트는 '-- @ID 제목' 줄로 시작한다(05_build_v2.py 가 이 표시로 나눠 실행)
-- ============================================================
SET search_path TO techmarket_v2, public;

-- @R1 월별 매출(결제완료 기준, 취소·환불 차감)과 전월 대비 증감률
-- 매출 = 그 달에 '완료'된 결제 금액 − 그 달에 발생한 환불 금액(취소·반품 포함)
-- 결제가 없는 달도 0으로 표시해야 증감률이 끊기지 않으므로 월 달력을 먼저 만든다
WITH months AS (
  SELECT generate_series(date_trunc('month', (SELECT min(paid_at) FROM payment WHERE pay_status = '완료')),
                         date_trunc('month', greatest((SELECT max(paid_at) FROM payment WHERE pay_status = '완료'),
                                                      (SELECT max(refunded_at) FROM payment_refund))),
                         interval '1 month')::date AS m
),
paid AS (
  SELECT date_trunc('month', paid_at)::date AS m, count(*) AS cnt, sum(amount) AS amt
  FROM payment WHERE pay_status = '완료' GROUP BY 1
),
refund AS (
  SELECT date_trunc('month', refunded_at)::date AS m, count(*) AS cnt, sum(amount) AS amt
  FROM payment_refund GROUP BY 1
),
t AS (
  SELECT m.m,
         coalesce(p.cnt, 0) AS pay_cnt, coalesce(p.amt, 0) AS pay_amt,
         coalesce(r.cnt, 0) AS ref_cnt, coalesce(r.amt, 0) AS ref_amt,
         coalesce(p.amt, 0) - coalesce(r.amt, 0) AS net
  FROM months m LEFT JOIN paid p USING (m) LEFT JOIN refund r USING (m)
)
SELECT to_char(m, 'YYYY-MM')                     AS "월",
       pay_cnt                                   AS "결제건수",
       pay_amt                                   AS "결제금액",
       ref_cnt                                   AS "취소·환불건수",
       ref_amt                                   AS "취소·환불금액",
       net                                       AS "순매출",
       lag(net) OVER (ORDER BY m)                AS "전월 순매출",
       round((net - lag(net) OVER (ORDER BY m)) * 100.0
             / nullif(lag(net) OVER (ORDER BY m), 0), 1) AS "전월대비 증감률(%)"
FROM t
ORDER BY m;

-- @R2 카테고리(대분류)별 매출 TOP 5 상품
-- 매출 = 결제 완료된 주문 중 취소·반품을 뺀 주문상품 금액(주문 시점 단가 × 수량)
-- 대분류는 카테고리 경로 뷰(v_category_path)로 찾는다. 동점은 같은 순위(RANK)
WITH sales AS (
  SELECT cp.root_name, p.product_id, p.product_name,
         sum(d.qty) AS qty, sum(d.subtotal) AS amt, count(DISTINCT d.order_id) AS orders
  FROM order_detail d
  JOIN orders o        USING (order_id)
  JOIN payment pay     USING (order_id)
  JOIN product p       USING (product_id)
  JOIN v_category_path cp ON cp.cat_id = p.cat_id
  WHERE pay.pay_status = '완료' AND o.status NOT IN ('취소','반품')
  GROUP BY cp.root_name, p.product_id, p.product_name
),
ranked AS (
  SELECT *, rank() OVER (PARTITION BY root_name ORDER BY amt DESC) AS rk FROM sales
)
SELECT root_name AS "대분류", rk AS "순위", product_id AS "상품ID", product_name AS "상품명",
       orders AS "주문수", qty AS "판매수량", amt AS "매출액"
FROM ranked
WHERE rk <= 5
ORDER BY "대분류", "순위", "상품ID";

-- @R3 회원 등급 재산정 결과 — 현재 등급과 규칙상 등급이 다른 회원 목록
-- 규칙: 최근 1년간(기준일 − 1년 ~ 기준일) '구매확정'된 주문의 결제 금액 합계 → member_grade 기준표
-- 구매확정 시점은 주문 상태 이력(order_status_history)에서 찾는다. 탈퇴 회원 제외
WITH confirmed AS (
  SELECT o.member_id, sum(o.pay_amount) AS amt, count(*) AS cnt
  FROM orders o
  JOIN LATERAL (SELECT max(h.changed_at) AS confirmed_at FROM order_status_history h
                WHERE h.order_id = o.order_id AND h.to_status = '구매확정') h ON TRUE
  WHERE o.status = '구매확정' AND h.confirmed_at >= current_date - interval '1 year'
  GROUP BY o.member_id
),
calc AS (
  SELECT m.member_id, m.name, m.status, m.grade_code AS cur_grade,
         coalesce(c.amt, 0) AS amt, coalesce(c.cnt, 0) AS cnt,
         (SELECT g.grade_code FROM member_grade g WHERE g.min_amount <= coalesce(c.amt, 0)
          ORDER BY g.min_amount DESC LIMIT 1) AS rule_grade
  FROM member m LEFT JOIN confirmed c USING (member_id)
  WHERE m.status <> 'WITHDRAWN'
)
SELECT c.member_id AS "회원ID",
       left(c.name, 1) || repeat('*', greatest(char_length(c.name) - 1, 1)) AS "이름",
       c.status AS "상태",
       c.cur_grade AS "현재 등급",
       c.rule_grade AS "규칙상 등급",
       CASE WHEN gr.grade_order > gc.grade_order THEN '상향' ELSE '하향' END AS "변경",
       c.cnt AS "최근1년 구매확정 건수",
       c.amt AS "최근1년 구매확정 금액"
FROM calc c
JOIN member_grade gc ON gc.grade_code = c.cur_grade
JOIN member_grade gr ON gr.grade_code = c.rule_grade
WHERE c.cur_grade <> c.rule_grade
ORDER BY "변경", c.amt DESC, c.member_id;   -- 상향 대상 먼저

-- @R3-요약 등급 재산정 요약 (현재 등급 × 규칙상 등급)
WITH confirmed AS (
  SELECT o.member_id, sum(o.pay_amount) AS amt
  FROM orders o
  JOIN LATERAL (SELECT max(h.changed_at) AS confirmed_at FROM order_status_history h
                WHERE h.order_id = o.order_id AND h.to_status = '구매확정') h ON TRUE
  WHERE o.status = '구매확정' AND h.confirmed_at >= current_date - interval '1 year'
  GROUP BY o.member_id
),
calc AS (
  SELECT m.grade_code AS cur_grade,
         (SELECT g.grade_code FROM member_grade g WHERE g.min_amount <= coalesce(c.amt, 0)
          ORDER BY g.min_amount DESC LIMIT 1) AS rule_grade
  FROM member m LEFT JOIN confirmed c USING (member_id)
  WHERE m.status <> 'WITHDRAWN'
)
SELECT g.grade_code AS "현재 등급",
       count(*) FILTER (WHERE c.rule_grade = 'BRONZE') AS "→ BRONZE",
       count(*) FILTER (WHERE c.rule_grade = 'SILVER') AS "→ SILVER",
       count(*) FILTER (WHERE c.rule_grade = 'GOLD')   AS "→ GOLD",
       count(*) FILTER (WHERE c.rule_grade = 'VIP')    AS "→ VIP",
       count(*) FILTER (WHERE c.rule_grade <> c.cur_grade) AS "변경 대상",
       count(c.cur_grade) AS "회원수"
FROM member_grade g LEFT JOIN calc c ON c.cur_grade = g.grade_code
GROUP BY g.grade_code, g.grade_order
ORDER BY g.grade_order;

-- @R4 쿠폰별 사용 건수, 총 할인액, 쿠폰 사용 주문의 평균 객단가
-- 사용 = 결제 완료되고 취소되지 않은 주문에 쓰인 쿠폰(취소 시 쿠폰은 복원된다고 봄)
-- 객단가 = 주문 1건당 실제 결제 금액(총액 − 할인)
SELECT c.coupon_id AS "쿠폰ID", c.coupon_name AS "쿠폰명",
       CASE c.discount_type WHEN 'RATE' THEN c.discount_value || '%' ELSE to_char(c.discount_value, 'FM999,999') || '원' END AS "할인",
       count(DISTINCT mc.member_coupon_id) AS "발급수",
       count(o.order_id) AS "사용건수",
       coalesce(sum(o.discount_amount), 0) AS "총할인액",
       round(avg(o.total_amount)) AS "평균 주문금액",
       round(avg(o.pay_amount)) AS "평균 객단가(결제금액)"
FROM coupon c
LEFT JOIN member_coupon mc USING (coupon_id)
LEFT JOIN (orders o JOIN payment p ON p.order_id = o.order_id AND p.pay_status = '완료' AND o.status <> '취소')
       ON o.member_coupon_id = mc.member_coupon_id
GROUP BY c.coupon_id, c.coupon_name, c.discount_type, c.discount_value
ORDER BY "사용건수" DESC, "총할인액" DESC, c.coupon_id;

-- @R4-비교 쿠폰 사용 주문 vs 미사용 주문 객단가 비교
SELECT CASE WHEN o.member_coupon_id IS NULL THEN '쿠폰 미사용' ELSE '쿠폰 사용' END AS "구분",
       count(*) AS "주문수",
       sum(o.discount_amount) AS "총할인액",
       round(avg(o.total_amount)) AS "평균 주문금액",
       round(avg(o.pay_amount)) AS "평균 객단가(결제금액)"
FROM orders o JOIN payment p ON p.order_id = o.order_id AND p.pay_status = '완료'
WHERE o.status <> '취소'
GROUP BY 1 ORDER BY 1;

-- @R5 평균 배송 소요일(결제→도착) 택배사별 비교
-- 소요일 = 도착일 − 결제일(일 단위). 도착일이 있는 배송만
SELECT c.courier_name AS "택배사",
       count(d.delivery_id) AS "도착 건수",
       round(avg(d.arrive_date - p.paid_at::date), 2) AS "평균 소요일",
       percentile_cont(0.5) WITHIN GROUP (ORDER BY d.arrive_date - p.paid_at::date) AS "중앙값",
       min(d.arrive_date - p.paid_at::date) AS "최소",
       max(d.arrive_date - p.paid_at::date) AS "최대",
       round(avg(d.arrive_date - p.paid_at::date)
             - (SELECT avg(d2.arrive_date - p2.paid_at::date) FROM delivery d2
                JOIN payment p2 USING (order_id) WHERE d2.arrive_date IS NOT NULL AND p2.pay_status = '완료'), 2)
         AS "전체 평균 대비"
FROM courier c
LEFT JOIN delivery d ON d.courier_id = c.courier_id AND d.arrive_date IS NOT NULL
LEFT JOIN payment p ON p.order_id = d.order_id AND p.pay_status = '완료'
GROUP BY c.courier_name
ORDER BY "평균 소요일" NULLS LAST;

-- @R6 평점 4.5 이상 + 리뷰 10개 이상 상품
-- 리뷰는 '배송완료된 주문상품에 1개'만 인정된 것만 센다(평점 범위 밖·미구매·중복 리뷰는 보류)
-- 결과가 없으면 R6-참고에서 원인(리뷰 수 / 평점)을 확인한다
SELECT p.product_id AS "상품ID", p.product_name AS "상품명",
       count(*) AS "리뷰수", round(avg(r.rating), 2) AS "평균평점"
FROM review r
JOIN order_detail d USING (order_detail_id)
JOIN product p USING (product_id)
GROUP BY p.product_id, p.product_name
HAVING avg(r.rating) >= 4.5 AND count(*) >= 10
ORDER BY "평균평점" DESC, "리뷰수" DESC;

-- @R6-참고 리뷰가 많은 상품 TOP 10 (R6 조건 충족 여부 확인용)
SELECT p.product_id AS "상품ID", p.product_name AS "상품명",
       count(*) AS "리뷰수", round(avg(r.rating), 2) AS "평균평점",
       CASE WHEN count(*) >= 10 AND avg(r.rating) >= 4.5 THEN '충족'
            WHEN count(*) < 10 THEN '리뷰 수 부족' ELSE '평점 미달' END AS "R6 조건"
FROM review r
JOIN order_detail d USING (order_detail_id)
JOIN product p USING (product_id)
GROUP BY p.product_id, p.product_name
ORDER BY "리뷰수" DESC, "평균평점" DESC
LIMIT 10;

-- @R6-원본비교 (참고) 정제 없이 원본 review 로 같은 조건을 뽑으면?
-- 평점 범위 밖·구매 안 한 리뷰·탈퇴회원 리뷰가 섞여 결과가 부풀려지는지 비교
SELECT r.product_id AS "상품ID", count(*) AS "원본 리뷰수", round(avg(r.rating), 2) AS "원본 평균평점",
       count(*) FILTER (WHERE r.rating NOT BETWEEN 1 AND 5) AS "범위 밖 평점 수"
FROM techmarket.review r
GROUP BY r.product_id
HAVING avg(r.rating) >= 4.5 AND count(*) >= 10
ORDER BY "원본 평균평점" DESC;

-- @R7 장바구니에 7일 이상 담겨 있지만 구매하지 않은 상품 TOP 10
-- 구매하지 않음 = 담은 날 이후 그 회원이 그 상품을 (취소 아닌) 주문한 적이 없음
WITH stale AS (
  SELECT c.member_id, c.product_id, c.qty, c.added_at
  FROM cart c
  WHERE c.added_at <= current_date - interval '7 days'
    AND NOT EXISTS (SELECT 1 FROM orders o JOIN order_detail d USING (order_id)
                    WHERE o.member_id = c.member_id AND d.product_id = c.product_id
                      AND o.order_at >= c.added_at AND o.status <> '취소')
)
SELECT p.product_id AS "상품ID", p.product_name AS "상품명", p.status AS "상품상태",
       count(*) AS "담아둔 회원수",
       sum(s.qty) AS "총 수량",
       round(avg(current_date - s.added_at::date)) AS "평균 경과일",
       sum(s.qty * p.sale_price) AS "잠재 매출(현재 판매가)"
FROM stale s JOIN product p USING (product_id)
GROUP BY p.product_id, p.product_name, p.status
ORDER BY "담아둔 회원수" DESC, "총 수량" DESC, p.product_id
LIMIT 10;
