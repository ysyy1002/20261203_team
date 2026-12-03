-- ============================================================================
-- TechMarket 새 스키마 (techmarket_new)
-- ----------------------------------------------------------------------------
-- 1단계 보고서(report_1_problems.md)의 규칙 위반을 구조적으로 막도록 설계했다.
-- 각 제약조건 위 주석의 [ID]는 보고서의 문제 ID다.
--
-- 설계 원칙
--   - 모든 테이블에 PK, 모든 참조에 FK                                [S01][S02]
--   - 날짜는 DATE/TIMESTAMPTZ, 금액·포인트는 정수형                   [S03]
--   - 상태값은 CHECK로 허용 값 고정, 택배사·등급은 코드 테이블
--   - 같은 정보를 두 곳에 저장하지 않음(카테고리명, 회원명, 쿠폰 목록 등)
--   - 행 하나로 검사할 수 없는 규칙(여러 테이블에 걸친 규칙)은 트리거로 검사
--
-- 실행: 이 파일은 techmarket_new 스키마가 없을 때 한 번 실행한다.
--       다시 만들려면 먼저 DROP SCHEMA techmarket_new CASCADE; 를 직접 실행한다.
--       (이관한 데이터가 있으면 함께 지워지므로 이 파일에는 DROP을 넣지 않았다.)
-- 기존 techmarket 스키마는 읽지도 수정하지도 않는다.
-- ============================================================================

BEGIN;

CREATE SCHEMA techmarket_new;
SET search_path TO techmarket_new;


-- ============================================================================
-- 1. 코드 테이블
-- ============================================================================

-- 회원 등급 [M09]
CREATE TABLE grade (
    grade_code  varchar(10) PRIMARY KEY,
    grade_name  varchar(20) NOT NULL,
    sort_order  smallint    NOT NULL,
    -- [M09] 같은 등급을 다른 이름으로 중복 등록하지 못하게 한다(GOLD/골드 혼재 방지)
    CONSTRAINT uq_grade_name UNIQUE (grade_name),
    CONSTRAINT uq_grade_sort UNIQUE (sort_order)
);
INSERT INTO grade (grade_code, grade_name, sort_order) VALUES
    ('BRONZE', '브론즈', 1), ('SILVER', '실버', 2), ('GOLD', '골드', 3), ('VIP', 'VIP', 4);

-- 택배사 [D06]
CREATE TABLE courier (
    courier_code varchar(10) PRIMARY KEY,
    courier_name varchar(30) NOT NULL,
    -- [D06] 'CJ'와 'CJ대한통운'처럼 같은 택배사가 두 번 등록되지 않게 한다
    CONSTRAINT uq_courier_name UNIQUE (courier_name)
);
INSERT INTO courier (courier_code, courier_name) VALUES
    ('CJ', 'CJ대한통운'), ('LOTTE', '롯데택배'), ('HANJIN', '한진택배'),
    ('EPOST', '우체국'), ('LOGEN', '로젠'), ('COUPANG', '쿠팡');


-- ============================================================================
-- 2. 회원
-- ============================================================================
CREATE TABLE member (
    member_id     bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- [S01]
    email         varchar(255) NOT NULL,                             -- [M02] 이메일 필수
    password_hash varchar(255) NOT NULL,
    name          varchar(50)  NOT NULL,
    phone         varchar(13)  NOT NULL,                             -- [M04] bigint가 아닌 문자열
    birth         date,                                              -- [M05][M06] DATE 타입, 모르면 NULL
    address       varchar(255),
    grade_code    varchar(10)  NOT NULL DEFAULT 'BRONZE',
    point         integer      NOT NULL DEFAULT 0,                   -- [M10] 숫자형, NULL 없음
    joined_at     timestamptz  NOT NULL DEFAULT now(),               -- [M07] TIMESTAMPTZ
    is_deleted    boolean      NOT NULL DEFAULT false,               -- [M14] 0/1/Y/N 대신 boolean
    deleted_at    timestamptz,

    -- [M02] 이메일 형식 검사
    CONSTRAINT ck_member_email_format
        CHECK (email ~ '^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$'),
    -- [M03] 비밀번호는 bcrypt/argon2 해시만 저장(평문 저장 금지)
    CONSTRAINT ck_member_password_hashed
        CHECK (password_hash ~ '^\$(2[aby]\$\d{2}\$.{53}|argon2(id|i|d)\$.+)$'),
    -- [M04][O04] 전화번호는 010-0000-0000 형식(앞자리 0 보존)
    CONSTRAINT ck_member_phone_format
        CHECK (phone ~ '^01[016789]-\d{3,4}-\d{4}$'),
    -- [M06] 생년월일은 실제 존재할 수 있는 과거 날짜
    CONSTRAINT ck_member_birth_range
        CHECK (birth IS NULL OR (birth >= DATE '1900-01-01' AND birth <= CURRENT_DATE)),
    -- [M09] 등급은 grade 코드 테이블에 있는 값만
    CONSTRAINT fk_member_grade
        FOREIGN KEY (grade_code) REFERENCES grade (grade_code),
    -- [M11] 포인트는 0 이상
    CONSTRAINT ck_member_point_nonneg
        CHECK (point >= 0),
    -- [M08] 가입일은 미래일 수 없음
    CONSTRAINT ck_member_joined_not_future
        CHECK (joined_at <= now()),
    -- [M14] 탈퇴 여부와 탈퇴일이 서로 맞아야 함
    CONSTRAINT ck_member_deleted_at
        CHECK ((is_deleted AND deleted_at IS NOT NULL) OR (NOT is_deleted AND deleted_at IS NULL))
);
-- [M01] 이메일은 회원마다 유일(대소문자·앞뒤 공백 무시)
CREATE UNIQUE INDEX uq_member_email ON member (lower(btrim(email)));


-- 포인트 이력 [M11]: 잔액(member.point)은 이력의 합으로만 바뀐다
CREATE TABLE point_history (
    history_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id   bigint       NOT NULL,
    amount      integer      NOT NULL,
    reason      varchar(100) NOT NULL,
    order_id    bigint,                                   -- 주문 관련 적립·사용이면 주문 번호 (FK는 orders 생성 후 추가)
    created_at  timestamptz  NOT NULL DEFAULT now(),
    -- [S02] 존재하는 회원의 이력만
    CONSTRAINT fk_point_history_member
        FOREIGN KEY (member_id) REFERENCES member (member_id),
    -- [M11] 0포인트 변동은 기록하지 않음
    CONSTRAINT ck_point_history_amount_nonzero
        CHECK (amount <> 0)
);


-- ============================================================================
-- 3. 카테고리·상품
-- ============================================================================
CREATE TABLE category (
    cat_id     integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- [C01] cat_id 중복 불가
    cat_name   varchar(50) NOT NULL,
    parent_id  integer,                                           -- NULL이면 최상위
    use_yn     boolean NOT NULL DEFAULT true,                     -- [C06] 1/Y/y/N 대신 boolean

    -- [C02] 상위 카테고리는 실제 존재해야 함
    CONSTRAINT fk_category_parent
        FOREIGN KEY (parent_id) REFERENCES category (cat_id),
    -- [C03] 자기 자신을 부모로 지정 금지(2단계 이상 순환은 트리거로 검사)
    CONSTRAINT ck_category_not_self_parent
        CHECK (parent_id IS NULL OR parent_id <> cat_id),
    -- [C05] 이름 앞뒤 공백 금지, 빈 이름 금지
    CONSTRAINT ck_category_name_trimmed
        CHECK (cat_name = btrim(cat_name) AND cat_name <> ''),
    -- [C04] 같은 상위 아래에 같은 이름 금지(최상위끼리도 NULL을 같은 값으로 비교)
    CONSTRAINT uq_category_parent_name
        UNIQUE NULLS NOT DISTINCT (parent_id, cat_name)
);


CREATE TABLE product (
    product_id   bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_name varchar(200) NOT NULL,
    cat_id       integer      NOT NULL,                  -- [P01] 카테고리명 텍스트 컬럼은 두지 않음
    price        integer      NOT NULL,                  -- [P06] 숫자형 정가
    sale_price   integer      NOT NULL,
    stock        integer      NOT NULL DEFAULT 0,
    seller_name  varchar(100) NOT NULL,
    status       varchar(10)  NOT NULL DEFAULT '판매중',
    reg_at       timestamptz  NOT NULL DEFAULT now(),    -- [P11] TIMESTAMPTZ

    -- [P02][P03] 존재하는(유일하게 식별되는) 카테고리에만 속함
    CONSTRAINT fk_product_category
        FOREIGN KEY (cat_id) REFERENCES category (cat_id),
    -- [P06] 정가는 0보다 큼
    CONSTRAINT ck_product_price_positive
        CHECK (price > 0),
    -- [P07] 0 ≤ 판매가 ≤ 정가
    CONSTRAINT ck_product_sale_price_range
        CHECK (sale_price >= 0 AND sale_price <= price),
    -- [P08] 재고는 0 이상
    CONSTRAINT ck_product_stock_nonneg
        CHECK (stock >= 0),
    -- [P09] 판매 상태는 정해진 3가지 값만
    CONSTRAINT ck_product_status
        CHECK (status IN ('판매중', '품절', '판매중지')),
    -- [P10] 판매중지가 아니면 '품절'은 재고 0과 정확히 일치
    CONSTRAINT ck_product_status_stock
        CHECK (status = '판매중지' OR (status = '품절') = (stock = 0))
);


-- ============================================================================
-- 4. 쿠폰
-- ============================================================================
CREATE TABLE coupon (
    coupon_id      integer GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    coupon_name    varchar(100) NOT NULL,
    discount_type  varchar(4)   NOT NULL,
    discount_value integer      NOT NULL,   -- [CP01] 정률이면 %, 정액이면 원(기존 discount_rate의 의미 혼용 해소)
    min_order      integer      NOT NULL DEFAULT 0,
    start_date     date         NOT NULL,   -- [CP06] DATE 타입
    end_date       date         NOT NULL,

    -- [CP01] 할인 유형은 RATE(정률)/AMT(정액) 두 가지만
    CONSTRAINT ck_coupon_discount_type
        CHECK (discount_type IN ('RATE', 'AMT')),
    -- [CP02] 할인값은 0보다 크고, 정률이면 100% 이하
    CONSTRAINT ck_coupon_discount_value
        CHECK (discount_value > 0 AND (discount_type <> 'RATE' OR discount_value <= 100)),
    -- [CP05] 최소 주문금액은 0 이상
    CONSTRAINT ck_coupon_min_order_nonneg
        CHECK (min_order >= 0),
    -- [CP04] 정액 할인액은 최소 주문금액보다 작아야 함(결제금액이 0원 이하가 되지 않게)
    CONSTRAINT ck_coupon_amt_below_min_order
        CHECK (discount_type <> 'AMT' OR discount_value < min_order),
    -- [CP03] 시작일 ≤ 종료일
    CONSTRAINT ck_coupon_period
        CHECK (start_date <= end_date)
);


-- 회원 보유 쿠폰 [M12][M13]: 콤마 문자열(member.coupon_list) 대신 관계 테이블
CREATE TABLE member_coupon (
    member_coupon_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    member_id        bigint      NOT NULL,
    coupon_id        integer     NOT NULL,
    issued_at        timestamptz NOT NULL DEFAULT now(),
    -- [M12][S02] 존재하는 회원에게만 발급
    CONSTRAINT fk_member_coupon_member
        FOREIGN KEY (member_id) REFERENCES member (member_id),
    -- [M13] 존재하는 쿠폰만 보유
    CONSTRAINT fk_member_coupon_coupon
        FOREIGN KEY (coupon_id) REFERENCES coupon (coupon_id),
    -- [O18] 같은 쿠폰은 회원당 1장만 발급(1회 사용은 orders의 부분 유니크 인덱스로 보장)
    CONSTRAINT uq_member_coupon
        UNIQUE (member_id, coupon_id)
);


-- ============================================================================
-- 5. 장바구니
-- ============================================================================
CREATE TABLE cart (
    member_id  bigint      NOT NULL,
    product_id bigint      NOT NULL,
    qty        integer     NOT NULL,
    added_at   timestamptz NOT NULL DEFAULT now(),   -- [CA06] TIMESTAMPTZ
    -- [CA01][S01] 회원·상품당 한 행(같은 상품을 또 담으면 수량을 늘림)
    CONSTRAINT pk_cart PRIMARY KEY (member_id, product_id),
    -- [CA03] 존재하는 회원의 장바구니만
    CONSTRAINT fk_cart_member
        FOREIGN KEY (member_id) REFERENCES member (member_id) ON DELETE CASCADE,
    -- [CA04] 존재하는 상품만 담기
    CONSTRAINT fk_cart_product
        FOREIGN KEY (product_id) REFERENCES product (product_id) ON DELETE CASCADE,
    -- [CA02] 수량은 1 이상
    CONSTRAINT ck_cart_qty_positive
        CHECK (qty >= 1)
);


-- ============================================================================
-- 6. 주문·주문상세
-- ============================================================================
CREATE TABLE orders (
    order_id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- [O01]
    member_id        bigint       NOT NULL,
    order_at         timestamptz  NOT NULL DEFAULT now(),               -- [O05] TIMESTAMPTZ
    -- [O03] 주문자 이름·연락처는 member에서 조인(중복 저장 안 함).
    --       아래 3개는 '배송지' 스냅샷이므로 회원 정보와 달라도 된다.
    receiver_name    varchar(50)  NOT NULL,
    receiver_phone   varchar(13)  NOT NULL,
    ship_address     varchar(255) NOT NULL,
    total_price      bigint       NOT NULL,                             -- 상품 금액 합계(할인 전)
    member_coupon_id bigint,
    discount         bigint       NOT NULL DEFAULT 0,
    pay_amount       bigint GENERATED ALWAYS AS (total_price - discount) STORED,  -- [PY04] 결제해야 할 금액
    status           varchar(10)  NOT NULL DEFAULT '주문완료',

    -- [O02] 존재하는 회원의 주문만
    CONSTRAINT fk_orders_member
        FOREIGN KEY (member_id) REFERENCES member (member_id),
    -- [O11][O17] 회원이 보유한 쿠폰(member_coupon)만 사용
    CONSTRAINT fk_orders_member_coupon
        FOREIGN KEY (member_coupon_id) REFERENCES member_coupon (member_coupon_id),
    -- [O04] 연락처 형식 통일
    CONSTRAINT ck_orders_receiver_phone_format
        CHECK (receiver_phone ~ '^0\d{1,2}-\d{3,4}-\d{4}$'),
    -- [O06] 주문일시는 미래일 수 없음
    CONSTRAINT ck_orders_order_at_not_future
        CHECK (order_at <= now()),
    -- [O09] 총액은 0 이상(상세 합계와의 일치는 트리거로 검사)
    CONSTRAINT ck_orders_total_nonneg
        CHECK (total_price >= 0),
    -- [O13] 0 ≤ 할인 ≤ 총액
    CONSTRAINT ck_orders_discount_range
        CHECK (discount >= 0 AND discount <= total_price),
    -- [O12] 쿠폰이 없으면 할인도 0
    CONSTRAINT ck_orders_discount_needs_coupon
        CHECK (member_coupon_id IS NOT NULL OR discount = 0),
    -- [O07][O08] 주문 상태는 정해진 7가지 값만(숫자 코드·영문 혼용 금지)
    CONSTRAINT ck_orders_status
        CHECK (status IN ('주문완료', '결제완료', '배송준비', '배송중', '배송완료', '취소', '반품'))
);
-- [O18] 보유 쿠폰 1장은 취소되지 않은 주문 1건에서만 사용(취소하면 쿠폰이 복원되어 다시 사용 가능)
CREATE UNIQUE INDEX uq_orders_coupon_once
    ON orders (member_coupon_id)
    WHERE member_coupon_id IS NOT NULL AND status <> '취소';

-- [S02] 포인트 이력의 주문 참조
ALTER TABLE point_history
    ADD CONSTRAINT fk_point_history_order FOREIGN KEY (order_id) REFERENCES orders (order_id);


CREATE TABLE order_detail (
    detail_id    bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id     bigint       NOT NULL,
    product_id   bigint       NOT NULL,
    product_name varchar(200) NOT NULL,   -- 주문 시점 상품명 스냅샷(이후 상품명이 바뀌어도 주문 내역 보존)
    unit_price   integer      NOT NULL,   -- 주문 시점 단가 스냅샷
    qty          integer      NOT NULL,
    -- [OD03] 소계는 직접 입력하지 않고 단가 × 수량으로 자동 계산
    subtotal     bigint GENERATED ALWAYS AS (unit_price::bigint * qty) STORED,

    -- [OD01] 존재하는 주문의 상세만(주문이 지워지면 상세도 함께 삭제)
    CONSTRAINT fk_order_detail_order
        FOREIGN KEY (order_id) REFERENCES orders (order_id) ON DELETE CASCADE,
    -- [OD02] 존재하는 상품만(주문된 상품은 삭제 불가 → 판매중지로 처리)
    CONSTRAINT fk_order_detail_product
        FOREIGN KEY (product_id) REFERENCES product (product_id),
    -- [OD04] 수량 ≥ 1
    CONSTRAINT ck_order_detail_qty_positive
        CHECK (qty >= 1),
    -- [OD04] 단가 ≥ 0
    CONSTRAINT ck_order_detail_price_nonneg
        CHECK (unit_price >= 0),
    -- [OD05] 한 주문에 같은 상품은 한 행
    CONSTRAINT uq_order_detail_order_product
        UNIQUE (order_id, product_id)
);


-- ============================================================================
-- 7. 결제
-- ============================================================================
CREATE TABLE payment (
    pay_id      bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- [PY01]
    order_id    bigint      NOT NULL,
    pay_method  varchar(10) NOT NULL,
    amount      bigint      NOT NULL,
    status      varchar(4)  NOT NULL DEFAULT '대기',
    paid_at     timestamptz NOT NULL DEFAULT now(),
    card_masked varchar(19),                                       -- [PY07] 마스킹된 카드번호만

    -- [PY02] 존재하는 주문의 결제만
    CONSTRAINT fk_payment_order
        FOREIGN KEY (order_id) REFERENCES orders (order_id),
    -- [PY05] 결제 수단은 정해진 값만(card/CARD/카드 혼용 금지)
    CONSTRAINT ck_payment_method
        CHECK (pay_method IN ('카드', '계좌이체', '무통장', '카카오페이', '네이버페이', '토스', '휴대폰')),
    -- [PY06] 결제 상태는 4가지 값만(SUCCESS/Y 금지)
    CONSTRAINT ck_payment_status
        CHECK (status IN ('대기', '완료', '실패', '취소')),
    -- [PY04] 결제 금액은 0 이상(주문 금액과의 일치는 트리거로 검사)
    CONSTRAINT ck_payment_amount_nonneg
        CHECK (amount >= 0),
    -- [PY07] 카드번호는 앞 6자리·뒤 4자리만 남긴 마스킹 형식(예: 1234-56**-****-7890)
    CONSTRAINT ck_payment_card_masked
        CHECK (card_masked IS NULL OR card_masked ~ '^\d{4}-\d{2}\*\*-\*{4}-\d{4}$'),
    -- [PY08] 카드 결제가 아니면 카드번호 없음
    CONSTRAINT ck_payment_card_only_for_card
        CHECK (pay_method = '카드' OR card_masked IS NULL)
);
-- [PY03] 주문 하나에 '완료' 결제는 최대 1건(중복 결제 방지)
CREATE UNIQUE INDEX uq_payment_one_success
    ON payment (order_id)
    WHERE status = '완료';


-- ============================================================================
-- 8. 배송
-- ============================================================================
CREATE TABLE delivery (
    delivery_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- [D01]
    order_id     bigint      NOT NULL,
    courier_code varchar(10),
    tracking_no  varchar(30),
    status       varchar(4)  NOT NULL DEFAULT '배송준비',
    shipped_at   date,                                              -- [D14] DATE 타입
    arrived_at   date,
    -- 받는 사람·주소는 orders의 배송지 스냅샷을 사용(중복 저장 안 함)

    -- [D02] 존재하는 주문의 배송만
    CONSTRAINT fk_delivery_order
        FOREIGN KEY (order_id) REFERENCES orders (order_id),
    -- [D03] 주문 하나에 배송 1건
    CONSTRAINT uq_delivery_order
        UNIQUE (order_id),
    -- [D06] 택배사는 코드 테이블 값만
    CONSTRAINT fk_delivery_courier
        FOREIGN KEY (courier_code) REFERENCES courier (courier_code),
    -- [D04] 같은 택배사 안에서 송장번호는 유일
    CONSTRAINT uq_delivery_tracking
        UNIQUE (courier_code, tracking_no),
    -- [D05] 배송 상태는 4가지 값만(DELIVERED/완료 금지)
    CONSTRAINT ck_delivery_status
        CHECK (status IN ('배송준비', '배송중', '배송완료', '반송')),
    -- [D07] 도착일 ≥ 발송일
    CONSTRAINT ck_delivery_dates_order
        CHECK (arrived_at IS NULL OR (shipped_at IS NOT NULL AND arrived_at >= shipped_at)),
    -- [D11] 도착일은 미래일 수 없음
    CONSTRAINT ck_delivery_arrived_not_future
        CHECK (arrived_at IS NULL OR arrived_at <= CURRENT_DATE),
    -- [D08][D09] 상태와 날짜가 맞아야 함
    --   배송준비: 발송·도착일 없음 / 배송중: 발송일만 / 배송완료: 둘 다 / 반송: 발송일 필수
    CONSTRAINT ck_delivery_status_dates
        CHECK (
            (status = '배송준비' AND shipped_at IS NULL     AND arrived_at IS NULL) OR
            (status = '배송중'   AND shipped_at IS NOT NULL AND arrived_at IS NULL) OR
            (status = '배송완료' AND shipped_at IS NOT NULL AND arrived_at IS NOT NULL) OR
            (status = '반송'     AND shipped_at IS NOT NULL)
        ),
    -- [D04] 발송했으면 택배사와 송장번호가 있어야 함
    CONSTRAINT ck_delivery_tracking_when_shipped
        CHECK (shipped_at IS NULL OR (courier_code IS NOT NULL AND tracking_no IS NOT NULL))
);


-- ============================================================================
-- 9. 리뷰
-- ============================================================================
CREATE TABLE review (
    review_id  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,   -- [R01]
    -- [R03][R05][R06] 리뷰는 '주문상세'를 참조한다.
    --   작성자(회원)와 상품은 주문상세 → 주문에서 결정되므로
    --   member_id·product_id·writer_name을 따로 저장하지 않는다(구매하지 않은 상품 리뷰 불가).
    detail_id  bigint      NOT NULL,
    rating     smallint    NOT NULL,
    content    text        NOT NULL,                              -- [R07] 내용 필수
    written_at timestamptz NOT NULL DEFAULT now(),                -- [R10] TIMESTAMPTZ

    -- [R03][R05] 실제 구매한 주문상세에만 리뷰 가능
    CONSTRAINT fk_review_detail
        FOREIGN KEY (detail_id) REFERENCES order_detail (detail_id),
    -- [R04] 구매 건(주문상세)당 리뷰 1개
    CONSTRAINT uq_review_detail
        UNIQUE (detail_id),
    -- [R02] 평점은 1~5
    CONSTRAINT ck_review_rating_range
        CHECK (rating BETWEEN 1 AND 5),
    -- [R07] 공백만 있는 내용 금지
    CONSTRAINT ck_review_content_not_blank
        CHECK (btrim(content) <> ''),
    -- [R08] 작성일은 미래일 수 없음
    CONSTRAINT ck_review_written_not_future
        CHECK (written_at <= now())
);


-- ============================================================================
-- 10. FK 조회용 인덱스 (PK·UNIQUE로 이미 인덱스가 있는 컬럼은 제외)
-- ============================================================================
CREATE INDEX ix_point_history_member ON point_history (member_id);
CREATE INDEX ix_category_parent      ON category (parent_id);
CREATE INDEX ix_product_category     ON product (cat_id);
CREATE INDEX ix_member_coupon_coupon ON member_coupon (coupon_id);
CREATE INDEX ix_cart_product         ON cart (product_id);
CREATE INDEX ix_orders_member        ON orders (member_id);
CREATE INDEX ix_order_detail_product ON order_detail (product_id);
CREATE INDEX ix_payment_order        ON payment (order_id);


-- ============================================================================
-- 11. 트리거: 여러 행·테이블에 걸친 규칙
-- ============================================================================

-- ---------------------------------------------------------------------------
-- [C03] 카테고리 순환 참조 금지
-- [P04] 상품이 등록된 카테고리 아래에는 하위 카테고리를 만들 수 없음(상품은 말단에만)
-- [P05] 판매중 상품이 있는 카테고리는 사용 중지할 수 없음
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_category_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    IF NEW.parent_id IS NOT NULL THEN
        -- [C03] 새 부모에서 위로 올라가다 자기 자신을 만나면 순환
        IF EXISTS (
            WITH RECURSIVE up(id) AS (
                SELECT NEW.parent_id
                UNION
                SELECT c.parent_id FROM category c JOIN up ON c.cat_id = up.id
                WHERE c.parent_id IS NOT NULL
            )
            SELECT 1 FROM up WHERE id = NEW.cat_id
        ) THEN
            RAISE EXCEPTION '[C03] 카테고리 순환 참조: % 의 상위로 % 를 지정할 수 없습니다', NEW.cat_id, NEW.parent_id;
        END IF;
        -- [P04] 부모 카테고리에 상품이 있으면 하위 카테고리 추가 불가
        IF EXISTS (SELECT 1 FROM product p WHERE p.cat_id = NEW.parent_id) THEN
            RAISE EXCEPTION '[P04] 상품이 등록된 카테고리(%) 아래에는 하위 카테고리를 만들 수 없습니다', NEW.parent_id;
        END IF;
    END IF;
    -- [P05] 판매중 상품이 있으면 사용 중지 불가
    IF TG_OP = 'UPDATE' AND OLD.use_yn AND NOT NEW.use_yn
       AND EXISTS (SELECT 1 FROM product p WHERE p.cat_id = NEW.cat_id AND p.status = '판매중') THEN
        RAISE EXCEPTION '[P05] 판매중 상품이 있는 카테고리(%)는 사용 중지할 수 없습니다', NEW.cat_id;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER category_check
    BEFORE INSERT OR UPDATE ON category
    FOR EACH ROW EXECUTE FUNCTION trg_category_check();


-- ---------------------------------------------------------------------------
-- [P04] 상품은 말단(하위가 없는) 카테고리에만 등록
-- [P05] 사용 중지된 카테고리의 상품은 '판매중'일 수 없음
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_product_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM category c WHERE c.parent_id = NEW.cat_id) THEN
        RAISE EXCEPTION '[P04] 하위 카테고리가 있는 카테고리(%)에는 상품을 등록할 수 없습니다', NEW.cat_id;
    END IF;
    IF NEW.status = '판매중'
       AND EXISTS (SELECT 1 FROM category c WHERE c.cat_id = NEW.cat_id AND NOT c.use_yn) THEN
        RAISE EXCEPTION '[P05] 사용 중지된 카테고리(%)의 상품은 판매중으로 둘 수 없습니다', NEW.cat_id;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER product_check
    BEFORE INSERT OR UPDATE OF cat_id, status ON product
    FOR EACH ROW EXECUTE FUNCTION trg_product_check();


-- ---------------------------------------------------------------------------
-- [M11] 포인트 잔액은 포인트 이력으로만 변경(잔액이 음수가 되면 ck_member_point_nonneg가 막음)
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_point_history_apply() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    UPDATE member SET point = point + NEW.amount WHERE member_id = NEW.member_id;
    RETURN NEW;
END $$;

CREATE TRIGGER point_history_apply
    AFTER INSERT ON point_history
    FOR EACH ROW EXECUTE FUNCTION trg_point_history_apply();


-- ---------------------------------------------------------------------------
-- [CA05] 탈퇴 회원은 장바구니를 쓸 수 없고, 탈퇴하면 장바구니를 비움
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_cart_member_active() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM member m WHERE m.member_id = NEW.member_id AND m.is_deleted) THEN
        RAISE EXCEPTION '[CA05] 탈퇴한 회원(%)은 장바구니를 사용할 수 없습니다', NEW.member_id;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER cart_member_active
    BEFORE INSERT OR UPDATE ON cart
    FOR EACH ROW EXECUTE FUNCTION trg_cart_member_active();

CREATE FUNCTION trg_member_clear_cart() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    DELETE FROM cart WHERE member_id = NEW.member_id;
    RETURN NEW;
END $$;

CREATE TRIGGER member_clear_cart
    AFTER UPDATE OF is_deleted ON member
    FOR EACH ROW WHEN (NEW.is_deleted AND NOT OLD.is_deleted)
    EXECUTE FUNCTION trg_member_clear_cart();


-- ---------------------------------------------------------------------------
-- 주문 정합성 검사 (트랜잭션 커밋 시점에 검사하는 지연 제약 트리거)
--   주문 → 주문상세 → 결제 순서로 같은 트랜잭션에서 넣을 수 있도록 커밋 때 검사한다.
--   [O09] 총액 = 주문상세 소계 합         [O10] 주문상세 1개 이상
--   [O17] 본인 보유 쿠폰만 사용           [O14] 쿠폰 유효기간 안에서 사용
--   [O15] 최소 주문금액 이상               [O16] 할인액 = 쿠폰 규칙 계산값
--   [PY04] 완료 결제 금액 = 총액 − 할인    [PY10] 결제완료 이후 상태면 완료 결제 필요
--   [PY11] 취소 주문에는 완료 결제가 남지 않음
-- ---------------------------------------------------------------------------
CREATE FUNCTION fn_check_order(p_order_id bigint) RETURNS void
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
DECLARE
    o        orders%ROWTYPE;
    v_sum    bigint;
    v_cnt    integer;
    v_owner  bigint;
    v_type   varchar(4);
    v_value  integer;
    v_min    integer;
    v_start  date;
    v_end    date;
    v_expect bigint;
BEGIN
    SELECT * INTO o FROM orders WHERE order_id = p_order_id;
    IF NOT FOUND THEN
        RETURN;   -- 주문이 삭제된 경우
    END IF;

    SELECT coalesce(sum(subtotal), 0), count(*) INTO v_sum, v_cnt
    FROM order_detail WHERE order_id = p_order_id;

    IF v_cnt = 0 THEN
        RAISE EXCEPTION '[O10] 주문(%)에 주문상세가 없습니다', p_order_id;
    END IF;
    IF o.total_price <> v_sum THEN
        RAISE EXCEPTION '[O09] 주문(%) 총액 %이(가) 상세 소계 합 %과(와) 다릅니다', p_order_id, o.total_price, v_sum;
    END IF;

    IF o.member_coupon_id IS NOT NULL THEN
        SELECT mc.member_id, cp.discount_type, cp.discount_value, cp.min_order, cp.start_date, cp.end_date
          INTO v_owner, v_type, v_value, v_min, v_start, v_end
        FROM member_coupon mc JOIN coupon cp ON cp.coupon_id = mc.coupon_id
        WHERE mc.member_coupon_id = o.member_coupon_id;

        IF v_owner <> o.member_id THEN
            RAISE EXCEPTION '[O17] 주문(%)에 다른 회원의 쿠폰을 사용했습니다', p_order_id;
        END IF;
        IF (o.order_at AT TIME ZONE 'Asia/Seoul')::date NOT BETWEEN v_start AND v_end THEN
            RAISE EXCEPTION '[O14] 주문(%)이 쿠폰 유효기간(% ~ %) 밖입니다', p_order_id, v_start, v_end;
        END IF;
        IF o.total_price < v_min THEN
            RAISE EXCEPTION '[O15] 주문(%) 총액이 쿠폰 최소 주문금액 %에 못 미칩니다', p_order_id, v_min;
        END IF;
        v_expect := CASE v_type
                        WHEN 'RATE' THEN floor(o.total_price * v_value / 100.0)
                        ELSE least(v_value, o.total_price)
                    END;
        IF o.discount <> v_expect THEN
            RAISE EXCEPTION '[O16] 주문(%) 할인액 %이(가) 쿠폰 계산값 %과(와) 다릅니다', p_order_id, o.discount, v_expect;
        END IF;
    END IF;

    IF EXISTS (SELECT 1 FROM payment p
               WHERE p.order_id = p_order_id AND p.status = '완료' AND p.amount <> o.pay_amount) THEN
        RAISE EXCEPTION '[PY04] 주문(%)의 완료 결제 금액이 결제할 금액 %과(와) 다릅니다', p_order_id, o.pay_amount;
    END IF;

    IF o.status IN ('결제완료', '배송준비', '배송중', '배송완료')
       AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.order_id = p_order_id AND p.status = '완료') THEN
        RAISE EXCEPTION '[PY10] 주문(%) 상태가 %인데 완료된 결제가 없습니다', p_order_id, o.status;
    END IF;

    IF o.status = '취소'
       AND EXISTS (SELECT 1 FROM payment p WHERE p.order_id = p_order_id AND p.status = '완료') THEN
        RAISE EXCEPTION '[PY11] 취소된 주문(%)에 완료 결제가 남아 있습니다(결제 취소 필요)', p_order_id;
    END IF;
END $$;

CREATE FUNCTION trg_order_recheck() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        PERFORM fn_check_order(OLD.order_id);
    ELSE
        PERFORM fn_check_order(NEW.order_id);
        -- 주문상세·결제가 다른 주문으로 옮겨지면 원래 주문도 다시 검사
        IF TG_OP = 'UPDATE' AND TG_TABLE_NAME <> 'orders' AND OLD.order_id <> NEW.order_id THEN
            PERFORM fn_check_order(OLD.order_id);
        END IF;
    END IF;
    RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER orders_consistency
    AFTER INSERT OR UPDATE ON orders
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION trg_order_recheck();

CREATE CONSTRAINT TRIGGER order_detail_consistency
    AFTER INSERT OR UPDATE OR DELETE ON order_detail
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION trg_order_recheck();

CREATE CONSTRAINT TRIGGER payment_consistency
    AFTER INSERT OR UPDATE OR DELETE ON payment
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION trg_order_recheck();


-- ---------------------------------------------------------------------------
-- [PY09] 결제일시는 주문일시 이후
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_payment_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    IF NEW.paid_at < (SELECT o.order_at FROM orders o WHERE o.order_id = NEW.order_id) THEN
        RAISE EXCEPTION '[PY09] 결제일시(%)가 주문일시보다 빠릅니다', NEW.paid_at;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER payment_check
    BEFORE INSERT OR UPDATE ON payment
    FOR EACH ROW EXECUTE FUNCTION trg_payment_check();


-- ---------------------------------------------------------------------------
-- 발송(shipped_at 입력) 시점 검사
--   [D10] 발송일 ≥ 주문일      [D12] 취소 주문은 발송 불가
--   [D13] 완료된 결제가 있어야 발송 가능
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_delivery_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
DECLARE
    o orders%ROWTYPE;
BEGIN
    IF NEW.shipped_at IS NULL THEN
        RETURN NEW;
    END IF;
    SELECT * INTO o FROM orders WHERE order_id = NEW.order_id;
    IF NEW.shipped_at < (o.order_at AT TIME ZONE 'Asia/Seoul')::date THEN
        RAISE EXCEPTION '[D10] 발송일(%)이 주문일보다 빠릅니다', NEW.shipped_at;
    END IF;
    IF o.status = '취소' THEN
        RAISE EXCEPTION '[D12] 취소된 주문(%)은 발송할 수 없습니다', NEW.order_id;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM payment p WHERE p.order_id = NEW.order_id AND p.status = '완료') THEN
        RAISE EXCEPTION '[D13] 결제가 완료되지 않은 주문(%)은 발송할 수 없습니다', NEW.order_id;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER delivery_check
    BEFORE INSERT OR UPDATE ON delivery
    FOR EACH ROW EXECUTE FUNCTION trg_delivery_check();


-- ---------------------------------------------------------------------------
-- [R09] 리뷰 작성일은 해당 주문일 이후(주문은 가입 후이므로 가입일 이후도 보장)
-- [R03] 취소된 주문의 상품에는 리뷰를 쓸 수 없음
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_review_check() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
DECLARE
    o orders%ROWTYPE;
BEGIN
    SELECT o2.* INTO o
    FROM order_detail d JOIN orders o2 ON o2.order_id = d.order_id
    WHERE d.detail_id = NEW.detail_id;
    IF o.status = '취소' THEN
        RAISE EXCEPTION '[R03] 취소된 주문(%)의 상품에는 리뷰를 쓸 수 없습니다', o.order_id;
    END IF;
    IF NEW.written_at < o.order_at THEN
        RAISE EXCEPTION '[R09] 리뷰 작성일(%)이 주문일보다 빠릅니다', NEW.written_at;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER review_check
    BEFORE INSERT OR UPDATE ON review
    FOR EACH ROW EXECUTE FUNCTION trg_review_check();


-- ---------------------------------------------------------------------------
-- [R09][O06] 주문일시는 회원 가입일 이후
-- ---------------------------------------------------------------------------
CREATE FUNCTION trg_orders_after_join() RETURNS trigger
LANGUAGE plpgsql SET search_path = techmarket_new AS $$
BEGIN
    IF NEW.order_at < (SELECT m.joined_at FROM member m WHERE m.member_id = NEW.member_id) THEN
        RAISE EXCEPTION '[R09] 주문일시(%)가 회원 가입일보다 빠릅니다', NEW.order_at;
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER orders_after_join
    BEFORE INSERT OR UPDATE OF order_at, member_id ON orders
    FOR EACH ROW EXECUTE FUNCTION trg_orders_after_join();

COMMIT;
