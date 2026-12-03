-- ============================================================
-- TechMarket 기존 DB 문제점 근거 쿼리 (1단계)
-- 모든 쿼리는 SELECT 전용이며 데이터를 변경하지 않는다.
-- 각 쿼리는 위반 건수를 1개 값으로 반환한다.
-- 날짜 컬럼은 varchar에 여러 형식이 섞여 있어, 비교가 필요한 곳은
-- 형식을 정규화해 date로 바꾸는 CASE 식(해석 불가 시 NULL)을 사용했다.
-- ============================================================
SET search_path TO techmarket;

-- [S01] 공통 | 기본키(PK)가 없는 테이블
-- 규칙(가정): 모든 테이블은 PK로 행을 식별한다
-- 결과: 7 개 테이블
SELECT count(*) FROM information_schema.tables t WHERE t.table_schema='techmarket' AND t.table_type='BASE TABLE' AND NOT EXISTS (SELECT 1 FROM information_schema.table_constraints c WHERE c.table_schema=t.table_schema AND c.table_name=t.table_name AND c.constraint_type='PRIMARY KEY');

-- [S02] 공통 | 다른 테이블을 참조하는 컬럼에 외래키(FK)가 없음(스키마 전체 FK 0개)
-- 규칙(가정): 테이블 간 참조는 FK로 보장한다
-- 결과: 12 개 참조 컬럼
SELECT count(*) FROM information_schema.columns c WHERE c.table_schema='techmarket' AND c.column_name IN ('member_id','product_id','order_id','coupon_id','cat_id','parent_id') AND (c.table_name, c.column_name) NOT IN (('member','member_id'),('product','product_id'),('orders','order_id'),('coupon','coupon_id'),('category','cat_id')) AND NOT EXISTS (SELECT 1 FROM information_schema.key_column_usage k JOIN information_schema.table_constraints t ON t.constraint_name=k.constraint_name AND t.table_schema=k.table_schema WHERE t.constraint_type='FOREIGN KEY' AND k.table_schema=c.table_schema AND k.table_name=c.table_name AND k.column_name=c.column_name);

-- [S03] 공통 | 날짜·금액·포인트를 문자형(varchar)으로 저장
-- 규칙(가정): 날짜는 DATE/TIMESTAMP, 금액은 숫자형으로 저장한다
-- 결과: 13 개 컬럼
SELECT count(*) FROM information_schema.columns WHERE table_schema='techmarket' AND data_type='character varying' AND (column_name ~ '(date|birth)$' OR column_name IN ('price','point'));

-- [M01] 회원 | 이메일 중복
-- 규칙(가정): 이메일(로그인 ID)은 회원마다 유일해야 한다
-- 결과: 66 명(중복 그룹 소속)
SELECT count(*) FROM member m WHERE EXISTS (SELECT 1 FROM member x WHERE lower(trim(x.email))=lower(trim(m.email)) AND x.member_id<>m.member_id);

-- [M02] 회원 | 이메일 누락 또는 형식 오류
-- 규칙(가정): 이메일은 필수이고 올바른 형식이어야 한다
-- 결과: 6 명
SELECT count(*) FROM member WHERE email IS NULL OR email !~ '^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$';

-- [M03] 회원 | 비밀번호 평문 저장
-- 규칙(가정): 비밀번호는 단방향 해시(bcrypt 등)로 저장한다
-- 결과: 500 명
SELECT count(*) FROM member WHERE password !~ '^\$2[aby]\$\d{2}\$.{53}$';

-- [M04] 회원 | 전화번호를 bigint로 저장해 앞자리 0이 사라짐
-- 규칙(가정): 전화번호는 '010-0000-0000' 문자열로 저장한다
-- 결과: 500 명
SELECT count(*) FROM member WHERE phone IS NOT NULL AND phone::text !~ '^0';

-- [M05] 회원 | 생년월일 형식 혼재(YYYY-MM-DD가 아님)
-- 규칙(가정): 날짜는 한 가지 형식(DATE)으로 저장한다
-- 결과: 290 명
SELECT count(*) FROM member WHERE birth IS NULL OR birth !~ '^\d{4}-\d{2}-\d{2}$';

-- [M06] 회원 | 생년월일이 날짜로 해석되지 않음('미입력', '0000-00-00' 등)
-- 규칙(가정): 값이 없으면 NULL이고, 있으면 실제 존재하는 날짜여야 한다
-- 결과: 4 명
SELECT count(*) FROM member WHERE birth IS NOT NULL AND (CASE WHEN pg_input_is_valid(CASE WHEN birth ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(birth,1,10),'/','-') WHEN birth ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(birth,7,4)||'-'||substr(birth,1,2)||'-'||substr(birth,4,2) WHEN birth ~ '^\d{8}(\d{6})?$' THEN substr(birth,1,4)||'-'||substr(birth,5,2)||'-'||substr(birth,7,2) WHEN birth ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(birth,1,2)||'-'||substr(birth,4,2)||'-'||substr(birth,7,2) END, 'date') THEN (CASE WHEN birth ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(birth,1,10),'/','-') WHEN birth ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(birth,7,4)||'-'||substr(birth,1,2)||'-'||substr(birth,4,2) WHEN birth ~ '^\d{8}(\d{6})?$' THEN substr(birth,1,4)||'-'||substr(birth,5,2)||'-'||substr(birth,7,2) WHEN birth ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(birth,1,2)||'-'||substr(birth,4,2)||'-'||substr(birth,7,2) END)::date END) IS NULL;

-- [M07] 회원 | 가입일 형식 혼재
-- 규칙(가정): 날짜는 한 가지 형식(DATE)으로 저장한다
-- 결과: 292 명
SELECT count(*) FROM member WHERE join_date IS NULL OR join_date !~ '^\d{4}-\d{2}-\d{2}$';

-- [M08] 회원 | 가입일이 오늘 이후(미래)
-- 규칙(가정): 가입일은 현재 시각보다 늦을 수 없다
-- 결과: 0 명
SELECT count(*) FROM member WHERE (CASE WHEN pg_input_is_valid(CASE WHEN join_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(join_date,1,10),'/','-') WHEN join_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(join_date,7,4)||'-'||substr(join_date,1,2)||'-'||substr(join_date,4,2) WHEN join_date ~ '^\d{8}(\d{6})?$' THEN substr(join_date,1,4)||'-'||substr(join_date,5,2)||'-'||substr(join_date,7,2) WHEN join_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(join_date,1,2)||'-'||substr(join_date,4,2)||'-'||substr(join_date,7,2) END, 'date') THEN (CASE WHEN join_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(join_date,1,10),'/','-') WHEN join_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(join_date,7,4)||'-'||substr(join_date,1,2)||'-'||substr(join_date,4,2) WHEN join_date ~ '^\d{8}(\d{6})?$' THEN substr(join_date,1,4)||'-'||substr(join_date,5,2)||'-'||substr(join_date,7,2) WHEN join_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(join_date,1,2)||'-'||substr(join_date,4,2)||'-'||substr(join_date,7,2) END)::date END) > CURRENT_DATE;

-- [M09] 회원 | 회원 등급 표기 혼재 또는 누락(Gold/GOLD/골드, vip/VIP, 실버, 일반, 빈값, NULL)
-- 규칙(가정): 등급은 BRONZE/SILVER/GOLD/VIP 중 하나다
-- 결과: 318 명
SELECT count(*) FROM member WHERE grade IS NULL OR grade NOT IN ('BRONZE','SILVER','GOLD','VIP');

-- [M10] 회원 | 포인트를 문자형으로 저장(콤마, 'P' 접미사, NULL 혼재)
-- 규칙(가정): 포인트는 0 이상의 정수다
-- 결과: 288 명
SELECT count(*) FROM member WHERE point IS NULL OR point !~ '^-?\d+$';

-- [M11] 회원 | 포인트 음수
-- 규칙(가정): 포인트는 0 이상이어야 한다
-- 결과: 107 명
SELECT count(*) FROM member WHERE point ~ '^-';

-- [M12] 회원 | 보유 쿠폰을 콤마 문자열로 저장(1정규형 위반)
-- 규칙(가정): 회원과 쿠폰의 관계는 별도 테이블로 관리한다
-- 결과: 318 명
SELECT count(*) FROM member WHERE coupon_list LIKE '%,%';

-- [M13] 회원 | 보유 쿠폰 목록에 없는 쿠폰 ID가 들어 있음
-- 규칙(가정): 보유 쿠폰은 실제로 존재하는 쿠폰이어야 한다
-- 결과: 205 건(회원-쿠폰 쌍)
SELECT count(*) FROM member m CROSS JOIN LATERAL unnest(string_to_array(m.coupon_list, ',')) AS t(cid) WHERE trim(t.cid) <> '' AND NOT EXISTS (SELECT 1 FROM coupon c WHERE c.coupon_id::text = trim(t.cid));

-- [M14] 회원 | 탈퇴 여부 표기 혼재(0/1/Y/N/NULL)
-- 규칙(가정): 탈퇴 여부는 Y/N 중 하나다
-- 결과: 173 명
SELECT count(*) FROM member WHERE is_deleted IS NULL OR is_deleted NOT IN ('Y','N');

-- [C01] 카테고리 | cat_id 중복(PK 없음)
-- 규칙(가정): 카테고리 ID는 유일해야 한다
-- 결과: 2 행
SELECT count(*) FROM category WHERE cat_id IN (SELECT cat_id FROM category GROUP BY cat_id HAVING count(*) > 1);

-- [C02] 카테고리 | 존재하지 않는 상위 카테고리 참조(parent_id=99 등)
-- 규칙(가정): 상위 카테고리는 실제로 존재해야 한다
-- 결과: 1 행
SELECT count(*) FROM category c WHERE c.parent_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM category p WHERE p.cat_id = c.parent_id);

-- [C03] 카테고리 | 상위-하위 순환 참조(3 ↔ 29)
-- 규칙(가정): 카테고리 계층에는 순환이 없어야 한다
-- 결과: 2 개 카테고리
WITH RECURSIVE walk(start_id, cur, depth) AS (SELECT cat_id, parent_id, 1 FROM category WHERE parent_id IS NOT NULL UNION ALL SELECT w.start_id, c.parent_id, w.depth + 1 FROM walk w JOIN category c ON c.cat_id = w.cur WHERE w.depth < 20 AND c.parent_id IS NOT NULL) SELECT count(DISTINCT start_id) FROM walk WHERE cur = start_id;

-- [C04] 카테고리 | 같은 이름의 카테고리 중복(가전×2, 노트북×2)
-- 규칙(가정): 카테고리명은 같은 계층 안에서 중복되지 않는다
-- 결과: 4 행
SELECT count(*) FROM category c WHERE (SELECT count(*) FROM category x WHERE trim(x.cat_name) = trim(c.cat_name)) > 1;

-- [C05] 카테고리 | 카테고리명 앞뒤 공백('노트북 ')
-- 규칙(가정): 이름에 앞뒤 공백이 없어야 한다
-- 결과: 1 행
SELECT count(*) FROM category WHERE cat_name <> trim(cat_name);

-- [C06] 카테고리 | 사용 여부 표기 혼재(1/Y/y/N)
-- 규칙(가정): 사용 여부는 Y/N 중 하나다
-- 결과: 14 행
SELECT count(*) FROM category WHERE use_yn IS NULL OR use_yn NOT IN ('Y','N');

-- [P01] 상품 | 상품의 카테고리명(category 컬럼)이 cat_id의 카테고리명과 다름
-- 규칙(가정): 카테고리는 cat_id 하나로만 관리한다(중복 저장 금지)
-- 결과: 57 개 상품
SELECT count(*) FROM product p WHERE NOT EXISTS (SELECT 1 FROM category c WHERE c.cat_id = p.cat_id AND trim(c.cat_name) = trim(p.category));

-- [P02] 상품 | 존재하지 않는 카테고리 참조 또는 카테고리 없음
-- 규칙(가정): 상품은 반드시 존재하는 카테고리에 속한다
-- 결과: 4 개 상품
SELECT count(*) FROM product p WHERE p.cat_id IS NULL OR NOT EXISTS (SELECT 1 FROM category c WHERE c.cat_id = p.cat_id);

-- [P03] 상품 | 중복된 cat_id(3)를 참조해 카테고리를 특정할 수 없음
-- 규칙(가정): 참조하는 카테고리가 하나로 결정되어야 한다
-- 결과: 12 개 상품
SELECT count(*) FROM product WHERE cat_id IN (SELECT cat_id FROM category GROUP BY cat_id HAVING count(*) > 1);

-- [P04] 상품 | 하위 카테고리가 있는 상위 카테고리에 직접 등록
-- 규칙(가정): 상품은 최하위(말단) 카테고리에만 등록한다
-- 결과: 18 개 상품
SELECT count(*) FROM product p WHERE EXISTS (SELECT 1 FROM category c WHERE c.parent_id = p.cat_id);

-- [P05] 상품 | 사용 중지(N) 카테고리의 상품이 판매 중
-- 규칙(가정): 사용 중지된 카테고리의 상품은 판매하지 않는다
-- 결과: 15 개 상품
SELECT count(*) FROM product p JOIN category c ON c.cat_id = p.cat_id WHERE upper(c.use_yn) = 'N' AND p.status IN ('판매중','SALE');

-- [P06] 상품 | 정가를 문자형으로 저장(콤마, '원' 혼재)
-- 규칙(가정): 가격은 숫자형이다
-- 결과: 160 개 상품
SELECT count(*) FROM product WHERE price IS NULL OR price !~ '^\d+$';

-- [P07] 상품 | 판매가가 정가보다 비쌈
-- 규칙(가정): 판매가는 정가 이하다
-- 결과: 32 개 상품
SELECT count(*) FROM product WHERE price ~ '\d' AND sale_price > regexp_replace(price, '[^0-9]', '', 'g')::bigint;

-- [P08] 상품 | 재고 음수
-- 규칙(가정): 재고는 0 이상이다
-- 결과: 40 개 상품
SELECT count(*) FROM product WHERE stock < 0;

-- [P09] 상품 | 판매 상태 표기 혼재(1/SALE/soldout/중지 등)
-- 규칙(가정): 판매 상태는 판매중/품절/판매중지 중 하나다
-- 결과: 155 개 상품
SELECT count(*) FROM product WHERE status IS NULL OR status NOT IN ('판매중','품절','판매중지');

-- [P10] 상품 | 판매 상태와 재고가 맞지 않음(품절인데 재고 있음, 판매중인데 재고 0 이하)
-- 규칙(가정): 품절 여부는 재고와 일치해야 한다
-- 결과: 118 개 상품
SELECT count(*) FROM product WHERE (status IN ('품절','soldout') AND stock > 0) OR (status IN ('판매중','SALE') AND stock <= 0);

-- [P11] 상품 | 등록일 형식 혼재
-- 규칙(가정): 날짜는 한 가지 형식(DATE)으로 저장한다
-- 결과: 152 개 상품
SELECT count(*) FROM product WHERE reg_date IS NULL OR reg_date !~ '^\d{4}-\d{2}-\d{2}$';

-- [CP01] 쿠폰 | 할인 유형 표기 혼재(%, rate, RATE, 원, AMT)
-- 규칙(가정): 할인 유형은 RATE(정률)/AMT(정액) 중 하나다
-- 결과: 33 개 쿠폰
SELECT count(*) FROM coupon WHERE discount_type IS NULL OR discount_type NOT IN ('RATE','AMT');

-- [CP02] 쿠폰 | 정률 쿠폰의 할인율이 1~100% 범위를 벗어나거나, 할인값이 0 이하
-- 규칙(가정): 정률은 1~100%, 정액은 0보다 커야 한다
-- 결과: 4 개 쿠폰
SELECT count(*) FROM coupon WHERE discount_rate IS NULL OR discount_rate <= 0 OR (upper(discount_type) IN ('RATE','%') AND discount_rate > 100);

-- [CP03] 쿠폰 | 시작일이 종료일보다 늦음
-- 규칙(가정): 유효기간 시작일은 종료일 이전이다
-- 결과: 7 개 쿠폰
SELECT count(*) FROM coupon WHERE (CASE WHEN pg_input_is_valid(CASE WHEN start_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(start_date,1,10),'/','-') WHEN start_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(start_date,7,4)||'-'||substr(start_date,1,2)||'-'||substr(start_date,4,2) WHEN start_date ~ '^\d{8}(\d{6})?$' THEN substr(start_date,1,4)||'-'||substr(start_date,5,2)||'-'||substr(start_date,7,2) WHEN start_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(start_date,1,2)||'-'||substr(start_date,4,2)||'-'||substr(start_date,7,2) END, 'date') THEN (CASE WHEN start_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(start_date,1,10),'/','-') WHEN start_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(start_date,7,4)||'-'||substr(start_date,1,2)||'-'||substr(start_date,4,2) WHEN start_date ~ '^\d{8}(\d{6})?$' THEN substr(start_date,1,4)||'-'||substr(start_date,5,2)||'-'||substr(start_date,7,2) WHEN start_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(start_date,1,2)||'-'||substr(start_date,4,2)||'-'||substr(start_date,7,2) END)::date END) > (CASE WHEN pg_input_is_valid(CASE WHEN end_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(end_date,1,10),'/','-') WHEN end_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(end_date,7,4)||'-'||substr(end_date,1,2)||'-'||substr(end_date,4,2) WHEN end_date ~ '^\d{8}(\d{6})?$' THEN substr(end_date,1,4)||'-'||substr(end_date,5,2)||'-'||substr(end_date,7,2) WHEN end_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(end_date,1,2)||'-'||substr(end_date,4,2)||'-'||substr(end_date,7,2) END, 'date') THEN (CASE WHEN end_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(end_date,1,10),'/','-') WHEN end_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(end_date,7,4)||'-'||substr(end_date,1,2)||'-'||substr(end_date,4,2) WHEN end_date ~ '^\d{8}(\d{6})?$' THEN substr(end_date,1,4)||'-'||substr(end_date,5,2)||'-'||substr(end_date,7,2) WHEN end_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(end_date,1,2)||'-'||substr(end_date,4,2)||'-'||substr(end_date,7,2) END)::date END);

-- [CP04] 쿠폰 | 정액 할인액이 최소 주문금액 이상(0원 이하 결제 가능)
-- 규칙(가정): 정액 할인액은 최소 주문금액보다 작아야 한다
-- 결과: 4 개 쿠폰
SELECT count(*) FROM coupon WHERE upper(discount_type) IN ('AMT','원') AND discount_rate >= min_order;

-- [CP05] 쿠폰 | 최소 주문금액 누락 또는 음수
-- 규칙(가정): 최소 주문금액은 0 이상이다
-- 결과: 7 개 쿠폰
SELECT count(*) FROM coupon WHERE min_order IS NULL OR min_order < 0;

-- [CP06] 쿠폰 | 유효기간 날짜 형식 혼재
-- 규칙(가정): 날짜는 한 가지 형식(DATE)으로 저장한다
-- 결과: 38 개 쿠폰
SELECT count(*) FROM coupon WHERE start_date IS NULL OR end_date IS NULL OR start_date !~ '^\d{4}-\d{2}-\d{2}$' OR end_date !~ '^\d{4}-\d{2}-\d{2}$';

-- [CA01] 장바구니 | 같은 회원·같은 상품이 여러 행으로 중복
-- 규칙(가정): 한 회원의 장바구니에 같은 상품은 한 행(수량으로 관리)이다
-- 결과: 156 행(초과분)
SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM cart GROUP BY member_id, product_id HAVING count(*) > 1) t;

-- [CA02] 장바구니 | 수량이 0 이하이거나 누락
-- 규칙(가정): 수량은 1 이상이다
-- 결과: 34 행
SELECT count(*) FROM cart WHERE qty IS NULL OR qty <= 0;

-- [CA03] 장바구니 | 존재하지 않는 회원의 장바구니
-- 규칙(가정): 장바구니는 존재하는 회원에 속한다
-- 결과: 34 행
SELECT count(*) FROM cart c WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = c.member_id);

-- [CA04] 장바구니 | 존재하지 않는 상품이 담김
-- 규칙(가정): 장바구니 상품은 존재하는 상품이다
-- 결과: 33 행
SELECT count(*) FROM cart c WHERE NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = c.product_id);

-- [CA05] 장바구니 | 탈퇴 회원의 장바구니가 남아 있음
-- 규칙(가정): 탈퇴하면 장바구니를 비운다
-- 결과: 302 행
SELECT count(*) FROM cart c JOIN member m ON m.member_id = c.member_id WHERE m.is_deleted IN ('Y','1');

-- [CA06] 장바구니 | 담은 날짜 형식 혼재
-- 규칙(가정): 날짜는 한 가지 형식(TIMESTAMP)으로 저장한다
-- 결과: 776 행
SELECT count(*) FROM cart WHERE add_date IS NULL OR add_date !~ '^\d{4}-\d{2}-\d{2}$';

-- [O01] 주문 | order_id 중복 또는 NULL(PK 없음)
-- 규칙(가정): 주문 ID는 유일하다
-- 결과: 6 행
SELECT count(*) FROM orders o WHERE o.order_id IS NULL OR (SELECT count(*) FROM orders x WHERE x.order_id = o.order_id) > 1;

-- [O02] 주문 | 존재하지 않는 회원의 주문
-- 규칙(가정): 주문자는 존재하는 회원이다
-- 결과: 254 건
SELECT count(*) FROM orders o WHERE o.member_id IS NULL OR NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = o.member_id);

-- [O03] 주문 | 주문의 회원명이 회원 테이블과 다름(중복 저장 불일치)
-- 규칙(가정): 회원 정보는 member 한 곳에서 관리한다
-- 결과: 219 건
SELECT count(*) FROM orders o JOIN member m ON m.member_id = o.member_id WHERE o.member_name IS DISTINCT FROM m.name;

-- [O04] 주문 | 주문자 연락처 형식 혼재(하이픈 유무, 앞자리 0 누락)
-- 규칙(가정): 전화번호는 '010-0000-0000' 형식이다
-- 결과: 1987 건
SELECT count(*) FROM orders WHERE member_phone IS NULL OR member_phone !~ '^010-\d{4}-\d{4}$';

-- [O05] 주문 | 주문일시 형식 혼재(4가지 형식)
-- 규칙(가정): 주문일시는 TIMESTAMP다
-- 결과: 2260 건
SELECT count(*) FROM orders WHERE order_date IS NULL OR order_date !~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$';

-- [O06] 주문 | 주문일이 오늘 이후(미래)
-- 규칙(가정): 주문일은 현재보다 늦을 수 없다
-- 결과: 0 건
SELECT count(*) FROM orders WHERE (CASE WHEN pg_input_is_valid(CASE WHEN order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(order_date,1,10),'/','-') WHEN order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(order_date,7,4)||'-'||substr(order_date,1,2)||'-'||substr(order_date,4,2) WHEN order_date ~ '^\d{8}(\d{6})?$' THEN substr(order_date,1,4)||'-'||substr(order_date,5,2)||'-'||substr(order_date,7,2) WHEN order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(order_date,1,2)||'-'||substr(order_date,4,2)||'-'||substr(order_date,7,2) END, 'date') THEN (CASE WHEN order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(order_date,1,10),'/','-') WHEN order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(order_date,7,4)||'-'||substr(order_date,1,2)||'-'||substr(order_date,4,2) WHEN order_date ~ '^\d{8}(\d{6})?$' THEN substr(order_date,1,4)||'-'||substr(order_date,5,2)||'-'||substr(order_date,7,2) WHEN order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(order_date,1,2)||'-'||substr(order_date,4,2)||'-'||substr(order_date,7,2) END)::date END) > CURRENT_DATE;

-- [O07] 주문 | 주문 상태 표기 혼재(DONE/PAID/SHIPPING/숫자 등)
-- 규칙(가정): 주문 상태는 주문완료/결제완료/배송준비/배송중/배송완료/취소/반품 중 하나다
-- 결과: 1266 건
SELECT count(*) FROM orders WHERE status IS NULL OR status NOT IN ('주문완료','결제완료','배송준비','배송중','배송완료','취소','반품');

-- [O08] 주문 | 의미를 알 수 없는 숫자 상태값('3', '5')
-- 규칙(가정): 상태값은 의미가 정의된 코드여야 한다
-- 결과: 521 건
SELECT count(*) FROM orders WHERE status ~ '^\d+$';

-- [O09] 주문 | 주문 총액이 주문상세 소계의 합과 다름
-- 규칙(가정): 총액 = 주문상세 소계의 합
-- 결과: 453 건
SELECT count(*) FROM orders o WHERE o.total_price IS DISTINCT FROM (SELECT sum(d.subtotal) FROM order_detail d WHERE d.order_id = o.order_id);

-- [O10] 주문 | 주문상세가 없는 주문
-- 규칙(가정): 주문에는 상품이 1개 이상 있다
-- 결과: 0 건
SELECT count(*) FROM orders o WHERE NOT EXISTS (SELECT 1 FROM order_detail d WHERE d.order_id = o.order_id);

-- [O11] 주문 | 존재하지 않는 쿠폰을 사용
-- 규칙(가정): 사용한 쿠폰은 존재하는 쿠폰이다
-- 결과: 163 건
SELECT count(*) FROM orders o WHERE o.coupon_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM coupon c WHERE c.coupon_id = o.coupon_id);

-- [O12] 주문 | 쿠폰 없이 할인 금액이 있음
-- 규칙(가정): 할인은 쿠폰이 있을 때만 적용된다
-- 결과: 83 건
SELECT count(*) FROM orders WHERE coupon_id IS NULL AND coalesce(discount, 0) <> 0;

-- [O13] 주문 | 할인 금액이 음수이거나 주문 총액보다 큼
-- 규칙(가정): 0 ≤ 할인 ≤ 총액
-- 결과: 206 건
SELECT count(*) FROM orders WHERE discount < 0 OR discount > total_price;

-- [O14] 주문 | 쿠폰 유효기간 밖에서 쿠폰 사용
-- 규칙(가정): 쿠폰은 유효기간 안에서만 사용할 수 있다
-- 결과: 621 건
SELECT count(*) FROM orders o JOIN coupon c ON c.coupon_id = o.coupon_id WHERE (CASE WHEN pg_input_is_valid(CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END, 'date') THEN (CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END)::date END) < (CASE WHEN pg_input_is_valid(CASE WHEN c.start_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(c.start_date,1,10),'/','-') WHEN c.start_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(c.start_date,7,4)||'-'||substr(c.start_date,1,2)||'-'||substr(c.start_date,4,2) WHEN c.start_date ~ '^\d{8}(\d{6})?$' THEN substr(c.start_date,1,4)||'-'||substr(c.start_date,5,2)||'-'||substr(c.start_date,7,2) WHEN c.start_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(c.start_date,1,2)||'-'||substr(c.start_date,4,2)||'-'||substr(c.start_date,7,2) END, 'date') THEN (CASE WHEN c.start_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(c.start_date,1,10),'/','-') WHEN c.start_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(c.start_date,7,4)||'-'||substr(c.start_date,1,2)||'-'||substr(c.start_date,4,2) WHEN c.start_date ~ '^\d{8}(\d{6})?$' THEN substr(c.start_date,1,4)||'-'||substr(c.start_date,5,2)||'-'||substr(c.start_date,7,2) WHEN c.start_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(c.start_date,1,2)||'-'||substr(c.start_date,4,2)||'-'||substr(c.start_date,7,2) END)::date END) OR (CASE WHEN pg_input_is_valid(CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END, 'date') THEN (CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END)::date END) > (CASE WHEN pg_input_is_valid(CASE WHEN c.end_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(c.end_date,1,10),'/','-') WHEN c.end_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(c.end_date,7,4)||'-'||substr(c.end_date,1,2)||'-'||substr(c.end_date,4,2) WHEN c.end_date ~ '^\d{8}(\d{6})?$' THEN substr(c.end_date,1,4)||'-'||substr(c.end_date,5,2)||'-'||substr(c.end_date,7,2) WHEN c.end_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(c.end_date,1,2)||'-'||substr(c.end_date,4,2)||'-'||substr(c.end_date,7,2) END, 'date') THEN (CASE WHEN c.end_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(c.end_date,1,10),'/','-') WHEN c.end_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(c.end_date,7,4)||'-'||substr(c.end_date,1,2)||'-'||substr(c.end_date,4,2) WHEN c.end_date ~ '^\d{8}(\d{6})?$' THEN substr(c.end_date,1,4)||'-'||substr(c.end_date,5,2)||'-'||substr(c.end_date,7,2) WHEN c.end_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(c.end_date,1,2)||'-'||substr(c.end_date,4,2)||'-'||substr(c.end_date,7,2) END)::date END);

-- [O15] 주문 | 최소 주문금액 미달인데 쿠폰 사용
-- 규칙(가정): 주문 총액이 쿠폰 최소 주문금액 이상일 때만 사용할 수 있다
-- 결과: 28 건
SELECT count(*) FROM orders o JOIN coupon c ON c.coupon_id = o.coupon_id WHERE o.total_price < c.min_order;

-- [O16] 주문 | 할인 금액이 쿠폰 규칙으로 계산한 값과 다름
-- 규칙(가정): 정률은 총액×할인율, 정액은 할인액(총액 한도)
-- 결과: 592 건
SELECT count(*) FROM orders o JOIN coupon c ON c.coupon_id = o.coupon_id WHERE o.discount <> CASE WHEN upper(c.discount_type) IN ('RATE','%') THEN floor(o.total_price * c.discount_rate / 100.0) ELSE least(c.discount_rate, o.total_price) END;

-- [O17] 주문 | 보유하지 않은 쿠폰을 사용
-- 규칙(가정): 회원이 보유한 쿠폰만 사용할 수 있다
-- 결과: 703 건
SELECT count(*) FROM orders o JOIN member m ON m.member_id = o.member_id WHERE o.coupon_id IS NOT NULL AND NOT (o.coupon_id::text = ANY (string_to_array(replace(coalesce(m.coupon_list, ''), ' ', ''), ',')));

-- [O18] 주문 | 같은 회원이 같은 쿠폰을 여러 번 사용
-- 규칙(가정): 쿠폰은 1회만 사용할 수 있다
-- 결과: 8 건(초과 사용)
SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM orders WHERE coupon_id IS NOT NULL AND status NOT IN ('취소') GROUP BY member_id, coupon_id HAVING count(*) > 1) t;

-- [OD01] 주문 | 주문 테이블에 없는 주문의 상세(고아)
-- 규칙(가정): 주문상세는 존재하는 주문에 속한다
-- 결과: 8 행
SELECT count(*) FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id);

-- [OD02] 주문 | 존재하지 않는 상품의 주문상세
-- 규칙(가정): 주문 상품은 존재하는 상품이다
-- 결과: 590 행
SELECT count(*) FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = d.product_id);

-- [OD03] 주문 | 소계가 단가×수량과 다름
-- 규칙(가정): 소계 = 단가 × 수량
-- 결과: 889 행
SELECT count(*) FROM order_detail WHERE subtotal IS DISTINCT FROM price * qty;

-- [OD04] 주문 | 수량 또는 단가가 0 이하이거나 누락
-- 규칙(가정): 수량 ≥ 1, 단가 ≥ 0
-- 결과: 395 행
SELECT count(*) FROM order_detail WHERE qty IS NULL OR qty <= 0 OR price IS NULL OR price < 0;

-- [OD05] 주문 | 한 주문에 같은 상품이 여러 행으로 중복
-- 규칙(가정): 한 주문에 같은 상품은 한 행이다
-- 결과: 26 행(초과분)
SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM order_detail GROUP BY order_id, product_id HAVING count(*) > 1) t;

-- [PY01] 결제 | pay_id 중복 또는 NULL(PK 없음)
-- 규칙(가정): 결제 ID는 유일하다
-- 결과: 80 행
SELECT count(*) FROM payment p WHERE p.pay_id IS NULL OR (SELECT count(*) FROM payment x WHERE x.pay_id = p.pay_id) > 1;

-- [PY02] 결제 | 존재하지 않는 주문의 결제
-- 규칙(가정): 결제는 존재하는 주문에 속한다
-- 결과: 122 행
SELECT count(*) FROM payment p WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = p.order_id);

-- [PY03] 결제 | 한 주문에 성공 결제가 2건 이상(중복 결제)
-- 규칙(가정): 주문 하나에 성공 결제는 1건이다
-- 결과: 114 건(주문)
SELECT count(*) FROM (SELECT order_id FROM payment WHERE pay_status IN ('완료','SUCCESS','Y') GROUP BY order_id HAVING count(*) > 1) t;

-- [PY04] 결제 | 성공 결제 금액이 (주문 총액 − 할인)과 다름
-- 규칙(가정): 결제금액 = 총액 − 할인
-- 결과: 165 건
SELECT count(*) FROM payment p JOIN orders o ON o.order_id = p.order_id WHERE p.pay_status IN ('완료','SUCCESS','Y') AND p.amount IS DISTINCT FROM o.total_price - coalesce(o.discount, 0);

-- [PY05] 결제 | 결제 수단 표기 혼재(card/CARD/카드, kakaopay/카카오페이)
-- 규칙(가정): 결제 수단은 정해진 코드 중 하나다
-- 결과: 895 행
SELECT count(*) FROM payment WHERE pay_method IS NULL OR pay_method NOT IN ('카드','계좌이체','무통장','카카오페이','네이버페이','토스','휴대폰');

-- [PY06] 결제 | 결제 상태 표기 혼재(SUCCESS/Y/완료)
-- 규칙(가정): 결제 상태는 대기/완료/실패/취소 중 하나다
-- 결과: 1036 행
SELECT count(*) FROM payment WHERE pay_status IS NULL OR pay_status NOT IN ('대기','완료','실패','취소');

-- [PY07] 결제 | 카드번호 16자리를 평문으로 저장
-- 규칙(가정): 카드번호 전체를 저장하지 않는다(마스킹, PCI-DSS)
-- 결과: 1176 행
SELECT count(*) FROM payment WHERE card_no ~ '^\d{4}-?\d{4}-?\d{4}-?\d{4}$';

-- [PY08] 결제 | 카드가 아닌 결제에 카드번호가 있음
-- 규칙(가정): 카드번호는 카드 결제에만 있다
-- 결과: 293 행
SELECT count(*) FROM payment WHERE card_no IS NOT NULL AND pay_method NOT IN ('카드','card','CARD');

-- [PY09] 결제 | 결제일이 주문일보다 빠름
-- 규칙(가정): 결제는 주문 이후에 일어난다
-- 결과: 222 행
SELECT count(*) FROM payment p JOIN orders o ON o.order_id = p.order_id WHERE (CASE WHEN pg_input_is_valid(CASE WHEN p.pay_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(p.pay_date,1,10),'/','-') WHEN p.pay_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(p.pay_date,7,4)||'-'||substr(p.pay_date,1,2)||'-'||substr(p.pay_date,4,2) WHEN p.pay_date ~ '^\d{8}(\d{6})?$' THEN substr(p.pay_date,1,4)||'-'||substr(p.pay_date,5,2)||'-'||substr(p.pay_date,7,2) WHEN p.pay_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(p.pay_date,1,2)||'-'||substr(p.pay_date,4,2)||'-'||substr(p.pay_date,7,2) END, 'date') THEN (CASE WHEN p.pay_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(p.pay_date,1,10),'/','-') WHEN p.pay_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(p.pay_date,7,4)||'-'||substr(p.pay_date,1,2)||'-'||substr(p.pay_date,4,2) WHEN p.pay_date ~ '^\d{8}(\d{6})?$' THEN substr(p.pay_date,1,4)||'-'||substr(p.pay_date,5,2)||'-'||substr(p.pay_date,7,2) WHEN p.pay_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(p.pay_date,1,2)||'-'||substr(p.pay_date,4,2)||'-'||substr(p.pay_date,7,2) END)::date END) < (CASE WHEN pg_input_is_valid(CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END, 'date') THEN (CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END)::date END);

-- [PY10] 결제 | 결제완료 이후 상태인 주문에 성공 결제가 없음
-- 규칙(가정): 결제완료·배송 단계의 주문에는 성공 결제가 있어야 한다
-- 결과: 861 건
SELECT count(*) FROM orders o WHERE o.status IN ('결제완료','PAID','배송준비','배송중','SHIPPING','배송완료','DONE') AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.order_id = o.order_id AND p.pay_status IN ('완료','SUCCESS','Y'));

-- [PY11] 결제 | 취소 주문에 성공 결제가 남아 있음(환불 누락 의심)
-- 규칙(가정): 취소된 주문의 결제는 취소(환불) 상태여야 한다
-- 결과: 118 건
SELECT count(*) FROM orders o WHERE o.status = '취소' AND EXISTS (SELECT 1 FROM payment p WHERE p.order_id = o.order_id AND p.pay_status IN ('완료','SUCCESS','Y'));

-- [D01] 배송 | delivery_id 중복 또는 NULL(PK 없음)
-- 규칙(가정): 배송 ID는 유일하다
-- 결과: 0 행
SELECT count(*) FROM delivery d WHERE d.delivery_id IS NULL OR (SELECT count(*) FROM delivery x WHERE x.delivery_id = d.delivery_id) > 1;

-- [D02] 배송 | 존재하지 않는 주문의 배송
-- 규칙(가정): 배송은 존재하는 주문에 속한다
-- 결과: 83 행
SELECT count(*) FROM delivery d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id);

-- [D03] 배송 | 한 주문에 배송이 여러 건
-- 규칙(가정): 주문 하나에 배송은 1건이다(분할 배송 없음)
-- 결과: 121 건(주문)
SELECT count(*) FROM (SELECT order_id FROM delivery GROUP BY order_id HAVING count(*) > 1) t;

-- [D04] 배송 | 서로 다른 주문이 같은 송장번호를 사용
-- 규칙(가정): 송장번호는 (택배사, 송장번호) 단위로 유일하다
-- 결과: 62 행
SELECT count(*) FROM delivery d WHERE d.tracking_no IS NOT NULL AND EXISTS (SELECT 1 FROM delivery x WHERE x.tracking_no = d.tracking_no AND x.order_id <> d.order_id);

-- [D05] 배송 | 배송 상태 표기 혼재(DELIVERED/완료/배송완료)
-- 규칙(가정): 배송 상태는 배송준비/배송중/배송완료/반송 중 하나다
-- 결과: 883 행
SELECT count(*) FROM delivery WHERE status IS NULL OR status NOT IN ('배송준비','배송중','배송완료','반송');

-- [D06] 배송 | 택배사 표기 혼재(CJ / CJ대한통운)
-- 규칙(가정): 택배사는 코드 테이블 값 하나로 표기한다
-- 결과: 389 행
SELECT count(*) FROM delivery WHERE courier IS NULL OR courier IN ('CJ');

-- [D07] 배송 | 도착일이 발송일보다 빠름
-- 규칙(가정): 도착일은 발송일 이후다
-- 결과: 186 행
SELECT count(*) FROM delivery WHERE (CASE WHEN pg_input_is_valid(CASE WHEN arrive_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(arrive_date,1,10),'/','-') WHEN arrive_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(arrive_date,7,4)||'-'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2) WHEN arrive_date ~ '^\d{8}(\d{6})?$' THEN substr(arrive_date,1,4)||'-'||substr(arrive_date,5,2)||'-'||substr(arrive_date,7,2) WHEN arrive_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2)||'-'||substr(arrive_date,7,2) END, 'date') THEN (CASE WHEN arrive_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(arrive_date,1,10),'/','-') WHEN arrive_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(arrive_date,7,4)||'-'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2) WHEN arrive_date ~ '^\d{8}(\d{6})?$' THEN substr(arrive_date,1,4)||'-'||substr(arrive_date,5,2)||'-'||substr(arrive_date,7,2) WHEN arrive_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2)||'-'||substr(arrive_date,7,2) END)::date END) < (CASE WHEN pg_input_is_valid(CASE WHEN ship_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(ship_date,1,10),'/','-') WHEN ship_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(ship_date,7,4)||'-'||substr(ship_date,1,2)||'-'||substr(ship_date,4,2) WHEN ship_date ~ '^\d{8}(\d{6})?$' THEN substr(ship_date,1,4)||'-'||substr(ship_date,5,2)||'-'||substr(ship_date,7,2) WHEN ship_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(ship_date,1,2)||'-'||substr(ship_date,4,2)||'-'||substr(ship_date,7,2) END, 'date') THEN (CASE WHEN ship_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(ship_date,1,10),'/','-') WHEN ship_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(ship_date,7,4)||'-'||substr(ship_date,1,2)||'-'||substr(ship_date,4,2) WHEN ship_date ~ '^\d{8}(\d{6})?$' THEN substr(ship_date,1,4)||'-'||substr(ship_date,5,2)||'-'||substr(ship_date,7,2) WHEN ship_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(ship_date,1,2)||'-'||substr(ship_date,4,2)||'-'||substr(ship_date,7,2) END)::date END);

-- [D08] 배송 | 배송완료인데 도착일이 없음
-- 규칙(가정): 배송완료면 도착일이 있어야 한다
-- 결과: 200 행
SELECT count(*) FROM delivery WHERE status IN ('배송완료','완료','DELIVERED') AND arrive_date IS NULL;

-- [D09] 배송 | 배송준비·배송중인데 도착일이 있음
-- 규칙(가정): 도착 전 상태에는 도착일이 없어야 한다
-- 결과: 776 행
SELECT count(*) FROM delivery WHERE status IN ('배송준비','배송중') AND arrive_date IS NOT NULL;

-- [D10] 배송 | 발송일이 주문일보다 빠름
-- 규칙(가정): 발송은 주문 이후다
-- 결과: 228 행
SELECT count(*) FROM delivery d JOIN orders o ON o.order_id = d.order_id WHERE (CASE WHEN pg_input_is_valid(CASE WHEN d.ship_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(d.ship_date,1,10),'/','-') WHEN d.ship_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(d.ship_date,7,4)||'-'||substr(d.ship_date,1,2)||'-'||substr(d.ship_date,4,2) WHEN d.ship_date ~ '^\d{8}(\d{6})?$' THEN substr(d.ship_date,1,4)||'-'||substr(d.ship_date,5,2)||'-'||substr(d.ship_date,7,2) WHEN d.ship_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(d.ship_date,1,2)||'-'||substr(d.ship_date,4,2)||'-'||substr(d.ship_date,7,2) END, 'date') THEN (CASE WHEN d.ship_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(d.ship_date,1,10),'/','-') WHEN d.ship_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(d.ship_date,7,4)||'-'||substr(d.ship_date,1,2)||'-'||substr(d.ship_date,4,2) WHEN d.ship_date ~ '^\d{8}(\d{6})?$' THEN substr(d.ship_date,1,4)||'-'||substr(d.ship_date,5,2)||'-'||substr(d.ship_date,7,2) WHEN d.ship_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(d.ship_date,1,2)||'-'||substr(d.ship_date,4,2)||'-'||substr(d.ship_date,7,2) END)::date END) < (CASE WHEN pg_input_is_valid(CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END, 'date') THEN (CASE WHEN o.order_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(o.order_date,1,10),'/','-') WHEN o.order_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(o.order_date,7,4)||'-'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2) WHEN o.order_date ~ '^\d{8}(\d{6})?$' THEN substr(o.order_date,1,4)||'-'||substr(o.order_date,5,2)||'-'||substr(o.order_date,7,2) WHEN o.order_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(o.order_date,1,2)||'-'||substr(o.order_date,4,2)||'-'||substr(o.order_date,7,2) END)::date END);

-- [D11] 배송 | 도착일이 오늘 이후(미래)
-- 규칙(가정): 도착일은 현재보다 늦을 수 없다
-- 결과: 0 행
SELECT count(*) FROM delivery WHERE (CASE WHEN pg_input_is_valid(CASE WHEN arrive_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(arrive_date,1,10),'/','-') WHEN arrive_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(arrive_date,7,4)||'-'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2) WHEN arrive_date ~ '^\d{8}(\d{6})?$' THEN substr(arrive_date,1,4)||'-'||substr(arrive_date,5,2)||'-'||substr(arrive_date,7,2) WHEN arrive_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2)||'-'||substr(arrive_date,7,2) END, 'date') THEN (CASE WHEN arrive_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(arrive_date,1,10),'/','-') WHEN arrive_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(arrive_date,7,4)||'-'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2) WHEN arrive_date ~ '^\d{8}(\d{6})?$' THEN substr(arrive_date,1,4)||'-'||substr(arrive_date,5,2)||'-'||substr(arrive_date,7,2) WHEN arrive_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(arrive_date,1,2)||'-'||substr(arrive_date,4,2)||'-'||substr(arrive_date,7,2) END)::date END) > CURRENT_DATE;

-- [D12] 배송 | 취소된 주문에 배송 기록이 있음
-- 규칙(가정): 취소 주문은 배송하지 않는다(반품은 별도 상태)
-- 결과: 23 행
SELECT count(*) FROM delivery d JOIN orders o ON o.order_id = d.order_id WHERE o.status = '취소';

-- [D13] 배송 | 성공 결제가 없는 주문이 발송됨
-- 규칙(가정): 결제 완료 후에만 발송한다
-- 결과: 1399 행
SELECT count(*) FROM delivery d WHERE d.ship_date IS NOT NULL AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.order_id = d.order_id AND p.pay_status IN ('완료','SUCCESS','Y'));

-- [D14] 배송 | 배송 날짜 형식 혼재
-- 규칙(가정): 날짜는 한 가지 형식(DATE)으로 저장한다
-- 결과: 2102 행
SELECT count(*) FROM delivery WHERE (ship_date IS NOT NULL AND ship_date !~ '^\d{4}-\d{2}-\d{2}$') OR (arrive_date IS NOT NULL AND arrive_date !~ '^\d{4}-\d{2}-\d{2}$');

-- [R01] 리뷰 | review_id 중복 또는 NULL(PK 없음)
-- 규칙(가정): 리뷰 ID는 유일하다
-- 결과: 34 행
SELECT count(*) FROM review r WHERE r.review_id IS NULL OR (SELECT count(*) FROM review x WHERE x.review_id = r.review_id) > 1;

-- [R02] 리뷰 | 평점이 1~5 범위 밖(-1, 0, 6~10)
-- 규칙(가정): 평점은 1~5 정수다
-- 결과: 232 행
SELECT count(*) FROM review WHERE rating IS NULL OR rating NOT BETWEEN 1 AND 5;

-- [R03] 리뷰 | 구매 이력이 없는 회원의 리뷰
-- 규칙(가정): 구매한 회원만 리뷰를 쓸 수 있다
-- 결과: 374 행
SELECT count(*) FROM review r WHERE NOT EXISTS (SELECT 1 FROM orders o JOIN order_detail d ON d.order_id = o.order_id WHERE o.member_id = r.member_id AND d.product_id = r.product_id);

-- [R04] 리뷰 | 같은 회원이 같은 상품에 리뷰를 여러 번 작성
-- 규칙(가정): 한 회원은 한 상품에 리뷰를 1개만 쓴다(구매 건당 1개)
-- 결과: 90 행(초과분)
SELECT coalesce(sum(n - 1), 0) FROM (SELECT count(*) AS n FROM review GROUP BY member_id, product_id HAVING count(*) > 1) t;

-- [R05] 리뷰 | 존재하지 않는 회원 또는 상품의 리뷰
-- 규칙(가정): 리뷰는 존재하는 회원과 상품을 참조한다
-- 결과: 244 행
SELECT count(*) FROM review r WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = r.member_id) OR NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = r.product_id);

-- [R06] 리뷰 | 작성자명이 회원명과 다름(중복 저장 불일치)
-- 규칙(가정): 작성자 정보는 member에서 가져온다
-- 결과: 138 행
SELECT count(*) FROM review r JOIN member m ON m.member_id = r.member_id WHERE r.writer_name IS DISTINCT FROM m.name;

-- [R07] 리뷰 | 리뷰 내용이 비어 있음
-- 규칙(가정): 리뷰 내용은 필수다
-- 결과: 231 행
SELECT count(*) FROM review WHERE content IS NULL OR trim(content) = '';

-- [R08] 리뷰 | 작성일이 오늘 이후(미래)
-- 규칙(가정): 작성일은 현재보다 늦을 수 없다
-- 결과: 10 행
SELECT count(*) FROM review WHERE (CASE WHEN pg_input_is_valid(CASE WHEN write_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(write_date,1,10),'/','-') WHEN write_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(write_date,7,4)||'-'||substr(write_date,1,2)||'-'||substr(write_date,4,2) WHEN write_date ~ '^\d{8}(\d{6})?$' THEN substr(write_date,1,4)||'-'||substr(write_date,5,2)||'-'||substr(write_date,7,2) WHEN write_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(write_date,1,2)||'-'||substr(write_date,4,2)||'-'||substr(write_date,7,2) END, 'date') THEN (CASE WHEN write_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(write_date,1,10),'/','-') WHEN write_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(write_date,7,4)||'-'||substr(write_date,1,2)||'-'||substr(write_date,4,2) WHEN write_date ~ '^\d{8}(\d{6})?$' THEN substr(write_date,1,4)||'-'||substr(write_date,5,2)||'-'||substr(write_date,7,2) WHEN write_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(write_date,1,2)||'-'||substr(write_date,4,2)||'-'||substr(write_date,7,2) END)::date END) > CURRENT_DATE;

-- [R09] 리뷰 | 회원 가입일보다 먼저 작성된 리뷰
-- 규칙(가정): 리뷰는 가입 후에 작성된다
-- 결과: 535 행
SELECT count(*) FROM review r JOIN member m ON m.member_id = r.member_id WHERE (CASE WHEN pg_input_is_valid(CASE WHEN r.write_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(r.write_date,1,10),'/','-') WHEN r.write_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(r.write_date,7,4)||'-'||substr(r.write_date,1,2)||'-'||substr(r.write_date,4,2) WHEN r.write_date ~ '^\d{8}(\d{6})?$' THEN substr(r.write_date,1,4)||'-'||substr(r.write_date,5,2)||'-'||substr(r.write_date,7,2) WHEN r.write_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(r.write_date,1,2)||'-'||substr(r.write_date,4,2)||'-'||substr(r.write_date,7,2) END, 'date') THEN (CASE WHEN r.write_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(r.write_date,1,10),'/','-') WHEN r.write_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(r.write_date,7,4)||'-'||substr(r.write_date,1,2)||'-'||substr(r.write_date,4,2) WHEN r.write_date ~ '^\d{8}(\d{6})?$' THEN substr(r.write_date,1,4)||'-'||substr(r.write_date,5,2)||'-'||substr(r.write_date,7,2) WHEN r.write_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(r.write_date,1,2)||'-'||substr(r.write_date,4,2)||'-'||substr(r.write_date,7,2) END)::date END) < (CASE WHEN pg_input_is_valid(CASE WHEN m.join_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(m.join_date,1,10),'/','-') WHEN m.join_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(m.join_date,7,4)||'-'||substr(m.join_date,1,2)||'-'||substr(m.join_date,4,2) WHEN m.join_date ~ '^\d{8}(\d{6})?$' THEN substr(m.join_date,1,4)||'-'||substr(m.join_date,5,2)||'-'||substr(m.join_date,7,2) WHEN m.join_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(m.join_date,1,2)||'-'||substr(m.join_date,4,2)||'-'||substr(m.join_date,7,2) END, 'date') THEN (CASE WHEN m.join_date ~ '^\d{4}[-/]\d{2}[-/]\d{2}' THEN replace(substr(m.join_date,1,10),'/','-') WHEN m.join_date ~ '^\d{2}-\d{2}-\d{4}$' THEN substr(m.join_date,7,4)||'-'||substr(m.join_date,1,2)||'-'||substr(m.join_date,4,2) WHEN m.join_date ~ '^\d{8}(\d{6})?$' THEN substr(m.join_date,1,4)||'-'||substr(m.join_date,5,2)||'-'||substr(m.join_date,7,2) WHEN m.join_date ~ '^\d{2}\.\d{2}\.\d{2}$' THEN '20'||substr(m.join_date,1,2)||'-'||substr(m.join_date,4,2)||'-'||substr(m.join_date,7,2) END)::date END);

-- [R10] 리뷰 | 작성일 형식 혼재
-- 규칙(가정): 날짜는 한 가지 형식(TIMESTAMP)으로 저장한다
-- 결과: 869 행
SELECT count(*) FROM review WHERE write_date IS NULL OR write_date !~ '^\d{4}-\d{2}-\d{2}$';
