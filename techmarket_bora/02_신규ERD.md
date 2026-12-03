# 신규 ERD (techmarket_v2)

실선 = 실제 FK. `||` 필수, `|o` 선택, `o{` 여러 건, `o|` 0~1건(UNIQUE FK)

## 제약조건 비교

| 항목 | 기존 techmarket | 신규 techmarket_v2 |
|---|---|---|
| 테이블 | 10 | 17 |
| PK | 3 | 17 |
| FK | 0 | 20 |
| UNIQUE | 0 | 14 |
| CHECK | 0 | 47 |
| NOT NULL 컬럼 | 3 | 86 |
| 트리거 | 0 | 11 |

## ERD

```mermaid
erDiagram
  cart {
    int member_id PK,FK
    int product_id PK,FK
    int qty "NOT NULL"
    timestamp added_at "NOT NULL"
    timestamp updated_at "NOT NULL"
  }
  category {
    int cat_id PK,UK
    varchar cat_name UK "NOT NULL"
    int parent_id FK,UK
    smallint depth UK "NOT NULL"
    smallint parent_depth FK
    boolean is_active "NOT NULL"
  }
  coupon {
    int coupon_id PK
    varchar coupon_name "NOT NULL"
    varchar discount_type "NOT NULL"
    int discount_value "NOT NULL"
    int min_order_amount "NOT NULL"
    date start_date "NOT NULL"
    date end_date "NOT NULL"
  }
  courier {
    smallint courier_id PK
    varchar courier_name UK "NOT NULL"
  }
  delivery {
    int delivery_id PK
    int order_id FK,UK "NOT NULL"
    smallint courier_id FK,UK "NOT NULL"
    varchar tracking_no UK
    varchar status "NOT NULL"
    date ship_date
    date arrive_date
  }
  member {
    int member_id PK
    varchar email
    varchar password_hash "NOT NULL"
    varchar name "NOT NULL"
    varchar phone
    date birth_date
    varchar address
    varchar grade_code FK "NOT NULL"
    int point_balance "NOT NULL"
    varchar status "NOT NULL"
    date joined_at "NOT NULL"
    timestamp withdrawn_at
  }
  member_coupon {
    int member_coupon_id PK,UK
    int member_id FK,UK "NOT NULL"
    int coupon_id FK "NOT NULL"
    timestamp issued_at "NOT NULL"
  }
  member_grade {
    varchar grade_code PK
    smallint grade_order UK "NOT NULL"
    bigint min_amount UK "NOT NULL"
  }
  order_detail {
    int order_detail_id PK
    int order_id FK,UK "NOT NULL"
    int product_id FK,UK "NOT NULL"
    int unit_price "NOT NULL"
    int qty "NOT NULL"
    bigint subtotal
  }
  order_status_history {
    bigint hist_id PK
    int order_id FK "NOT NULL"
    varchar from_status
    varchar to_status "NOT NULL"
    timestamp changed_at "NOT NULL"
    varchar note
  }
  orders {
    int order_id PK
    int member_id FK "NOT NULL"
    timestamp order_at "NOT NULL"
    bigint total_amount "NOT NULL"
    int member_coupon_id FK,UK
    bigint discount_amount "NOT NULL"
    bigint pay_amount
    varchar status "NOT NULL"
    varchar receiver_name "NOT NULL"
    varchar receiver_phone
    varchar ship_address "NOT NULL"
  }
  payment {
    int pay_id PK
    int order_id FK,UK "NOT NULL"
    varchar pay_method "NOT NULL"
    bigint amount "NOT NULL"
    timestamp paid_at "NOT NULL"
    varchar pay_status "NOT NULL"
    char card_last4
  }
  payment_refund {
    bigint refund_id PK
    int pay_id FK "NOT NULL"
    bigint amount "NOT NULL"
    timestamp refunded_at "NOT NULL"
    varchar reason "NOT NULL"
  }
  point_history {
    bigint point_hist_id PK
    int member_id FK "NOT NULL"
    int change_amount "NOT NULL"
    int balance_after "NOT NULL"
    varchar reason "NOT NULL"
    int order_id FK
    timestamp created_at "NOT NULL"
  }
  product {
    int product_id PK
    varchar product_name "NOT NULL"
    int cat_id FK "NOT NULL"
    int seller_id FK "NOT NULL"
    int list_price "NOT NULL"
    int sale_price "NOT NULL"
    int stock "NOT NULL"
    varchar status "NOT NULL"
    date reg_date "NOT NULL"
  }
  review {
    int review_id PK
    int order_detail_id FK,UK "NOT NULL"
    smallint rating "NOT NULL"
    text content
    timestamp created_at "NOT NULL"
  }
  seller {
    int seller_id PK
    varchar seller_name "NOT NULL"
    timestamp created_at "NOT NULL"
  }
  category |o--o{ category : "parent_id, parent_depth"
  category ||--o{ product : "cat_id"
  coupon ||--o{ member_coupon : "coupon_id"
  courier ||--o{ delivery : "courier_id"
  member ||--o{ cart : "member_id"
  member ||--o{ member_coupon : "member_id"
  member ||--o{ orders : "member_id"
  member ||--o{ point_history : "member_id"
  member_coupon |o--o| orders : "member_coupon_id, member_id"
  member_grade ||--o{ member : "grade_code"
  order_detail ||--o| review : "order_detail_id"
  orders ||--o| delivery : "order_id"
  orders ||--o{ order_detail : "order_id"
  orders ||--o{ order_status_history : "order_id"
  orders ||--o| payment : "order_id"
  orders |o--o{ point_history : "order_id"
  payment ||--o{ payment_refund : "pay_id"
  product ||--o{ cart : "product_id"
  product ||--o{ order_detail : "product_id"
  seller ||--o{ product : "seller_id"
```

## 변경 내역

| 대상 | 기존 | 신규 |
|---|---|---|
| 키·관계 | PK 3개 테이블만, FK 0개 | 모든 테이블 PK, 모든 관계 FK(복합 FK 포함) |
| 날짜·금액 타입 | VARCHAR(형식 5종 혼재), 가격 '12,000원' | DATE / TIMESTAMP / INT·BIGINT |
| 회원 이메일 | 중복·형식 오류 허용 | lower(email) UNIQUE + 형식 CHECK |
| 비밀번호 | 원문 저장 | bcrypt 해시만 허용(CHECK), 로그인 함수 fn_login |
| 등급 | VARCHAR 자유 입력(한글·소문자) | member_grade 기준표 FK(BRONZE/SILVER/GOLD/VIP + 기준금액) |
| 포인트 | VARCHAR 잔액만('3,978P', 음수) | point_balance ≥ 0 + point_history(적립·사용 내역, 트리거로 잔액 유지) |
| 탈퇴 | is_deleted Y/N/1/0/NULL | status ACTIVE/LOCKED/WITHDRAWN, 탈퇴는 로그인 불가·주문 보관 |
| 카테고리 | 중복 ID, 순환, 없는 부모 | (parent_id, parent_depth) 복합 FK + depth 1~3 → 순환·4단계 구조적 차단 |
| 판매자 | product.seller_name 문자열(공백 변형) | seller 테이블 + 공백 제거 이름 UNIQUE |
| 상품 | 판매가>정가, 재고 음수, 상태 6종 | CHECK(0<판매가≤정가, 재고≥0) + 재고 0 ⇔ 품절 트리거 |
| 쿠폰 | 할인유형 5종 표기, 150%·-10%, 시작>종료 | RATE/AMOUNT, 정률 1~100, 시작≤종료 CHECK |
| 쿠폰 발급 | member.coupon_list '1,2,3' (1NF 위반) | member_coupon 테이블, 주문의 member_coupon_id UNIQUE(1장=1주문) |
| 주문 | 회원 없는 주문, 총액≠상세합, 할인>총액 | member_id NOT NULL FK, 총액=상세합(지연 트리거), 할인≤총액, 결제금액 계산 컬럼 |
| 주문 상태 | 12가지 표기(3, 5, DONE…), 이력 없음 | 8개 상태 CHECK + 허용된 흐름만(트리거) + order_status_history |
| 주문상품 | 수량 0·음수, 소계 불일치, 같은 상품 여러 줄 | qty ≥ 1, subtotal 계산 컬럼, (order_id, product_id) UNIQUE |
| 결제 | 주문당 여러 건, 금액 0·음수, 카드번호 전체 | order_id UNIQUE, amount>0, 결제액=총액−할인·결제시각≥주문시각(트리거), card_last4 |
| 환불 | 없음(음수 결제로 혼재) | payment_refund 테이블(누적 환불 ≤ 결제액) |
| 배송 | 주문당 여러 건, 결제 없는 배송, 도착<출고 | order_id UNIQUE, 결제완료 주문만(트리거), 날짜 CHECK, courier FK |
| 운송장 | 같은 택배사 안 중복 | (courier_id, tracking_no) UNIQUE |
| 리뷰 | 구매 안 한 회원·평점 -1~10·중복 | order_detail_id UNIQUE FK(산 상품에 1번) + 배송완료 트리거 + 평점 1~5 |
| 장바구니 | PK 없음, 같은 상품 여러 줄, 수량 0 | PK(member_id, product_id) + qty ≥ 1 + fn_cart_add(수량 합산) |
| 중복 저장 | 주문자명·상품명·작성자명·카테고리명·배송주소 | 참조로 대체. 주문 시점 값(단가·수령인·배송지)만 주문에 보관 |

## 테이블 간 규칙(트리거)

| 트리거 | 규칙 |
|---|---|
| trg_product_status | 재고 0 → 자동 품절, 재고 생기면 판매중 |
| trg_point_apply | 포인트 내역 입력 시 잔액 계산·반영(음수 잔액 거부) |
| trg_orders_coupon_check | 쿠폰 사용기간·최소주문금액·할인 한도 |
| trg_order_status_flow / _log | 허용된 상태 흐름만, 변경 이력 자동 기록 |
| trg_order_total_o / _d (지연) | 주문 총액 = 주문상품 합계, 상품 1개 이상 |
| trg_payment_check | 결제 금액 = 총액 − 할인, 결제 시각 ≥ 주문 시각 |
| trg_refund_check | 완료 결제만 환불, 누적 환불 ≤ 결제액 |
| trg_delivery_check | 결제 완료 주문만 배송, 출고일 ≥ 결제일 |
| trg_review_check | 배송완료(구매확정)된 주문상품만 리뷰 |

기존과 나란히 비교: `erd_compare.html` (브라우저로 열기, 인터넷 연결 필요: Mermaid CDN)