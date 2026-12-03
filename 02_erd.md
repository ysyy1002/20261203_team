# 새 ERD (shop)

## 1. ERD

```mermaid
erDiagram
  seller ||--o{ product : "판매"
  category ||--o{ category : "상위 분류(최대 3단계)"
  category ||--o{ product : "분류(필수 1개)"
  member ||--o{ orders : "주문(회원만)"
  member ||--o{ cart : "담기"
  member ||--o{ point_ledger : "적립·사용"
  member ||--o{ member_coupon : "발급받음"
  member ||--o{ review : "작성"
  coupon ||--o{ member_coupon : "발급"
  member_coupon ||--o| orders : "1장은 1주문"
  orders ||--|{ order_detail : "1개 이상"
  orders ||--o{ order_status_history : "상태 이력"
  orders ||--o| payment : "주문당 1건"
  payment ||--o{ payment_refund : "부분/전체 환불"
  payment ||--o| delivery : "결제된 주문만"
  courier ||--o{ delivery : "정해진 택배사"
  product ||--o{ order_detail : "주문 시점 가격"
  product ||--o{ cart : "한 줄"
  order_detail ||--o| review : "주문상품당 1번"

  seller { int seller_id PK
    string seller_name UK }
  category { int category_id PK
    string name
    int parent_id FK
    int level }
  product { int product_id PK
    string product_name
    int category_id FK
    int seller_id FK
    int list_price
    int sale_price
    int stock
    string status }
  member { int member_id PK
    string email UK
    string password_hash
    string name
    string phone
    string grade
    int point_balance
    string status }
  grade_rule { string grade PK
    int min_amount }
  point_ledger { int ledger_id PK
    int member_id FK
    int delta
    int balance_after }
  coupon { int coupon_id PK
    string coupon_name
    string discount_type
    int discount_value
    int min_order_amount
    date valid_from
    date valid_to }
  member_coupon { int member_coupon_id PK
    int member_id FK
    int coupon_id FK }
  orders { int order_id PK
    int member_id FK
    datetime ordered_at
    string status
    int total_amount
    int discount_amount
    int member_coupon_id FK
    string ship_address }
  order_detail { int order_detail_id PK
    int order_id FK
    int product_id FK
    int unit_price
    int qty }
  order_status_history { int history_id PK
    int order_id FK
    string status
    datetime changed_at }
  payment { int payment_id PK
    int order_id FK
    string method
    int amount
    datetime paid_at
    string status
    string card_last4 }
  payment_refund { int refund_id PK
    int payment_id FK
    int amount
    datetime refunded_at }
  courier { int courier_id PK
    string name UK }
  delivery { int delivery_id PK
    int order_id FK
    int courier_id FK
    string tracking_no
    date shipped_at
    date delivered_at }
  review { int review_id PK
    int order_detail_id FK
    int member_id FK
    int product_id FK
    int rating
    boolean is_visible }
  cart { int member_id FK
    int product_id FK
    int qty
    date added_at }
```

PK = 기본키, FK = 다른 테이블을 가리키는 키, UK = 중복될 수 없는 값. cart는 (member_id, product_id) 두 컬럼이 합쳐서 기본키다.

## 2. 기존 ERD에서 바뀐 점

| 구분 | 기존 | 신규 |
|---|---|---|
| 테이블 수 | 10개 | 17개 (seller, courier, grade_rule, member_coupon, point_ledger, order_status_history, payment_refund 추가) |
| 기본키 | 3개 테이블만 있음 | 모든 테이블 |
| 테이블 간 관계 | 없음 (이름만 같은 컬럼) | 위 그림의 모든 선이 실제 참조 관계 |
| 쿠폰 | member.coupon_list에 "20,53,59" 문자열 | member_coupon 테이블로 분리 |
| 판매자·택배사 | 상품·배송에 문자열로 직접 입력 | seller, courier 테이블로 분리 |
| 카테고리 | category 문자열 + cat_id 중복 저장 | category_id 하나만 보관 |
| 금액 | total, subtotal, 결제금액을 각각 저장해 불일치 | 품목 단가·수량만 저장하고 총액·결제금액은 계산 |
| 이력 | 없음 | 상태 이력, 포인트 내역, 환불 기록 |
| 개인정보 | 평문 비밀번호, 카드번호 전체 | 암호화한 비밀번호, 카드 끝 4자리 |

## 3. 관계별 근거 (기획서 규칙 ↔ ERD)

| 기획서 규칙 | ERD에서 지키는 방법 |
|---|---|
| 이메일은 회원마다 하나 | member.email 중복 불가 |
| 카테고리 최대 3단계, 자기 자신을 부모로 둘 수 없음 | category.parent_id가 category를 가리키고 level 컬럼으로 단계 표시 |
| 상품은 반드시 하나의 카테고리 | product.category_id 필수 |
| 판매자는 별도 관리 | seller 테이블, product.seller_id로 연결 |
| 쿠폰은 회원별 발급, 1장은 1주문 | member_coupon이 발급 1장을 나타내고 orders가 최대 1건만 연결 |
| 장바구니는 회원만, 같은 상품은 한 줄 | cart 기본키가 (회원, 상품) |
| 주문은 회원만, 상품 1개 이상 | orders.member_id 필수, order_detail 1:N |
| 주문 시점 가격 유지 | order_detail.unit_price에 주문 당시 판매가 저장 |
| 상태 이력 | order_status_history |
| 주문당 결제 1건, 부분 환불은 별도 | payment는 주문과 1:1, payment_refund가 1:N |
| 결제된 주문만 배송 | delivery가 payment를 통해 주문과 연결 |
| 택배사는 정해진 목록 | courier 테이블 |
| 리뷰는 주문 상품 1개당 1번 | review가 order_detail과 1:1 |
