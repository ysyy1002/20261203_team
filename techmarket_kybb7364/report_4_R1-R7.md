# TechMarket 필수 조회 리포트 R1~R7 (4단계)

## 사용한 기준

| 항목 | 기준 |
|---|---|
| 기준일 | **2026-12-03** (한국 시각, Asia/Seoul) |
| 대상 데이터 | `techmarket_new` 스키마. 3단계에서 이관된 데이터만 대상이고, 보류 데이터(`hold_*`)는 제외 |
| 결제완료 | `payment.status = '완료'`인 결제 |
| 매출에 포함한 주문 상태 | 완료 결제가 있는 주문: 주문완료·결제완료·배송준비·배송중·배송완료. **취소·반품** 주문의 결제액은 R1에서 결제월 기준으로 **차감**하고, R2에서는 **제외** |
| 구매확정 | `orders.status = '배송완료'` (스키마에 '구매확정' 상태가 없어 배송완료를 구매확정으로 봄) |
| 등급 기준 금액 | 최근 1년 구매확정 금액(할인 후 실결제액 `pay_amount` 합): **VIP ≥ 3,000,000원 / GOLD ≥ 1,000,000원 / SILVER ≥ 300,000원 / BRONZE 그 외** |
| 최근 1년 | 2025-12-04 00:00 ~ 2026-12-03 24:00 (기준일 포함 365일) |
| 쿠폰 '사용' | 쿠폰을 적용한 주문 중 취소되지 않은 주문(반품은 포함) |
| 객단가 | 주문 1건당 실결제액(총액 − 할인) 평균 |
| 배송 소요일 | 도착일 − 결제일(일 단위). 배송완료 건만, 반송 제외 |
| 장바구니 방치 | 담은 날짜가 기준일 7일 전(2026-11-26) 이하이고, 담은 뒤 그 상품을 주문(취소 제외)하지 않음. 탈퇴 회원 제외 |

> **기준 정의에 대한 참고**
> - 등급 기준 금액은 기획서에 수치가 없어 임의로 정했다. 이관 데이터의 회원별 1년 구매확정 금액(중앙값 약 235만 원, 상위 25% 약 517만 원)을 참고했다. 실제 기준이 정해지면 `reports.sql` R3의 `grade_rule` 값만 바꾸면 된다.
> - 기준일은 `params` CTE에 고정했다(재현성). 다른 날짜로 다시 계산하려면 이 값만 바꾼다.

- 실행: 2026-12-03 16:33 (한국 시각). 읽기 전용 트랜잭션에서 SELECT만 실행했다.
- SQL 원본: [`reports.sql`](reports.sql)
- **해석 주의**: 이관된 주문은 337건뿐이다(보류 2,663건). 리뷰는 64건이다. 그래서 매출, 등급, 리뷰 지표는 실제 사업 규모보다 훨씬 작게 나온다. 보류 데이터를 정리해 다시 이관한 뒤 재실행해야 실제 수치에 가까워진다.
- **이상치 경고 — 수량 999**: 이관된 주문상세 중 **수량이 999인 행이 24개(주문 23건)** 있다(예: 니트 1,890,000원 × 999개). 1단계 규칙(수량 ≥ 1)에는 걸리지 않아 이관됐지만, 입력 오류나 테스트 값으로 보인다. **완료 결제 총액 4,819,109,300원 중 4,250,215,400원(88%)이 이 23건에서 나오므로** R1(2024-08, 2025-01, 2025-05, 2026-10의 급증), R2(판매수량 999 이상인 상품의 상위 순위), R3(등급)이 크게 왜곡된다. 리포트 정의는 바꾸지 않았다. 해당 주문을 보류할지(이관 규칙에 '수량 상한' 추가) 결정이 필요하다.

## R1. 월별 매출(결제완료 기준, 취소·환불 차감)과 전월 대비 증감률

기준:

- 월 구분: 결제일시(paid_at)의 한국 시각 월
- 차감: 완료 결제가 있는 주문 중 주문 상태가 취소·반품인 주문의 결제액을 같은 결제월에서 뺀다
- (환불일 컬럼이 없어 결제월 기준으로 차감)
- 매출이 없는 달도 0으로 표시해 전월 비교가 끊기지 않게 한다

```sql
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
```

결과: 35행

| 월 | 결제완료액 | 취소·환불 차감 | 순매출 | 전월 순매출 | 전월 대비 증감률(%) |
|---|---:|---:|---:|---:|---:|
| 2024-01 | 29,702,600 | 0 | 29,702,600 |  |  |
| 2024-02 | 5,962,000 | 0 | 5,962,000 | 29,702,600 | -79.9 |
| 2024-03 | 24,825,600 | 0 | 24,825,600 | 5,962,000 | 316.4 |
| 2024-04 | 25,409,800 | 3,192,800 | 22,217,000 | 24,825,600 | -10.5 |
| 2024-05 | 41,067,600 | 28,986,000 | 12,081,600 | 22,217,000 | -45.6 |
| 2024-06 | 22,270,500 | 0 | 22,270,500 | 12,081,600 | 84.3 |
| 2024-07 | 1,035,000 | 0 | 1,035,000 | 22,270,500 | -95.4 |
| 2024-08 | 279,379,600 | 6,360,600 | 273,019,000 | 1,035,000 | 26,278.6 |
| 2024-09 | 134,091,800 | 2,086,800 | 132,005,000 | 273,019,000 | -51.6 |
| 2024-10 | 12,864,700 | 4,227,000 | 8,637,700 | 132,005,000 | -93.5 |
| 2024-11 | 42,691,300 | 0 | 42,691,300 | 8,637,700 | 394.2 |
| 2024-12 | 16,355,800 | 546,000 | 15,809,800 | 42,691,300 | -63 |
| 2025-01 | 1,431,994,000 | 0 | 1,431,994,000 | 15,809,800 | 8,957.6 |
| 2025-02 | 2,568,600 | 0 | 2,568,600 | 1,431,994,000 | -99.8 |
| 2025-03 | 39,082,000 | 0 | 39,082,000 | 2,568,600 | 1,421.5 |
| 2025-04 | 45,028,900 | 8,352,000 | 36,676,900 | 39,082,000 | -6.2 |
| 2025-05 | 297,733,500 | 0 | 297,733,500 | 36,676,900 | 711.8 |
| 2025-06 | 31,649,900 | 0 | 31,649,900 | 297,733,500 | -89.4 |
| 2025-07 | 6,079,600 | 486,600 | 5,593,000 | 31,649,900 | -82.3 |
| 2025-08 | 13,115,900 | 0 | 13,115,900 | 5,593,000 | 134.5 |
| 2025-09 | 6,636,800 | 3,346,000 | 3,290,800 | 13,115,900 | -74.9 |
| 2025-10 | 18,048,000 | 2,157,000 | 15,891,000 | 3,290,800 | 382.9 |
| 2025-11 | 10,451,000 | 0 | 10,451,000 | 15,891,000 | -34.2 |
| 2025-12 | 18,270,700 | 0 | 18,270,700 | 10,451,000 | 74.8 |
| 2026-01 | 4,729,000 | 207,000 | 4,522,000 | 18,270,700 | -75.2 |
| 2026-02 | 11,308,500 | 2,706,600 | 8,601,900 | 4,522,000 | 90.2 |
| 2026-03 | 23,411,900 | 6,534,000 | 16,877,900 | 8,601,900 | 96.2 |
| 2026-04 | 1,529,800 | 0 | 1,529,800 | 16,877,900 | -90.9 |
| 2026-05 | 94,643,800 | 0 | 94,643,800 | 1,529,800 | 6,086.7 |
| 2026-06 | 22,476,900 | 13,368,900 | 9,108,000 | 94,643,800 | -90.4 |
| 2026-07 | 23,715,700 | 87,000 | 23,628,700 | 9,108,000 | 159.4 |
| 2026-08 | 14,503,900 | 1,032,000 | 13,471,900 | 23,628,700 | -43 |
| 2026-09 | 113,266,600 | 94,939,600 | 18,327,000 | 13,471,900 | 36 |
| 2026-10 | 1,943,692,000 | 3,208,000 | 1,940,484,000 | 18,327,000 | 10,488.1 |
| 2026-11 | 9,516,000 | 0 | 9,516,000 | 1,940,484,000 | -99.5 |

> 매출이 없는 달은 0으로 표시했다. 전월 순매출이 0이면 증감률을 계산하지 않았다(빈칸). 증감률이 수천 %인 달(2024-08, 2025-01, 2025-05, 2026-10)은 수량 999 주문 때문이다(맨 위 이상치 경고 참고).

## R2. 카테고리(대분류)별 매출 TOP 5 상품

기준:

- 대분류: 카테고리 트리의 최상위. 최상위 자체가 말단인 카테고리(가전·기타 등)는 그 자신
- 상품 매출: 매출 포함 주문(완료 결제 있음, 취소·반품 제외)의 주문상세 소계 합(주문 단위 쿠폰 할인은 상품에 배분하지 않음)
- 순위: 매출 내림차순, 동률이면 판매 수량·상품 ID 순(대분류마다 정확히 최대 5개)

```sql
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
```

결과: 31행

| 대분류 | 순위 | 상품ID | 상품명 | 판매수량 | 매출 |
|---|---:|---:|---|---:|---:|
| 도서 | 1 | 127 | SQL 첫걸음 화이트 | 999 | 258,741,000 |
| 도서 | 2 | 221 | 클린 코드 | 1,001 | 129,129,000 |
| 도서 | 3 | 257 | SQL 첫걸음 프로 | 999 | 9,890,100 |
| 도서 | 4 | 59 | 이것이 자바다 화이트 | 5 | 9,450,000 |
| 도서 | 5 | 146 | 이것이 자바다 프로 | 4 | 7,560,000 |
| 디지털 | 1 | 142 | 무선 키보드 2024 | 1,002 | 129,258,000 |
| 디지털 | 2 | 37 | 24인치 IPS 모니터 화이트 | 1,004 | 89,356,000 |
| 디지털 | 3 | 99 | 픽셀 9 블랙 | 1,004 | 29,116,000 |
| 디지털 | 4 | 56 | 27인치 QHD 모니터 화이트 | 15 | 19,350,000 |
| 디지털 | 5 | 285 | 게이밍 마우스 2025 | 8 | 15,120,000 |
| 미분류 | 1 | 290 | 맨투맨 라이트 | 2 | 19,800 |
| 생활 | 1 | 160 | 로봇청소기 2025 | 1,006 | 260,554,000 |
| 생활 | 2 | 225 | 에어프라이어 화이트 | 11 | 14,190,000 |
| 생활 | 3 | 143 | 커피머신 프로 | 9 | 11,610,000 |
| 생활 | 4 | 32 | 로봇청소기 2025 | 6 | 11,340,000 |
| 생활 | 5 | 104 | 무선청소기 블랙 | 4 | 7,560,000 |
| 스포츠 | 1 | 216 | 원터치 텐트 라이트 | 8 | 15,120,000 |
| 스포츠 | 2 | 77 | 랜턴 2024 | 7 | 13,230,000 |
| 스포츠 | 3 | 271 | 캠핑의자 2024 | 4 | 5,160,000 |
| 스포츠 | 4 | 106 | 랜턴 프로 | 2 | 2,580,000 |
| 스포츠 | 5 | 45 | 랜턴 화이트 | 15 | 1,935,000 |
| 식품 | 1 | 282 | 견과류 세트 | 999 | 17,982,000 |
| 식품 | 2 | 273 | 견과류 세트 블랙 | 7 | 13,230,000 |
| 식품 | 3 | 6 | 단백질바 12입 2024 | 8 | 4,832,000 |
| 식품 | 4 | 28 | 견과류 세트 블랙 | 8 | 4,792,000 |
| 식품 | 5 | 134 | 단백질바 12입 2025 | 7 | 4,193,000 |
| 패션 | 1 | 131 | 니트 화이트 | 1,007 | 1,903,230,000 |
| 패션 | 2 | 300 | 스니커즈 화이트 | 1,002 | 1,292,580,000 |
| 패션 | 3 | 213 | 러닝화 프로 | 8 | 15,120,000 |
| 패션 | 4 | 35 | 맨투맨 | 7 | 13,230,000 |
| 패션 | 5 | 263 | 스니커즈 라이트 | 7 | 9,030,000 |

> 판매수량이 999 이상인 상품은 수량 999 이상치 주문이 들어간 상품이다(맨 위 이상치 경고 참고).

## R3. 회원 등급 재산정 — 현재 등급과 규칙상 등급이 다른 회원

기준:

- 대상: 탈퇴하지 않은 회원
- 금액: 최근 1년(기준일 포함 365일) 구매확정(배송완료) 주문의 실결제액(pay_amount) 합
- 구매확정 주문이 없으면 0원 → BRONZE

```sql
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
```

결과: 223행

| 회원ID | 이름 | 현재 등급 | 규칙상 등급 | 변동 | 1년 구매확정 건수 | 1년 구매확정 금액 |
|---:|---|---|---|---|---:|---:|
| 51 | 홍채원 | GOLD | SILVER | 하향 | 1 | 394,000 |
| 316 | 박예준 | VIP | BRONZE | 하향 | 1 | 89,000 |
| 4 | 임현우 | VIP | BRONZE | 하향 | 0 | 0 |
| 5 | 권건우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 7 | 권하준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 10 | 윤주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 12 | 김지민 | SILVER | BRONZE | 하향 | 0 | 0 |
| 16 | 송민준 | VIP | BRONZE | 하향 | 0 | 0 |
| 17 | 황유진 | VIP | BRONZE | 하향 | 0 | 0 |
| 23 | 류선우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 26 | 정채원 | VIP | BRONZE | 하향 | 0 | 0 |
| 29 | 박지호 | VIP | BRONZE | 하향 | 0 | 0 |
| 31 | 장민준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 36 | 송하준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 39 | 이하준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 46 | 조하준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 48 | 임지호 | GOLD | BRONZE | 하향 | 0 | 0 |
| 49 | 박서윤 | VIP | BRONZE | 하향 | 0 | 0 |
| 55 | 조수아 | VIP | BRONZE | 하향 | 0 | 0 |
| 56 | 장건우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 57 | 임채원 | SILVER | BRONZE | 하향 | 0 | 0 |
| 62 | 최도윤 | GOLD | BRONZE | 하향 | 0 | 0 |
| 65 | 권도윤 | GOLD | BRONZE | 하향 | 0 | 0 |
| 66 | 송선우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 68 | 홍유진 | SILVER | BRONZE | 하향 | 0 | 0 |
| 69 | 황유진 | GOLD | BRONZE | 하향 | 0 | 0 |
| 70 | 오현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 75 | 정지민 | VIP | BRONZE | 하향 | 0 | 0 |
| 77 | 황지호 | GOLD | BRONZE | 하향 | 0 | 0 |
| 81 | 김지호 | VIP | BRONZE | 하향 | 0 | 0 |
| 82 | 권주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 83 | 윤하준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 84 | 이유진 | SILVER | BRONZE | 하향 | 0 | 0 |
| 85 | 송건우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 86 | 신수아 | VIP | BRONZE | 하향 | 0 | 0 |
| 87 | 김하은 | SILVER | BRONZE | 하향 | 0 | 0 |
| 88 | 권다은 | GOLD | BRONZE | 하향 | 0 | 0 |
| 89 | 신하은 | SILVER | BRONZE | 하향 | 0 | 0 |
| 90 | 윤지민 | SILVER | BRONZE | 하향 | 0 | 0 |
| 91 | 이주원 | VIP | BRONZE | 하향 | 0 | 0 |
| 93 | 정민준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 95 | 이다은 | GOLD | BRONZE | 하향 | 0 | 0 |
| 99 | 윤도윤 | VIP | BRONZE | 하향 | 0 | 0 |
| 101 | 최민준 | VIP | BRONZE | 하향 | 0 | 0 |
| 105 | 장하준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 110 | 류지우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 111 | 안예준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 115 | 홍유진 | GOLD | BRONZE | 하향 | 0 | 0 |
| 120 | 정예준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 121 | 류예준 | VIP | BRONZE | 하향 | 0 | 0 |
| 123 | 이서연 | VIP | BRONZE | 하향 | 0 | 0 |
| 124 | 송지호 | VIP | BRONZE | 하향 | 0 | 0 |
| 127 | 정서윤 | SILVER | BRONZE | 하향 | 0 | 0 |
| 130 | 오건우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 133 | 정시우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 134 | 류지아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 135 | 장예준 | VIP | BRONZE | 하향 | 0 | 0 |
| 136 | 한다은 | SILVER | BRONZE | 하향 | 0 | 0 |
| 141 | 윤도윤 | SILVER | BRONZE | 하향 | 0 | 0 |
| 142 | 임민준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 143 | 조지아 | VIP | BRONZE | 하향 | 0 | 0 |
| 148 | 최선우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 149 | 이채원 | VIP | BRONZE | 하향 | 0 | 0 |
| 150 | 신채원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 152 | 강선우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 153 | 권주원 | VIP | BRONZE | 하향 | 0 | 0 |
| 155 | 한지민 | VIP | BRONZE | 하향 | 0 | 0 |
| 159 | 김지민 | GOLD | BRONZE | 하향 | 0 | 0 |
| 163 | 정도윤 | SILVER | BRONZE | 하향 | 0 | 0 |
| 165 | 최하준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 168 | 류건우 | VIP | BRONZE | 하향 | 0 | 0 |
| 170 | 최서연 | GOLD | BRONZE | 하향 | 0 | 0 |
| 171 | 황민준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 174 | 정서연 | SILVER | BRONZE | 하향 | 0 | 0 |
| 177 | 안도윤 | VIP | BRONZE | 하향 | 0 | 0 |
| 179 | 강유진 | SILVER | BRONZE | 하향 | 0 | 0 |
| 182 | 최서연 | VIP | BRONZE | 하향 | 0 | 0 |
| 184 | 류하준 | VIP | BRONZE | 하향 | 0 | 0 |
| 188 | 최현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 189 | 홍민준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 190 | 신민준 | VIP | BRONZE | 하향 | 0 | 0 |
| 192 | 정다은 | VIP | BRONZE | 하향 | 0 | 0 |
| 193 | 서수아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 196 | 박주원 | VIP | BRONZE | 하향 | 0 | 0 |
| 197 | 홍서윤 | VIP | BRONZE | 하향 | 0 | 0 |
| 200 | 장지민 | VIP | BRONZE | 하향 | 0 | 0 |
| 204 | 윤유진 | GOLD | BRONZE | 하향 | 0 | 0 |
| 205 | 장채원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 207 | 장다은 | SILVER | BRONZE | 하향 | 0 | 0 |
| 209 | 한채원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 213 | 장하준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 215 | 한서윤 | SILVER | BRONZE | 하향 | 0 | 0 |
| 216 | 김서연 | GOLD | BRONZE | 하향 | 0 | 0 |
| 217 | 송수아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 219 | 조현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 220 | 이선우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 221 | 홍주원 | SILVER | BRONZE | 하향 | 0 | 0 |
| 222 | 류수아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 223 | 류유진 | VIP | BRONZE | 하향 | 0 | 0 |
| 224 | 김주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 226 | 송선우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 227 | 송예준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 228 | 최지아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 230 | 김예준 | VIP | BRONZE | 하향 | 0 | 0 |
| 239 | 한서윤 | GOLD | BRONZE | 하향 | 0 | 0 |
| 240 | 강서연 | VIP | BRONZE | 하향 | 0 | 0 |
| 243 | 신유진 | VIP | BRONZE | 하향 | 0 | 0 |
| 244 | 정다은 | GOLD | BRONZE | 하향 | 0 | 0 |
| 245 | 김시우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 246 | 정채원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 251 | 류지민 | VIP | BRONZE | 하향 | 0 | 0 |
| 252 | 송도윤 | GOLD | BRONZE | 하향 | 0 | 0 |
| 254 | 홍지민 | GOLD | BRONZE | 하향 | 0 | 0 |
| 255 | 권서윤 | GOLD | BRONZE | 하향 | 0 | 0 |
| 256 | 권유진 | GOLD | BRONZE | 하향 | 0 | 0 |
| 260 | 정현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 261 | 류지호 | VIP | BRONZE | 하향 | 0 | 0 |
| 262 | 정현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 268 | 장서윤 | SILVER | BRONZE | 하향 | 0 | 0 |
| 270 | 황지아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 272 | 류지민 | VIP | BRONZE | 하향 | 0 | 0 |
| 273 | 송하준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 274 | 류도윤 | GOLD | BRONZE | 하향 | 0 | 0 |
| 275 | 장하준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 279 | 윤지아 | VIP | BRONZE | 하향 | 0 | 0 |
| 284 | 박다은 | VIP | BRONZE | 하향 | 0 | 0 |
| 286 | 권다은 | VIP | BRONZE | 하향 | 0 | 0 |
| 288 | 임선우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 292 | 안예준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 294 | 신서윤 | VIP | BRONZE | 하향 | 0 | 0 |
| 297 | 송지호 | SILVER | BRONZE | 하향 | 0 | 0 |
| 298 | 최시우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 300 | 신서연 | GOLD | BRONZE | 하향 | 0 | 0 |
| 302 | 조현우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 305 | 황주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 311 | 황현우 | VIP | BRONZE | 하향 | 0 | 0 |
| 312 | 류지우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 315 | 권채원 | SILVER | BRONZE | 하향 | 0 | 0 |
| 318 | 김다은 | VIP | BRONZE | 하향 | 0 | 0 |
| 319 | 윤하은 | VIP | BRONZE | 하향 | 0 | 0 |
| 320 | 오지아 | VIP | BRONZE | 하향 | 0 | 0 |
| 322 | 박건우 | VIP | BRONZE | 하향 | 0 | 0 |
| 324 | 오선우 | VIP | BRONZE | 하향 | 0 | 0 |
| 326 | 정주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 330 | 박예준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 335 | 홍채원 | VIP | BRONZE | 하향 | 0 | 0 |
| 339 | 신수아 | VIP | BRONZE | 하향 | 0 | 0 |
| 340 | 김수아 | VIP | BRONZE | 하향 | 0 | 0 |
| 341 | 이건우 | VIP | BRONZE | 하향 | 0 | 0 |
| 343 | 윤하준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 344 | 서서연 | SILVER | BRONZE | 하향 | 0 | 0 |
| 347 | 권지호 | SILVER | BRONZE | 하향 | 0 | 0 |
| 349 | 권채원 | SILVER | BRONZE | 하향 | 0 | 0 |
| 353 | 류현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 356 | 김지아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 360 | 오예준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 362 | 조민준 | VIP | BRONZE | 하향 | 0 | 0 |
| 363 | 한민준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 364 | 류지호 | SILVER | BRONZE | 하향 | 0 | 0 |
| 365 | 이건우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 366 | 한민준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 368 | 신수아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 369 | 황지민 | SILVER | BRONZE | 하향 | 0 | 0 |
| 372 | 오지호 | VIP | BRONZE | 하향 | 0 | 0 |
| 374 | 조지민 | GOLD | BRONZE | 하향 | 0 | 0 |
| 376 | 장지민 | VIP | BRONZE | 하향 | 0 | 0 |
| 377 | 서예준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 382 | 장시우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 385 | 정지호 | SILVER | BRONZE | 하향 | 0 | 0 |
| 386 | 장하준 | VIP | BRONZE | 하향 | 0 | 0 |
| 389 | 신하은 | GOLD | BRONZE | 하향 | 0 | 0 |
| 390 | 서현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 392 | 홍예준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 394 | 정채원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 395 | 조하준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 399 | 안지아 | SILVER | BRONZE | 하향 | 0 | 0 |
| 401 | 서다은 | SILVER | BRONZE | 하향 | 0 | 0 |
| 403 | 홍채원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 406 | 박지우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 407 | 정현우 | VIP | BRONZE | 하향 | 0 | 0 |
| 410 | 권채원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 420 | 윤다은 | SILVER | BRONZE | 하향 | 0 | 0 |
| 424 | 이수아 | SILVER | BRONZE | 하향 | 0 | 0 |
| 428 | 윤주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 430 | 오지아 | VIP | BRONZE | 하향 | 0 | 0 |
| 434 | 송예준 | SILVER | BRONZE | 하향 | 0 | 0 |
| 436 | 신다은 | GOLD | BRONZE | 하향 | 0 | 0 |
| 438 | 홍시우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 445 | 최서연 | SILVER | BRONZE | 하향 | 0 | 0 |
| 446 | 최선우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 449 | 신시우 | VIP | BRONZE | 하향 | 0 | 0 |
| 450 | 윤주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 454 | 오하은 | VIP | BRONZE | 하향 | 0 | 0 |
| 459 | 류다은 | SILVER | BRONZE | 하향 | 0 | 0 |
| 460 | 조지아 | SILVER | BRONZE | 하향 | 0 | 0 |
| 465 | 장유진 | GOLD | BRONZE | 하향 | 0 | 0 |
| 466 | 임시우 | VIP | BRONZE | 하향 | 0 | 0 |
| 467 | 박채원 | VIP | BRONZE | 하향 | 0 | 0 |
| 468 | 류다은 | GOLD | BRONZE | 하향 | 0 | 0 |
| 470 | 서지우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 471 | 안주원 | GOLD | BRONZE | 하향 | 0 | 0 |
| 472 | 최민준 | VIP | BRONZE | 하향 | 0 | 0 |
| 474 | 권하은 | GOLD | BRONZE | 하향 | 0 | 0 |
| 477 | 안현우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 480 | 김채원 | VIP | BRONZE | 하향 | 0 | 0 |
| 482 | 서예준 | VIP | BRONZE | 하향 | 0 | 0 |
| 484 | 황지우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 489 | 정시우 | SILVER | BRONZE | 하향 | 0 | 0 |
| 490 | 류하준 | GOLD | BRONZE | 하향 | 0 | 0 |
| 494 | 조지우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 497 | 정수아 | GOLD | BRONZE | 하향 | 0 | 0 |
| 500 | 윤시우 | GOLD | BRONZE | 하향 | 0 | 0 |
| 242 | 최지아 | SILVER | VIP | 상향 | 1 | 89,285,000 |
| 235 | 홍선우 | BRONZE | VIP | 상향 | 1 | 7,560,000 |
| 154 | 장주원 | BRONZE | VIP | 상향 | 1 | 6,216,000 |
| 64 | 한주원 | SILVER | VIP | 상향 | 1 | 5,447,000 |
| 295 | 최하은 | GOLD | VIP | 상향 | 1 | 4,894,000 |
| 80 | 이민준 | BRONZE | VIP | 상향 | 1 | 4,555,000 |
| 24 | 최서윤 | BRONZE | GOLD | 상향 | 1 | 2,580,000 |
| 53 | 한하준 | BRONZE | GOLD | 상향 | 1 | 2,352,000 |
| 25 | 홍채원 | SILVER | GOLD | 상향 | 1 | 2,346,800 |
| 116 | 윤예준 | BRONZE | GOLD | 상향 | 1 | 1,797,000 |
| 375 | 권현우 | BRONZE | GOLD | 상향 | 1 | 1,797,000 |

> 규칙상 등급과 다른 회원만 표시했다. 구매확정 주문이 없는 회원은 0원이므로 BRONZE가 된다. 이관 주문이 적어 하향 대상이 많다.

### R3-요약. 등급 재산정 요약(현재 등급 × 규칙상 등급 인원수)

```sql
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
```

결과: 4행

| 현재 등급 | → BRONZE | → SILVER | → GOLD | → VIP | 변경 대상 | 합계 |
|---|---:|---:|---:|---:|---:|---:|
| BRONZE | 134 | 0 | 4 | 3 | 7 | 141 |
| SILVER | 55 | 1 | 1 | 2 | 58 | 59 |
| GOLD | 91 | 1 | 1 | 1 | 93 | 94 |
| VIP | 65 | 0 | 0 | 0 | 65 | 65 |

## R4. 쿠폰별 사용 건수, 총 할인액, 쿠폰 사용 주문의 평균 객단가

기준:

- 사용: 쿠폰을 적용한 주문 중 취소되지 않은 주문(취소하면 쿠폰이 복원되므로 제외, 반품은 사용으로 셈)
- 평균 객단가: 쿠폰 사용 주문의 실결제액(총액 − 할인) 평균. 참고로 할인 전 주문금액 평균도 함께 표시
- 사용 실적이 있는 쿠폰만 표시

```sql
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
```

결과: 0행

_(조건을 만족하는 행 없음)_

> 결과가 **없다**. 기존 데이터에서 쿠폰을 쓴 주문 789건이 3단계 이관에서 모두 보류됐기 때문이다(쿠폰 유효기간 밖 사용, 할인액 불일치, 총액 불일치 등). 쿼리는 이관된 주문을 기준으로 정상 동작하며, 보류 주문을 정리해 다시 이관하면 값이 나온다.

### R4-참고. 쿠폰 사용 주문의 이관 상태(R4가 비어 있는 이유 확인용)

기준:

- hold_orders는 3단계에서 보류한 원본 주문이다(규칙 검증을 통과하지 못한 데이터이므로 R4 집계에는 쓰지 않음)

```sql
--   hold_orders는 3단계에서 보류한 원본 주문이다(규칙 검증을 통과하지 못한 데이터이므로 R4 집계에는 쓰지 않음)
SELECT '이관됨(orders)'          AS "구분", count(*) AS "쿠폰 사용 주문 수" FROM orders      WHERE member_coupon_id IS NOT NULL
UNION ALL
SELECT '보류됨(hold_orders)',     count(*)                                FROM hold_orders WHERE coupon_id IS NOT NULL;
```

결과: 2행

| 구분 | 쿠폰 사용 주문 수 |
|---|---:|
| 이관됨(orders) | 0 |
| 보류됨(hold_orders) | 789 |

## R5. 평균 배송 소요일(결제→도착) 택배사별 비교

기준:

- 대상: 배송완료(도착일 있음) 배송. 반송은 제외
- 소요일: 도착일 − 결제일(완료 결제의 한국 시각 날짜), 일 단위

```sql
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
```

결과: 7행

| 택배사 | 배송 건수 | 평균 소요일 | 최소 | 최대 |
|---|---:|---:|---:|---:|
| 한진택배 | 7 | 3.29 | 2 | 6 |
| 로젠 | 18 | 3.5 | 1 | 7 |
| 우체국 | 26 | 3.62 | 0 | 7 |
| CJ대한통운 | 54 | 4.13 | 0 | 7 |
| 쿠팡 | 15 | 4.13 | 2 | 6 |
| 롯데택배 | 10 | 4.9 | 3 | 7 |
| 전체 | 130 | 3.95 | 0 | 7 |

## R6. 평점 4.5 이상 + 리뷰 10개 이상 상품

기준:

- 리뷰는 구매 건(주문상세)에 연결되어 있으므로 주문상세의 상품으로 묶는다

```sql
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
```

결과: 0행

_(조건을 만족하는 행 없음)_

> 조건을 만족하는 상품이 **없다**. 이관된 리뷰가 적어서 상품당 리뷰가 최대 2개이기 때문이다(아래 R6-참고 표).

### R6-참고. 리뷰 수 분포(R6 조건 충족 여부 확인용)

```sql
SELECT n                 AS "상품당 리뷰 수",
       count(*)          AS "상품 수",
       count(*) FILTER (WHERE avg_rating >= 4.5) AS "그중 평점 4.5 이상"
FROM (SELECT d.product_id, count(*) AS n, avg(r.rating) AS avg_rating
      FROM review r JOIN order_detail d ON d.detail_id = r.detail_id
      GROUP BY d.product_id) x
GROUP BY n
ORDER BY n;
```

결과: 2행

| 상품당 리뷰 수 | 상품 수 | 그중 평점 4.5 이상 |
|---:|---:|---:|
| 1 | 48 | 8 |
| 2 | 8 | 3 |

## R7. 장바구니에 7일 이상 담겨 있지만 구매하지 않은 상품 TOP 10

기준:

- 방치: 담은 날짜(한국 시각)가 기준일 7일 전(2026-11-26) 이하
- 미구매: 담은 이후 해당 회원이 그 상품을 주문(취소 제외)한 적 없음
- 대상: 탈퇴하지 않은 회원
- 순위: 방치한 회원 수 → 총 수량 → 상품 ID

```sql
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
```

결과: 10행

| 상품ID | 상품명 | 판매 상태 | 담아 둔 회원 수 | 총 수량 | 평균 경과일 |
|---:|---|---|---:|---:|---:|
| 18 | 씽크패드 X1 | 판매중 | 9 | 26 | 300 |
| 253 | 니트 화이트 | 판매중 | 8 | 30 | 286 |
| 297 | 스니커즈 2024 | 판매중지 | 8 | 24 | 271 |
| 300 | 스니커즈 화이트 | 판매중지 | 8 | 19 | 175 |
| 164 | 로봇청소기 화이트 | 판매중지 | 7 | 27 | 257 |
| 228 | 씽크패드 X1 화이트 | 판매중 | 7 | 22 | 236 |
| 150 | 27인치 QHD 모니터 블랙 | 판매중 | 6 | 26 | 165 |
| 295 | 러닝화 | 판매중지 | 6 | 20 | 225 |
| 223 | 무선 이어폰 2024 | 판매중지 | 6 | 19 | 254 |
| 183 | 단백질바 12입 라이트 | 판매중지 | 6 | 15 | 197 |
