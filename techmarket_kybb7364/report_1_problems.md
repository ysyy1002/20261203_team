# TechMarket 기존 DB 문제점 보고서 (1단계)

## 개요

- 대상: PostgreSQL `techmarket` DB, `techmarket` 스키마의 10개 테이블
- 방법: 비즈니스 규칙별 위반을 찾는 SELECT 쿼리를 **읽기 전용 트랜잭션**에서 실행해 건수를 셌다. 데이터는 수정하지 않았다.
- 전체 쿼리: [`queries_1_problems.sql`](queries_1_problems.sql) (문제 ID로 찾을 수 있다)
- **가정**: 별도의 비즈니스 규칙 문서를 받지 못해, 일반적인 쇼핑몰 규칙을 가정하고 각 문제의 `규칙` 칸에 적었다. 실제 규칙과 다르면 해당 항목을 조정해야 한다.
- 상태값 표기 혼재 항목은 기존 데이터에서 가장 많이 쓰인 한글 표기를 표준으로 보고, 그 밖의 표기를 건수로 셌다.
- 쿼리의 `DT(컬럼)`은 여러 형식(YYYY-MM-DD, YYYY/MM/DD, MM-DD-YYYY, YYYYMMDD, YY.MM.DD 등)이 섞인 varchar 날짜를 date로 바꾸는 CASE 식을 줄여 쓴 것이다. 해석할 수 없는 값은 NULL로 처리해 비교에서 빠진다. 전체 식은 SQL 파일에 있다.

### 테이블별 행 수

| 테이블 | 행 수 |
|---|---:|
| member | 500 |
| category | 31 |
| product | 300 |
| coupon | 50 |
| cart | 1,350 |
| orders | 3,000 |
| order_detail | 8,870 |
| payment | 3,220 |
| delivery | 2,790 |
| review | 1,500 |

### 영역별 요약

| 영역 | 문제 항목 수 | 위반이 발견된 항목 |
|---|---:|---:|
| 공통 | 3 | 3 |
| 회원 | 14 | 13 |
| 카테고리 | 6 | 6 |
| 상품 | 11 | 11 |
| 쿠폰 | 6 | 6 |
| 장바구니 | 6 | 6 |
| 주문 | 23 | 21 |
| 결제 | 11 | 11 |
| 배송 | 14 | 12 |
| 리뷰 | 10 | 10 |

## 공통

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| S01 | **기본키(PK)가 없는 테이블**<br>규칙: 모든 테이블은 PK로 행을 식별한다 | `SELECT count(*) FROM information_schema.tables t WHERE t.table_schema='techmarket' AND t.table_type='BASE TABLE' AND NOT EXISTS (SELECT 1 FROM information_schema.table_constraints c WHERE c.table_schema=t.table_schema AND c.table_name=t.table_name AND c.constraint_type='PRIMARY KEY')` | 7 개 테이블 | category, coupon, cart, orders, payment, delivery, review에 PK를 추가한다. cart는 (member_id, product_id) 복합 PK나 별도 cart_id를 둔다. |
| S02 | **다른 테이블을 참조하는 컬럼에 외래키(FK)가 없음(스키마 전체 FK 0개)**<br>규칙: 테이블 간 참조는 FK로 보장한다 | `SELECT count(*) FROM information_schema.columns c WHERE c.table_schema='techmarket' AND c.column_name IN ('member_id','product_id','order_id','coupon_id','cat_id','parent_id') AND (c.table_name, c.column_name) NOT IN (('member','member_id'),('product','product_id'),('orders','order_id'),('coupon','coupon_id'),('category','cat_id')) AND NOT EXISTS (SELECT 1 FROM information_schema.key_column_usage k JOIN information_schema.table_constraints t ON t.constraint_name=k.constraint_name AND t.table_schema=k.table_schema WHERE t.constraint_type='FOREIGN KEY' AND k.table_schema=c.table_schema AND k.table_name=c.table_name AND k.column_name=c.column_name)` | 12 개 참조 컬럼 | 고아 데이터를 정리한 뒤 member·product·category·coupon·orders를 참조하는 FK를 모두 선언한다. |
| S03 | **날짜·금액·포인트를 문자형(varchar)으로 저장**<br>규칙: 날짜는 DATE/TIMESTAMP, 금액은 숫자형으로 저장한다 | `SELECT count(*) FROM information_schema.columns WHERE table_schema='techmarket' AND data_type='character varying' AND (column_name ~ '(date\|birth)$' OR column_name IN ('price','point'))` | 13 개 컬럼 | 날짜는 DATE/TIMESTAMP, 금액·포인트는 INTEGER/BIGINT/NUMERIC으로 바꾼다. 이관할 때 아래 각 항목의 형식 정규화를 함께 한다. |

## 회원

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| M01 | **이메일 중복**<br>규칙: 이메일(로그인 ID)은 회원마다 유일해야 한다 | `SELECT count(*) FROM member m WHERE EXISTS (SELECT 1 FROM member x WHERE lower(trim(x.email))=lower(trim(m.email)) AND x.member_id<>m.member_id)` | 66 명(중복 그룹 소속) | 중복 계정을 확인해 병합하거나 정리한 뒤 email에 UNIQUE NOT NULL을 건다(대소문자를 구분하지 않으려면 lower(email) 유니크 인덱스). |
| M02 | **이메일 누락 또는 형식 오류**<br>규칙: 이메일은 필수이고 올바른 형식이어야 한다 | `SELECT count(*) FROM member WHERE email IS NULL OR email !~ '^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$'` | 6 명 | NOT NULL과 형식 CHECK를 추가한다. |
| M03 | **비밀번호 평문 저장**<br>규칙: 비밀번호는 단방향 해시(bcrypt 등)로 저장한다 | `SELECT count(*) FROM member WHERE password !~ '^\$2[aby]\$\d{2}\$.{53}$'` | 500 명 | bcrypt나 argon2 해시로 저장한다. 기존 평문은 해시로 바꾸거나 비밀번호를 재설정하게 한다. |
| M04 | **전화번호를 bigint로 저장해 앞자리 0이 사라짐**<br>규칙: 전화번호는 '010-0000-0000' 문자열로 저장한다 | `SELECT count(*) FROM member WHERE phone IS NOT NULL AND phone::text !~ '^0'` | 500 명 | phone을 varchar(13)으로 바꾸고 '0' \|\| phone 으로 복원한 뒤 하이픈 형식으로 통일한다. CHECK 제약을 추가한다. |
| M05 | **생년월일 형식 혼재(YYYY-MM-DD가 아님)**<br>규칙: 날짜는 한 가지 형식(DATE)으로 저장한다 | `SELECT count(*) FROM member WHERE birth IS NULL OR birth !~ '^\d{4}-\d{2}-\d{2}$'` | 290 명 | DATE 타입으로 바꾸고 형식별로 변환한다. YY.MM.DD처럼 세기가 모호한 값은 따로 확인한다. |
| M06 | **생년월일이 날짜로 해석되지 않음('미입력', '0000-00-00' 등)**<br>규칙: 값이 없으면 NULL이고, 있으면 실제 존재하는 날짜여야 한다 | `SELECT count(*) FROM member WHERE birth IS NOT NULL AND DT(birth) IS NULL` | 4 명 | 의미 없는 값은 NULL로 바꾸고 DATE 타입으로 막는다. |
| M07 | **가입일 형식 혼재**<br>규칙: 날짜는 한 가지 형식(DATE)으로 저장한다 | `SELECT count(*) FROM member WHERE join_date IS NULL OR join_date !~ '^\d{4}-\d{2}-\d{2}$'` | 292 명 | join_date를 TIMESTAMP NOT NULL DEFAULT now()로 바꾼다. |
| M08 | **가입일이 오늘 이후(미래)**<br>규칙: 가입일은 현재 시각보다 늦을 수 없다 | `SELECT count(*) FROM member WHERE DT(join_date) > CURRENT_DATE` | 0 명 | 원본을 확인해 바로잡고 CHECK(join_date <= now())를 추가한다. |
| M09 | **회원 등급 표기 혼재 또는 누락(Gold/GOLD/골드, vip/VIP, 실버, 일반, 빈값, NULL)**<br>규칙: 등급은 BRONZE/SILVER/GOLD/VIP 중 하나다 | `SELECT count(*) FROM member WHERE grade IS NULL OR grade NOT IN ('BRONZE','SILVER','GOLD','VIP')` | 318 명 | 등급 코드 테이블(grade)을 만들고 FK로 연결한다. '일반', 빈값, NULL은 기본 등급(BRONZE)으로 매핑한다. |
| M10 | **포인트를 문자형으로 저장(콤마, 'P' 접미사, NULL 혼재)**<br>규칙: 포인트는 0 이상의 정수다 | `SELECT count(*) FROM member WHERE point IS NULL OR point !~ '^-?\d+$'` | 288 명 | 콤마와 'P'를 없애고 INTEGER NOT NULL DEFAULT 0으로 바꾼다. |
| M11 | **포인트 음수**<br>규칙: 포인트는 0 이상이어야 한다 | `SELECT count(*) FROM member WHERE point ~ '^-'` | 107 명 | CHECK(point >= 0)을 추가한다. 포인트 적립·사용 이력 테이블을 두고 잔액은 이력에서 계산한다. |
| M12 | **보유 쿠폰을 콤마 문자열로 저장(1정규형 위반)**<br>규칙: 회원과 쿠폰의 관계는 별도 테이블로 관리한다 | `SELECT count(*) FROM member WHERE coupon_list LIKE '%,%'` | 318 명 | member_coupon(member_id, coupon_id, issued_at, used_at, order_id) 테이블로 분리한다. |
| M13 | **보유 쿠폰 목록에 없는 쿠폰 ID가 들어 있음**<br>규칙: 보유 쿠폰은 실제로 존재하는 쿠폰이어야 한다 | `SELECT count(*) FROM member m CROSS JOIN LATERAL unnest(string_to_array(m.coupon_list, ',')) AS t(cid) WHERE trim(t.cid) <> '' AND NOT EXISTS (SELECT 1 FROM coupon c WHERE c.coupon_id::text = trim(t.cid))` | 205 건(회원-쿠폰 쌍) | member_coupon으로 이관할 때 존재하지 않는 쿠폰은 제외하고 FK로 막는다. |
| M14 | **탈퇴 여부 표기 혼재(0/1/Y/N/NULL)**<br>규칙: 탈퇴 여부는 Y/N 중 하나다 | `SELECT count(*) FROM member WHERE is_deleted IS NULL OR is_deleted NOT IN ('Y','N')` | 173 명 | BOOLEAN NOT NULL DEFAULT false로 바꾼다(1→true, 0→false). 탈퇴일(deleted_at)도 함께 둔다. |

## 카테고리

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| C01 | **cat_id 중복(PK 없음)**<br>규칙: 카테고리 ID는 유일해야 한다 | `SELECT count(*) FROM category WHERE cat_id IN (SELECT cat_id FROM category GROUP BY cat_id HAVING count(*) > 1)` | 2 행 | 중복 행 하나에 새 ID를 주고, 그 ID를 참조하는 상품을 다시 매핑한 뒤 PK를 건다. |
| C02 | **존재하지 않는 상위 카테고리 참조(parent_id=99 등)**<br>규칙: 상위 카테고리는 실제로 존재해야 한다 | `SELECT count(*) FROM category c WHERE c.parent_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM category p WHERE p.cat_id = c.parent_id)` | 1 행 | 올바른 상위로 고치거나 최상위(NULL)로 바꾸고 자기참조 FK를 건다. |
| C03 | **상위-하위 순환 참조(3 ↔ 29)**<br>규칙: 카테고리 계층에는 순환이 없어야 한다 | `WITH RECURSIVE walk(start_id, cur, depth) AS (SELECT cat_id, parent_id, 1 FROM category WHERE parent_id IS NOT NULL UNION ALL SELECT w.start_id, c.parent_id, w.depth + 1 FROM walk w JOIN category c ON c.cat_id = w.cur WHERE w.depth < 20 AND c.parent_id IS NOT NULL) SELECT count(DISTINCT start_id) FROM walk WHERE cur = start_id` | 2 개 카테고리 | 순환을 끊어 트리로 만든다. 계층을 바꿀 때 순환을 검사하는 트리거를 두거나, 깊이를 고정(대/중분류)한다. |
| C04 | **같은 이름의 카테고리 중복(가전×2, 노트북×2)**<br>규칙: 카테고리명은 같은 계층 안에서 중복되지 않는다 | `SELECT count(*) FROM category c WHERE (SELECT count(*) FROM category x WHERE trim(x.cat_name) = trim(c.cat_name)) > 1` | 4 행 | 중복 카테고리를 하나로 합치고 상품을 다시 매핑한다. UNIQUE(parent_id, cat_name)을 건다('디지털'과 '디지털기기'처럼 뜻이 같은 것도 함께 검토). |
| C05 | **카테고리명 앞뒤 공백('노트북 ')**<br>규칙: 이름에 앞뒤 공백이 없어야 한다 | `SELECT count(*) FROM category WHERE cat_name <> trim(cat_name)` | 1 행 | trim으로 정리하고 CHECK(cat_name = trim(cat_name))을 추가한다. |
| C06 | **사용 여부 표기 혼재(1/Y/y/N)**<br>규칙: 사용 여부는 Y/N 중 하나다 | `SELECT count(*) FROM category WHERE use_yn IS NULL OR use_yn NOT IN ('Y','N')` | 14 행 | BOOLEAN NOT NULL DEFAULT true로 바꾼다. |

## 상품

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| P01 | **상품의 카테고리명(category 컬럼)이 cat_id의 카테고리명과 다름**<br>규칙: 카테고리는 cat_id 하나로만 관리한다(중복 저장 금지) | `SELECT count(*) FROM product p WHERE NOT EXISTS (SELECT 1 FROM category c WHERE c.cat_id = p.cat_id AND trim(c.cat_name) = trim(p.category))` | 57 개 상품 | 어느 쪽이 맞는지 확인해 cat_id를 바로잡고 category 텍스트 컬럼은 삭제한다. |
| P02 | **존재하지 않는 카테고리 참조 또는 카테고리 없음**<br>규칙: 상품은 반드시 존재하는 카테고리에 속한다 | `SELECT count(*) FROM product p WHERE p.cat_id IS NULL OR NOT EXISTS (SELECT 1 FROM category c WHERE c.cat_id = p.cat_id)` | 4 개 상품 | cat_id NOT NULL과 FK를 추가한다. |
| P03 | **중복된 cat_id(3)를 참조해 카테고리를 특정할 수 없음**<br>규칙: 참조하는 카테고리가 하나로 결정되어야 한다 | `SELECT count(*) FROM product WHERE cat_id IN (SELECT cat_id FROM category GROUP BY cat_id HAVING count(*) > 1)` | 12 개 상품 | C01을 해결한 뒤 해당 상품의 cat_id를 다시 지정한다. |
| P04 | **하위 카테고리가 있는 상위 카테고리에 직접 등록**<br>규칙: 상품은 최하위(말단) 카테고리에만 등록한다 | `SELECT count(*) FROM product p WHERE EXISTS (SELECT 1 FROM category c WHERE c.parent_id = p.cat_id)` | 18 개 상품 | 말단 카테고리로 다시 지정한다. 등록 시 말단인지 검사하는 로직이나 트리거를 둔다. |
| P05 | **사용 중지(N) 카테고리의 상품이 판매 중**<br>규칙: 사용 중지된 카테고리의 상품은 판매하지 않는다 | `SELECT count(*) FROM product p JOIN category c ON c.cat_id = p.cat_id WHERE upper(c.use_yn) = 'N' AND p.status IN ('판매중','SALE')` | 15 개 상품 | 카테고리를 사용 중지할 때 소속 상품을 판매 중지하거나 다른 카테고리로 옮긴다. |
| P06 | **정가를 문자형으로 저장(콤마, '원' 혼재)**<br>규칙: 가격은 숫자형이다 | `SELECT count(*) FROM product WHERE price IS NULL OR price !~ '^\d+$'` | 160 개 상품 | 콤마와 '원'을 없애고 INTEGER NOT NULL CHECK(price > 0)으로 바꾼다. |
| P07 | **판매가가 정가보다 비쌈**<br>규칙: 판매가는 정가 이하다 | `SELECT count(*) FROM product WHERE price ~ '\d' AND sale_price > regexp_replace(price, '[^0-9]', '', 'g')::bigint` | 32 개 상품 | 가격을 바로잡고 CHECK(sale_price <= price)를 추가한다. |
| P08 | **재고 음수**<br>규칙: 재고는 0 이상이다 | `SELECT count(*) FROM product WHERE stock < 0` | 40 개 상품 | 재고를 바로잡고 CHECK(stock >= 0)을 추가한다. 주문할 때 재고 차감을 트랜잭션으로 처리한다. |
| P09 | **판매 상태 표기 혼재(1/SALE/soldout/중지 등)**<br>규칙: 판매 상태는 판매중/품절/판매중지 중 하나다 | `SELECT count(*) FROM product WHERE status IS NULL OR status NOT IN ('판매중','품절','판매중지')` | 155 개 상품 | 상태 코드를 표준화한다(CHECK 또는 코드 테이블). 의미가 불명확한 '1'은 업무 담당자에게 확인한다. |
| P10 | **판매 상태와 재고가 맞지 않음(품절인데 재고 있음, 판매중인데 재고 0 이하)**<br>규칙: 품절 여부는 재고와 일치해야 한다 | `SELECT count(*) FROM product WHERE (status IN ('품절','soldout') AND stock > 0) OR (status IN ('판매중','SALE') AND stock <= 0)` | 118 개 상품 | 품절을 재고에서 파생시키거나(stock = 0), 재고가 바뀔 때 상태를 함께 갱신한다. |
| P11 | **등록일 형식 혼재**<br>규칙: 날짜는 한 가지 형식(DATE)으로 저장한다 | `SELECT count(*) FROM product WHERE reg_date IS NULL OR reg_date !~ '^\d{4}-\d{2}-\d{2}$'` | 152 개 상품 | TIMESTAMP NOT NULL DEFAULT now()로 바꾼다. |

## 쿠폰

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| CP01 | **할인 유형 표기 혼재(%, rate, RATE, 원, AMT)**<br>규칙: 할인 유형은 RATE(정률)/AMT(정액) 중 하나다 | `SELECT count(*) FROM coupon WHERE discount_type IS NULL OR discount_type NOT IN ('RATE','AMT')` | 33 개 쿠폰 | %·rate는 RATE로, 원은 AMT로 매핑하고 CHECK를 건다. discount_rate에 금액도 들어 있으므로 컬럼명을 discount_value로 바꾼다. |
| CP02 | **정률 쿠폰의 할인율이 1~100% 범위를 벗어나거나, 할인값이 0 이하**<br>규칙: 정률은 1~100%, 정액은 0보다 커야 한다 | `SELECT count(*) FROM coupon WHERE discount_rate IS NULL OR discount_rate <= 0 OR (upper(discount_type) IN ('RATE','%') AND discount_rate > 100)` | 4 개 쿠폰 | 유형별 CHECK 제약을 추가한다. |
| CP03 | **시작일이 종료일보다 늦음**<br>규칙: 유효기간 시작일은 종료일 이전이다 | `SELECT count(*) FROM coupon WHERE DT(start_date) > DT(end_date)` | 7 개 쿠폰 | 기간을 바로잡고 CHECK(start_date <= end_date)를 추가한다. |
| CP04 | **정액 할인액이 최소 주문금액 이상(0원 이하 결제 가능)**<br>규칙: 정액 할인액은 최소 주문금액보다 작아야 한다 | `SELECT count(*) FROM coupon WHERE upper(discount_type) IN ('AMT','원') AND discount_rate >= min_order` | 4 개 쿠폰 | min_order를 할인액보다 크게 조정하고 CHECK를 추가한다. 결제금액이 0원 이상이 되도록 보장한다. |
| CP05 | **최소 주문금액 누락 또는 음수**<br>규칙: 최소 주문금액은 0 이상이다 | `SELECT count(*) FROM coupon WHERE min_order IS NULL OR min_order < 0` | 7 개 쿠폰 | NOT NULL DEFAULT 0과 CHECK(min_order >= 0)을 추가한다. |
| CP06 | **유효기간 날짜 형식 혼재**<br>규칙: 날짜는 한 가지 형식(DATE)으로 저장한다 | `SELECT count(*) FROM coupon WHERE start_date IS NULL OR end_date IS NULL OR start_date !~ '^\d{4}-\d{2}-\d{2}$' OR end_date !~ '^\d{4}-\d{2}-\d{2}$'` | 38 개 쿠폰 | DATE 타입으로 바꾼다. |

## 장바구니

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| CA01 | **같은 회원·같은 상품이 여러 행으로 중복**<br>규칙: 한 회원의 장바구니에 같은 상품은 한 행(수량으로 관리)이다 | `SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM cart GROUP BY member_id, product_id HAVING count(*) > 1) t` | 156 행(초과분) | 수량을 합쳐 한 행으로 만들고 PK(member_id, product_id)를 건다. |
| CA02 | **수량이 0 이하이거나 누락**<br>규칙: 수량은 1 이상이다 | `SELECT count(*) FROM cart WHERE qty IS NULL OR qty <= 0` | 34 행 | 해당 행을 정리하고 CHECK(qty >= 1)을 추가한다. |
| CA03 | **존재하지 않는 회원의 장바구니**<br>규칙: 장바구니는 존재하는 회원에 속한다 | `SELECT count(*) FROM cart c WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = c.member_id)` | 34 행 | 고아 행을 정리하고 FK(member_id)를 건다. |
| CA04 | **존재하지 않는 상품이 담김**<br>규칙: 장바구니 상품은 존재하는 상품이다 | `SELECT count(*) FROM cart c WHERE NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = c.product_id)` | 33 행 | 고아 행을 정리하고 FK(product_id)를 건다. |
| CA05 | **탈퇴 회원의 장바구니가 남아 있음**<br>규칙: 탈퇴하면 장바구니를 비운다 | `SELECT count(*) FROM cart c JOIN member m ON m.member_id = c.member_id WHERE m.is_deleted IN ('Y','1')` | 302 행 | 탈퇴 처리할 때 장바구니를 삭제한다. |
| CA06 | **담은 날짜 형식 혼재**<br>규칙: 날짜는 한 가지 형식(TIMESTAMP)으로 저장한다 | `SELECT count(*) FROM cart WHERE add_date IS NULL OR add_date !~ '^\d{4}-\d{2}-\d{2}$'` | 776 행 | TIMESTAMP NOT NULL DEFAULT now()로 바꾼다. |

## 주문

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| O01 | **order_id 중복 또는 NULL(PK 없음)**<br>규칙: 주문 ID는 유일하다 | `SELECT count(*) FROM orders o WHERE o.order_id IS NULL OR (SELECT count(*) FROM orders x WHERE x.order_id = o.order_id) > 1` | 6 행 | 중복을 정리하고 PK를 건다(IDENTITY). |
| O02 | **존재하지 않는 회원의 주문**<br>규칙: 주문자는 존재하는 회원이다 | `SELECT count(*) FROM orders o WHERE o.member_id IS NULL OR NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = o.member_id)` | 254 건 | 원본 회원을 찾아 연결하거나 별도로 보관하고 FK를 건다. |
| O03 | **주문의 회원명이 회원 테이블과 다름(중복 저장 불일치)**<br>규칙: 회원 정보는 member 한 곳에서 관리한다 | `SELECT count(*) FROM orders o JOIN member m ON m.member_id = o.member_id WHERE o.member_name IS DISTINCT FROM m.name` | 219 건 | member_name·member_phone을 orders에서 빼거나, 주문 시점의 스냅샷이라면 컬럼명을 orderer_name 등으로 바꿔 용도를 분명히 한다. |
| O04 | **주문자 연락처 형식 혼재(하이픈 유무, 앞자리 0 누락)**<br>규칙: 전화번호는 '010-0000-0000' 형식이다 | `SELECT count(*) FROM orders WHERE member_phone IS NULL OR member_phone !~ '^010-\d{4}-\d{4}$'` | 1,987 건 | 형식을 정규화하고 CHECK를 추가한다. |
| O05 | **주문일시 형식 혼재(4가지 형식)**<br>규칙: 주문일시는 TIMESTAMP다 | `SELECT count(*) FROM orders WHERE order_date IS NULL OR order_date !~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$'` | 2,260 건 | TIMESTAMP NOT NULL로 바꾼다. 시간이 없는 값은 00:00으로 처리하고 그 사실을 기록한다. |
| O06 | **주문일이 오늘 이후(미래)**<br>규칙: 주문일은 현재보다 늦을 수 없다 | `SELECT count(*) FROM orders WHERE DT(order_date) > CURRENT_DATE` | 0 건 | 원본을 확인하고 CHECK(order_date <= now())를 추가한다. |
| O07 | **주문 상태 표기 혼재(DONE/PAID/SHIPPING/숫자 등)**<br>규칙: 주문 상태는 주문완료/결제완료/배송준비/배송중/배송완료/취소/반품 중 하나다 | `SELECT count(*) FROM orders WHERE status IS NULL OR status NOT IN ('주문완료','결제완료','배송준비','배송중','배송완료','취소','반품')` | 1,266 건 | 상태 코드 테이블이나 CHECK로 표준화한다. |
| O08 | **의미를 알 수 없는 숫자 상태값('3', '5')**<br>규칙: 상태값은 의미가 정의된 코드여야 한다 | `SELECT count(*) FROM orders WHERE status ~ '^\d+$'` | 521 건 | 레거시 코드표를 확인해 매핑한다. 확인되지 않으면 결제·배송 데이터로 상태를 추정한다. |
| O09 | **주문 총액이 주문상세 소계의 합과 다름**<br>규칙: 총액 = 주문상세 소계의 합 | `SELECT count(*) FROM orders o WHERE o.total_price IS DISTINCT FROM (SELECT sum(d.subtotal) FROM order_detail d WHERE d.order_id = o.order_id)` | 453 건 | 총액을 상세에서 다시 계산한다. 총액은 저장하지 않고 계산하거나, 상세가 바뀔 때 함께 갱신한다. |
| O10 | **주문상세가 없는 주문**<br>규칙: 주문에는 상품이 1개 이상 있다 | `SELECT count(*) FROM orders o WHERE NOT EXISTS (SELECT 1 FROM order_detail d WHERE d.order_id = o.order_id)` | 0 건 | 빈 주문을 확인해 정리한다. 주문과 상세를 한 트랜잭션으로 생성한다. |
| O11 | **존재하지 않는 쿠폰을 사용**<br>규칙: 사용한 쿠폰은 존재하는 쿠폰이다 | `SELECT count(*) FROM orders o WHERE o.coupon_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM coupon c WHERE c.coupon_id = o.coupon_id)` | 163 건 | FK(coupon_id)를 건다. |
| O12 | **쿠폰 없이 할인 금액이 있음**<br>규칙: 할인은 쿠폰이 있을 때만 적용된다 | `SELECT count(*) FROM orders WHERE coupon_id IS NULL AND coalesce(discount, 0) <> 0` | 83 건 | CHECK(coupon_id IS NOT NULL OR discount = 0)을 추가한다(다른 할인 수단이 있다면 할인 내역 테이블로 분리). |
| O13 | **할인 금액이 음수이거나 주문 총액보다 큼**<br>규칙: 0 ≤ 할인 ≤ 총액 | `SELECT count(*) FROM orders WHERE discount < 0 OR discount > total_price` | 206 건 | CHECK 제약을 추가한다. |
| O14 | **쿠폰 유효기간 밖에서 쿠폰 사용**<br>규칙: 쿠폰은 유효기간 안에서만 사용할 수 있다 | `SELECT count(*) FROM orders o JOIN coupon c ON c.coupon_id = o.coupon_id WHERE DT(o.order_date) < DT(c.start_date) OR DT(o.order_date) > DT(c.end_date)` | 621 건 | 주문 생성 로직에서 유효기간을 검사한다(쿠폰 적용 API, 트리거). |
| O15 | **최소 주문금액 미달인데 쿠폰 사용**<br>규칙: 주문 총액이 쿠폰 최소 주문금액 이상일 때만 사용할 수 있다 | `SELECT count(*) FROM orders o JOIN coupon c ON c.coupon_id = o.coupon_id WHERE o.total_price < c.min_order` | 28 건 | 주문 생성 로직에서 최소 주문금액을 검사한다. |
| O16 | **할인 금액이 쿠폰 규칙으로 계산한 값과 다름**<br>규칙: 정률은 총액×할인율, 정액은 할인액(총액 한도) | `SELECT count(*) FROM orders o JOIN coupon c ON c.coupon_id = o.coupon_id WHERE o.discount <> CASE WHEN upper(c.discount_type) IN ('RATE','%') THEN floor(o.total_price * c.discount_rate / 100.0) ELSE least(c.discount_rate, o.total_price) END` | 592 건 | 할인 계산을 한 곳(서버 로직)에서만 하고, 적용한 쿠폰 조건을 주문에 스냅샷으로 남긴다. |
| O17 | **보유하지 않은 쿠폰을 사용**<br>규칙: 회원이 보유한 쿠폰만 사용할 수 있다 | `SELECT count(*) FROM orders o JOIN member m ON m.member_id = o.member_id WHERE o.coupon_id IS NOT NULL AND NOT (o.coupon_id::text = ANY (string_to_array(replace(coalesce(m.coupon_list, ''), ' ', ''), ',')))` | 703 건 | member_coupon 테이블로 보유와 사용을 관리하고, 주문은 member_coupon을 참조한다. |
| O18 | **같은 회원이 같은 쿠폰을 여러 번 사용**<br>규칙: 쿠폰은 1회만 사용할 수 있다 | `SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM orders WHERE coupon_id IS NOT NULL AND status NOT IN ('취소') GROUP BY member_id, coupon_id HAVING count(*) > 1) t` | 8 건(초과 사용) | member_coupon.used_at과 order_id를 두고 UNIQUE로 1회 사용을 보장한다(취소하면 복원). |
| OD01 | **주문 테이블에 없는 주문의 상세(고아)**<br>규칙: 주문상세는 존재하는 주문에 속한다 | `SELECT count(*) FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id)` | 8 행 | 고아 행을 정리하고 FK(order_id)를 건다. |
| OD02 | **존재하지 않는 상품의 주문상세**<br>규칙: 주문 상품은 존재하는 상품이다 | `SELECT count(*) FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = d.product_id)` | 590 행 | 상품을 복구하거나 별도로 보관하고 FK(product_id)를 건다(상품은 삭제하지 않고 판매중지로 처리). |
| OD03 | **소계가 단가×수량과 다름**<br>규칙: 소계 = 단가 × 수량 | `SELECT count(*) FROM order_detail WHERE subtotal IS DISTINCT FROM price * qty` | 889 행 | 소계를 다시 계산한다. 생성 컬럼(GENERATED ALWAYS AS (price*qty))으로 바꾼다. |
| OD04 | **수량 또는 단가가 0 이하이거나 누락**<br>규칙: 수량 ≥ 1, 단가 ≥ 0 | `SELECT count(*) FROM order_detail WHERE qty IS NULL OR qty <= 0 OR price IS NULL OR price < 0` | 395 행 | CHECK 제약을 추가한다. |
| OD05 | **한 주문에 같은 상품이 여러 행으로 중복**<br>규칙: 한 주문에 같은 상품은 한 행이다 | `SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM order_detail GROUP BY order_id, product_id HAVING count(*) > 1) t` | 26 행(초과분) | 행을 합치고 UNIQUE(order_id, product_id)를 건다. |

## 결제

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| PY01 | **pay_id 중복 또는 NULL(PK 없음)**<br>규칙: 결제 ID는 유일하다 | `SELECT count(*) FROM payment p WHERE p.pay_id IS NULL OR (SELECT count(*) FROM payment x WHERE x.pay_id = p.pay_id) > 1` | 80 행 | PK를 건다. |
| PY02 | **존재하지 않는 주문의 결제**<br>규칙: 결제는 존재하는 주문에 속한다 | `SELECT count(*) FROM payment p WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = p.order_id)` | 122 행 | 고아 결제를 확인하고 FK(order_id)를 건다. |
| PY03 | **한 주문에 성공 결제가 2건 이상(중복 결제)**<br>규칙: 주문 하나에 성공 결제는 1건이다 | `SELECT count(*) FROM (SELECT order_id FROM payment WHERE pay_status IN ('완료','SUCCESS','Y') GROUP BY order_id HAVING count(*) > 1) t` | 114 건(주문) | 중복 결제를 확인해 환불·취소 처리한다. 성공 결제에 부분 유니크 인덱스(order_id WHERE status='완료')를 건다. |
| PY04 | **성공 결제 금액이 (주문 총액 − 할인)과 다름**<br>규칙: 결제금액 = 총액 − 할인 | `SELECT count(*) FROM payment p JOIN orders o ON o.order_id = p.order_id WHERE p.pay_status IN ('완료','SUCCESS','Y') AND p.amount IS DISTINCT FROM o.total_price - coalesce(o.discount, 0)` | 165 건 | 금액 차이를 대사(정산 확인)한다. 결제를 요청할 때 서버에서 계산한 금액만 사용한다. |
| PY05 | **결제 수단 표기 혼재(card/CARD/카드, kakaopay/카카오페이)**<br>규칙: 결제 수단은 정해진 코드 중 하나다 | `SELECT count(*) FROM payment WHERE pay_method IS NULL OR pay_method NOT IN ('카드','계좌이체','무통장','카카오페이','네이버페이','토스','휴대폰')` | 895 행 | 결제수단 코드 테이블이나 CHECK로 표준화한다. |
| PY06 | **결제 상태 표기 혼재(SUCCESS/Y/완료)**<br>규칙: 결제 상태는 대기/완료/실패/취소 중 하나다 | `SELECT count(*) FROM payment WHERE pay_status IS NULL OR pay_status NOT IN ('대기','완료','실패','취소')` | 1,036 행 | SUCCESS·Y를 완료로 매핑하고 CHECK를 추가한다. |
| PY07 | **카드번호 16자리를 평문으로 저장**<br>규칙: 카드번호 전체를 저장하지 않는다(마스킹, PCI-DSS) | `SELECT count(*) FROM payment WHERE card_no ~ '^\d{4}-?\d{4}-?\d{4}-?\d{4}$'` | 1,176 행 | 즉시 마스킹(앞 6자리와 뒤 4자리만 남김)하거나 PG사 토큰으로 바꾼다. 원본은 저장하지 않는다. |
| PY08 | **카드가 아닌 결제에 카드번호가 있음**<br>규칙: 카드번호는 카드 결제에만 있다 | `SELECT count(*) FROM payment WHERE card_no IS NOT NULL AND pay_method NOT IN ('카드','card','CARD')` | 293 행 | 잘못 들어간 카드번호를 지우고 CHECK(pay_method = '카드' OR card_no IS NULL)을 추가한다. |
| PY09 | **결제일이 주문일보다 빠름**<br>규칙: 결제는 주문 이후에 일어난다 | `SELECT count(*) FROM payment p JOIN orders o ON o.order_id = p.order_id WHERE DT(p.pay_date) < DT(o.order_date)` | 222 행 | 일시를 확인해 바로잡는다. 결제 시각은 서버 시각으로 기록한다. |
| PY10 | **결제완료 이후 상태인 주문에 성공 결제가 없음**<br>규칙: 결제완료·배송 단계의 주문에는 성공 결제가 있어야 한다 | `SELECT count(*) FROM orders o WHERE o.status IN ('결제완료','PAID','배송준비','배송중','SHIPPING','배송완료','DONE') AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.order_id = o.order_id AND p.pay_status IN ('완료','SUCCESS','Y'))` | 861 건 | 결제 내역을 대사하고 주문 상태를 바로잡는다. 주문 상태는 결제 결과 이벤트로만 바꾼다. |
| PY11 | **취소 주문에 성공 결제가 남아 있음(환불 누락 의심)**<br>규칙: 취소된 주문의 결제는 취소(환불) 상태여야 한다 | `SELECT count(*) FROM orders o WHERE o.status = '취소' AND EXISTS (SELECT 1 FROM payment p WHERE p.order_id = o.order_id AND p.pay_status IN ('완료','SUCCESS','Y'))` | 118 건 | 환불 여부를 확인한다. 주문 취소와 결제 취소를 한 트랜잭션(또는 보상 처리)으로 묶는다. |

## 배송

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| D01 | **delivery_id 중복 또는 NULL(PK 없음)**<br>규칙: 배송 ID는 유일하다 | `SELECT count(*) FROM delivery d WHERE d.delivery_id IS NULL OR (SELECT count(*) FROM delivery x WHERE x.delivery_id = d.delivery_id) > 1` | 0 행 | PK를 건다. |
| D02 | **존재하지 않는 주문의 배송**<br>규칙: 배송은 존재하는 주문에 속한다 | `SELECT count(*) FROM delivery d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id)` | 83 행 | 고아 행을 정리하고 FK(order_id)를 건다. |
| D03 | **한 주문에 배송이 여러 건**<br>규칙: 주문 하나에 배송은 1건이다(분할 배송 없음) | `SELECT count(*) FROM (SELECT order_id FROM delivery GROUP BY order_id HAVING count(*) > 1) t` | 121 건(주문) | 중복 배송을 정리하고 UNIQUE(order_id)를 건다. 분할 배송이 필요하면 배송-주문상세 매핑 테이블을 둔다. |
| D04 | **서로 다른 주문이 같은 송장번호를 사용**<br>규칙: 송장번호는 (택배사, 송장번호) 단위로 유일하다 | `SELECT count(*) FROM delivery d WHERE d.tracking_no IS NOT NULL AND EXISTS (SELECT 1 FROM delivery x WHERE x.tracking_no = d.tracking_no AND x.order_id <> d.order_id)` | 62 행 | 송장을 확인하고 UNIQUE(courier, tracking_no)를 건다. |
| D05 | **배송 상태 표기 혼재(DELIVERED/완료/배송완료)**<br>규칙: 배송 상태는 배송준비/배송중/배송완료/반송 중 하나다 | `SELECT count(*) FROM delivery WHERE status IS NULL OR status NOT IN ('배송준비','배송중','배송완료','반송')` | 883 행 | DELIVERED·완료를 배송완료로 매핑하고 CHECK를 추가한다. |
| D06 | **택배사 표기 혼재(CJ / CJ대한통운)**<br>규칙: 택배사는 코드 테이블 값 하나로 표기한다 | `SELECT count(*) FROM delivery WHERE courier IS NULL OR courier IN ('CJ')` | 389 행 | 택배사 코드 테이블(courier)을 만들고 FK로 연결한다. |
| D07 | **도착일이 발송일보다 빠름**<br>규칙: 도착일은 발송일 이후다 | `SELECT count(*) FROM delivery WHERE DT(arrive_date) < DT(ship_date)` | 186 행 | 일자를 바로잡고 CHECK(arrive_date >= ship_date)를 추가한다. |
| D08 | **배송완료인데 도착일이 없음**<br>규칙: 배송완료면 도착일이 있어야 한다 | `SELECT count(*) FROM delivery WHERE status IN ('배송완료','완료','DELIVERED') AND arrive_date IS NULL` | 200 행 | 도착일을 보완하고 CHECK(status <> '배송완료' OR arrive_date IS NOT NULL)을 추가한다. |
| D09 | **배송준비·배송중인데 도착일이 있음**<br>규칙: 도착 전 상태에는 도착일이 없어야 한다 | `SELECT count(*) FROM delivery WHERE status IN ('배송준비','배송중') AND arrive_date IS NOT NULL` | 776 행 | 상태나 도착일 중 틀린 쪽을 바로잡는다. 상태를 바꿀 때 일자를 함께 갱신한다. |
| D10 | **발송일이 주문일보다 빠름**<br>규칙: 발송은 주문 이후다 | `SELECT count(*) FROM delivery d JOIN orders o ON o.order_id = d.order_id WHERE DT(d.ship_date) < DT(o.order_date)` | 228 행 | 일자를 바로잡는다. |
| D11 | **도착일이 오늘 이후(미래)**<br>규칙: 도착일은 현재보다 늦을 수 없다 | `SELECT count(*) FROM delivery WHERE DT(arrive_date) > CURRENT_DATE` | 0 행 | 원본을 확인해 바로잡는다(예정일이면 별도 컬럼으로 둔다). |
| D12 | **취소된 주문에 배송 기록이 있음**<br>규칙: 취소 주문은 배송하지 않는다(반품은 별도 상태) | `SELECT count(*) FROM delivery d JOIN orders o ON o.order_id = d.order_id WHERE o.status = '취소'` | 23 행 | 실제로 출고됐는지 확인한다. 출고 후 취소는 반품으로 처리한다. |
| D13 | **성공 결제가 없는 주문이 발송됨**<br>규칙: 결제 완료 후에만 발송한다 | `SELECT count(*) FROM delivery d WHERE d.ship_date IS NOT NULL AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.order_id = d.order_id AND p.pay_status IN ('완료','SUCCESS','Y'))` | 1,399 행 | 결제와 배송을 대사한다. 출고 시 결제 상태를 검사한다. |
| D14 | **배송 날짜 형식 혼재**<br>규칙: 날짜는 한 가지 형식(DATE)으로 저장한다 | `SELECT count(*) FROM delivery WHERE (ship_date IS NOT NULL AND ship_date !~ '^\d{4}-\d{2}-\d{2}$') OR (arrive_date IS NOT NULL AND arrive_date !~ '^\d{4}-\d{2}-\d{2}$')` | 2,102 행 | DATE/TIMESTAMP 타입으로 바꾼다. |

## 리뷰

| ID | 문제 (규칙) | 근거 쿼리 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| R01 | **review_id 중복 또는 NULL(PK 없음)**<br>규칙: 리뷰 ID는 유일하다 | `SELECT count(*) FROM review r WHERE r.review_id IS NULL OR (SELECT count(*) FROM review x WHERE x.review_id = r.review_id) > 1` | 34 행 | PK를 건다. |
| R02 | **평점이 1~5 범위 밖(-1, 0, 6~10)**<br>규칙: 평점은 1~5 정수다 | `SELECT count(*) FROM review WHERE rating IS NULL OR rating NOT BETWEEN 1 AND 5` | 232 행 | 원 척도(10점제 여부 등)를 확인해 환산하거나 무효 처리한다. CHECK(rating BETWEEN 1 AND 5)를 추가한다. |
| R03 | **구매 이력이 없는 회원의 리뷰**<br>규칙: 구매한 회원만 리뷰를 쓸 수 있다 | `SELECT count(*) FROM review r WHERE NOT EXISTS (SELECT 1 FROM orders o JOIN order_detail d ON d.order_id = o.order_id WHERE o.member_id = r.member_id AND d.product_id = r.product_id)` | 374 행 | 리뷰가 주문상세(detail_id)를 참조하게 해서 구매 건에만 리뷰를 쓸 수 있도록 한다. |
| R04 | **같은 회원이 같은 상품에 리뷰를 여러 번 작성**<br>규칙: 한 회원은 한 상품에 리뷰를 1개만 쓴다(구매 건당 1개) | `SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM review GROUP BY member_id, product_id HAVING count(*) > 1) t` | 90 행(초과분) | UNIQUE(member_id, product_id)나 UNIQUE(detail_id)를 건다. |
| R05 | **존재하지 않는 회원 또는 상품의 리뷰**<br>규칙: 리뷰는 존재하는 회원과 상품을 참조한다 | `SELECT count(*) FROM review r WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = r.member_id) OR NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = r.product_id)` | 244 행 | FK를 건다. |
| R06 | **작성자명이 회원명과 다름(중복 저장 불일치)**<br>규칙: 작성자 정보는 member에서 가져온다 | `SELECT count(*) FROM review r JOIN member m ON m.member_id = r.member_id WHERE r.writer_name IS DISTINCT FROM m.name` | 138 행 | writer_name 컬럼을 삭제하고 member와 조인해서 쓴다(닉네임이 필요하면 member에 둔다). |
| R07 | **리뷰 내용이 비어 있음**<br>규칙: 리뷰 내용은 필수다 | `SELECT count(*) FROM review WHERE content IS NULL OR trim(content) = ''` | 231 행 | NOT NULL과 최소 길이 CHECK를 추가한다(평점만 허용한다면 규칙을 명시). |
| R08 | **작성일이 오늘 이후(미래)**<br>규칙: 작성일은 현재보다 늦을 수 없다 | `SELECT count(*) FROM review WHERE DT(write_date) > CURRENT_DATE` | 10 행 | 작성일을 TIMESTAMP DEFAULT now()로 하고 서버 시각만 사용한다. |
| R09 | **회원 가입일보다 먼저 작성된 리뷰**<br>규칙: 리뷰는 가입 후에 작성된다 | `SELECT count(*) FROM review r JOIN member m ON m.member_id = r.member_id WHERE DT(r.write_date) < DT(m.join_date)` | 535 행 | 일자를 확인해 바로잡는다. |
| R10 | **작성일 형식 혼재**<br>규칙: 날짜는 한 가지 형식(TIMESTAMP)으로 저장한다 | `SELECT count(*) FROM review WHERE write_date IS NULL OR write_date !~ '^\d{4}-\d{2}-\d{2}$'` | 869 행 | TIMESTAMP 타입으로 바꾼다. |

## 참고: 위반 0건 항목

아래 항목은 점검했지만 위반이 없었다. 다만 제약조건이 없으므로 앞으로 발생할 수 있다.

- M08 가입일이 오늘 이후(미래)
- O06 주문일이 오늘 이후(미래)
- O10 주문상세가 없는 주문
- D01 delivery_id 중복 또는 NULL(PK 없음)
- D11 도착일이 오늘 이후(미래)
