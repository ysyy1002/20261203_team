# ERD 검토와 새 ERD — 테크마켓

기존 DB(`techmarket` 스키마)의 구조 문제를 수치로 확인하고, 비즈니스 규칙을 DB가 직접 지키도록 새 스키마(`core`)를 설계했다.
DDL은 [sql/4_core_schema.sql](../sql/4_core_schema.sql)에 있다.

---

## 1. 기존 ERD — 관계가 "선언"되지 않은 10개 테이블

```mermaid
erDiagram
    category |o..o{ category : "parent_id (FK 없음)"
    category |o..o{ product  : "cat_id (FK 없음) + category 이름 중복 저장"
    member   |o..o{ orders   : "member_id (FK 없음) + 이름·전화 중복 저장"
    coupon   |o..o{ orders   : "coupon_id (FK 없음)"
    member   }o..o{ coupon   : "coupon_list '20,53' 문자열"
    orders   |o..o{ order_detail : "order_id (FK 없음)"
    product  |o..o{ order_detail : "product_id (FK 없음)"
    orders   |o..o{ payment  : "1:N (규칙은 1:1)"
    orders   |o..o{ delivery : "1:N (규칙은 1:1)"
    member   |o..o{ review   : "member_id"
    product  |o..o{ review   : "product_id (주문과 연결 없음)"
    member   |o..o{ cart     : "member_id (NULL 허용)"
    product  |o..o{ cart     : "product_id"

    member {
        serial member_id PK
        varchar email "UNIQUE 없음"
        varchar password "평문"
        bigint phone "앞자리 0 손실"
        varchar grade "8가지 표기"
        varchar point "'35,905' '1889P'"
        varchar coupon_list "콤마 문자열"
        varchar join_date "5가지 형식"
        char is_deleted "Y/N/1/0/NULL"
    }
    orders {
        int order_id "PK 없음, 중복 3건"
        int member_id
        varchar member_name "중복 저장"
        varchar order_date "4가지 형식"
        bigint total_price "상세 합계와 불일치"
        varchar status "12가지 표기"
    }
    payment {
        int pay_id "PK 없음, 중복 40건"
        int order_id
        bigint amount "음수·0 존재"
        varchar pay_status "완료/SUCCESS/Y..."
        varchar card_no "16자리 전체"
    }
    delivery {
        int delivery_id
        int order_id
        varchar courier "CJ / CJ대한통운"
        varchar address "주문 배송지와 중복"
        varchar status "도착일과 모순"
    }
```

점선(`..`)은 이름만 같을 뿐 DB가 지키지 않는 관계다. 실제로 깨진 건수는 아래와 같다.

| 관계 | 부모가 없는 자식 행 |
|---|---:|
| orders → member | 254 (NULL 36 + 없는 회원 218) |
| orders → coupon | 163 |
| order_detail → product | 590 |
| order_detail → orders | 8 |
| payment → orders | 122 |
| delivery → orders | 83 |
| review → member / product | 244 |
| cart → member / product | 67 |
| category → category(부모) | 1 (+ 순환 1쌍) |

---

## 2. 구조 검토 질문과 근거

| 질문 | 발견 | 근거 (원본 기준) | 새 설계 |
|---|---|---|---|
| 테이블 사이에 숨은 공통 엔티티가 있는가? | **판매자**가 상품 테이블의 문자열로만 존재. 같은 업체가 여러 이름으로 등록됨 | 7개 표기 → 5개 업체 (`테크샵`/`테크샵␠`, `디지털 몰`/`디지털몰`), 167개 상품 영향 | `seller` 테이블 + 정규화 키(`name_key`, 공백·(주) 제거) UNIQUE |
| | **발급 쿠폰**(회원별 1장)이 엔티티로 없음 | 쿠폰 사용 주문 789건 중 703건이 회원의 쿠폰목록에 없음 | `member_coupon` (1장 = 1행), `orders.member_coupon_id UNIQUE` |
| | **환불**이 결제 테이블에 음수/취소 행으로 섞여 있음 | 음수 결제 265건, 취소 결제 488건 | `payment_refund` 분리 |
| | **상태 이력**이 없음 (현재 상태만) | 주문 3,000건 모두 이력 0건 | `order_status_history` + 허용 흐름 표 `order_status_transition` |
| 문자열로만 있는 코드가 있는가? (→ 코드표) | 등급·주문상태·결제수단·결제상태·택배사·할인유형·상품상태가 모두 자유 문자열 | 등급 8가지 표기, 주문상태 12가지, 결제수단 10가지, 택배사 7가지 | `member_grade`, `order_status`, `payment_method`, `courier` 코드표 + FK. 값이 적은 것(상품상태·할인유형)은 CHECK |
| 한 칸에 여러 값이 있는가? (→ N:M) | `member.coupon_list = '20,53'` | 403명, 없는 쿠폰 번호 205개, 같은 번호 중복 28건 | `member_coupon` 으로 분해 |
| 같은 사실을 여러 곳에 저장하는가? | 주문의 회원 이름·전화, 리뷰 작성자명, 상품의 카테고리 이름, 배송지(주문·배송 양쪽), 배송상태(상태 컬럼·도착일), `subtotal` | 불일치 : 주문자명 219, 작성자명 138, 카테고리 64, 배송지 2,708, 배송상태 1,371, subtotal 889 | 한 곳에만 저장. 계산 가능한 값은 `GENERATED` 컬럼(`line_amount`, `pay_amount`)이나 뷰(`v_delivery`) |
| 같은 대상이 여러 표기로 적혀 있는가? (→ 정규화 키) | 판매자, 카테고리(`가전`×2, `노트북`/`노트북␠`, `디지털`/`디지털기기`) | 카테고리 31행 중 중복·순환 6행 | `seller.name_key` UNIQUE, `category UNIQUE NULLS NOT DISTINCT (parent_id, name)` |
| 타입이 맞는가? | 날짜·금액·포인트를 VARCHAR 로, 전화번호를 BIGINT 로 저장 | 날짜 형식 8가지, 전화번호 500건 앞자리 0 손실 | `date`/`timestamp`/`integer`, 전화는 `varchar` + 형식 CHECK |
| 식별자가 있는가? | 10개 중 7개 테이블에 PK 없음 | ID 중복 : 주문 3, 결제 40, 리뷰 17, 쿠폰 1, 카테고리 1 | 모든 테이블 PK |

---

## 3. 새 ERD (`core` 스키마)

```mermaid
erDiagram
    member_grade ||--o{ member : "등급"
    member ||--o{ point_history : "포인트 적립·사용"
    member ||--o{ member_coupon : "쿠폰 발급"
    coupon ||--o{ member_coupon : ""
    member ||--o{ cart_item : "장바구니"
    product ||--o{ cart_item : ""
    category |o--o{ category : "부모 (최대 3단계)"
    category ||--o{ product : "반드시 1개"
    seller ||--o{ product : "입점업체"
    member ||--o{ orders : "회원만 주문"
    member_coupon |o--o| orders : "1장 = 주문 1건"
    order_status ||--o{ orders : "현재 상태"
    orders ||--|{ order_item : "1개 이상"
    product ||--o{ order_item : "주문 시점 가격 스냅샷"
    orders ||--o{ order_status_history : "상태 이력"
    orders ||--o| payment : "결제 1건"
    payment_method ||--o{ payment : ""
    payment ||--o{ payment_refund : "부분 취소/환불"
    orders ||--o| delivery : "배송 1건"
    courier ||--o{ delivery : ""
    order_item ||--o| review : "주문상품 1개당 1번"

    member {
        bigint member_id PK
        varchar email UK "lower(email) UNIQUE"
        text password_hash "bcrypt만 (CHECK)"
        varchar phone "010-0000-0000 (CHECK)"
        varchar grade_code FK
        int point_balance "0 이상 (CHECK)"
        varchar status "ACTIVE / LOCKED / WITHDRAWN"
    }
    point_history {
        bigint point_history_id PK
        bigint member_id FK
        int change_amount "0 아님"
        int balance_after "0 이상"
        varchar reason
        bigint order_id FK
    }
    category {
        int category_id PK
        varchar category_name
        int parent_id FK "자기 자신 불가 (CHECK)"
        smallint depth "1~3 (트리거 계산)"
    }
    seller {
        int seller_id PK
        varchar seller_name UK
        varchar name_key UK "공백·(주) 제거"
        char business_no UK
    }
    product {
        int product_id PK
        int category_id FK "NOT NULL"
        int seller_id FK
        int list_price "0 초과"
        int sale_price "0 초과, 정가 이하"
        int stock "0 이상"
        varchar status "재고 0 이면 자동 품절"
    }
    coupon {
        int coupon_id PK
        varchar discount_type "RATE / AMOUNT"
        int discount_value "정률 1~100"
        int min_order_amount
        date valid_from "≤ valid_to"
        date valid_to
    }
    member_coupon {
        bigint member_coupon_id PK
        bigint member_id FK
        int coupon_id FK
        timestamp issued_at
    }
    cart_item {
        bigint member_id PK, FK
        int product_id PK, FK
        int qty "1 이상"
    }
    orders {
        bigint order_id PK
        bigint member_id FK "NOT NULL"
        bigint member_coupon_id FK, UK
        timestamp ordered_at
        varchar status FK
        bigint total_amount "= 상품 금액 합계 (트리거)"
        bigint discount_amount "≤ 총액"
        bigint pay_amount "GENERATED 총액-할인"
        varchar receiver_name "주문 때 받은 배송지"
        varchar ship_address
    }
    order_item {
        bigint order_item_id PK
        bigint order_id FK
        int product_id FK
        int unit_price "주문 시점 판매가"
        int qty "1 이상"
        bigint line_amount "GENERATED 단가x수량"
    }
    order_status_history {
        bigint history_id PK
        bigint order_id FK
        varchar from_status FK
        varchar to_status FK
        timestamp changed_at
        boolean is_estimated
    }
    payment {
        bigint payment_id PK
        bigint order_id FK, UK
        varchar method_code FK
        bigint amount "= pay_amount, 0 초과"
        timestamp paid_at "≥ 주문 시각"
        char card_last4 "끝 4자리만"
    }
    payment_refund {
        bigint refund_id PK
        bigint payment_id FK
        bigint amount "합계 ≤ 결제금액"
        timestamp refunded_at
    }
    delivery {
        bigint delivery_id PK
        bigint order_id FK, UK
        varchar courier_code FK
        varchar tracking_no "택배사 안에서 UNIQUE"
        date shipped_on "≥ 결제일"
        date delivered_on "≥ 출고일"
    }
    review {
        bigint review_id PK
        bigint order_item_id FK, UK
        bigint member_id FK
        int product_id FK
        smallint rating "1~5"
        boolean is_visible
    }
```

### 코드표

| 테이블 | 값 |
|---|---|
| `member_grade` | BRONZE 0원 / SILVER 100만 / GOLD 500만 / VIP 1,000만 (최근 1년 구매확정 금액 하한, 가정 A-1) |
| `order_status` | ORDERED 주문접수 → PAID 결제완료 → PREPARING 배송준비 → SHIPPING 배송중 → DELIVERED 배송완료 → CONFIRMED 구매확정, CANCELLED 취소, RETURNED 반품 |
| `order_status_transition` | 위 흐름 5개 + 취소(주문접수·결제완료·배송준비에서) 3개 + 반품(배송완료에서) 1개 |
| `payment_method` | CARD 카드 / BANK_TRANSFER 계좌이체 / KAKAOPAY·NAVERPAY·TOSSPAY (그룹 EASY = 간편결제) |
| `courier` | CJ대한통운, 한진, 롯데, 로젠, 우체국, 쿠팡로지스틱스 |

---

## 4. 비즈니스 규칙 → DB 장치 대응표

모든 규칙은 `tests/test_core_integrity.py` 에서 **위반 데이터를 넣어 보고 DB 가 거부하는지** 확인했다 (넣어 본 뒤 ROLLBACK).

| 규칙 | 장치 | 종류 |
|---|---|---|
| 이메일은 회원마다 하나 | `uq_member_email ON lower(email)` | UNIQUE 인덱스 |
| 비밀번호 원문 저장 금지 | `CHECK (password_hash ~ '^\$2[aby]\$')` + bcrypt(pgcrypto) | CHECK |
| 등급은 4가지 | `grade_code → member_grade` | FK |
| 포인트 0 이상 · 내역 추적 | `CHECK (point_balance >= 0)` + `point_history` 가 잔액 갱신 | CHECK + 트리거 |
| 탈퇴 회원 로그인 불가 · 기록 보관 | `status = 'WITHDRAWN'` 이면 `core.login()` 이 NULL. 주문·결제는 삭제하지 않음 | 함수 |
| 카테고리 최대 3단계, 자기·하위를 부모로 금지 | `CHECK (depth BETWEEN 1 AND 3)`, `CHECK (parent_id <> category_id)`, 재귀 조상 검사 | CHECK + 트리거 |
| 상품은 반드시 하나의 카테고리 | `category_id NOT NULL REFERENCES category` | FK |
| 정가·판매가 > 0, 판매가 ≤ 정가 | `CHECK (list_price > 0)`, `CHECK (sale_price <= list_price)` | CHECK |
| 재고 ≥ 0, 재고 0 이면 품절 | `CHECK (stock >= 0)`, `CHECK (NOT (stock = 0 AND status = 'ON_SALE'))` + 자동 전환 | CHECK + 트리거 |
| 판매자 중복 등록 금지 | `seller.name_key` UNIQUE | 생성 컬럼 + UNIQUE |
| 쿠폰 정률 1~100%, 기간 시작 ≤ 종료 | `coupon` CHECK 2개 | CHECK |
| 발급 쿠폰 1장 = 주문 1건 | `orders.member_coupon_id UNIQUE` + 본인 쿠폰인지 검사 | UNIQUE + 트리거 |
| 할인액 ≤ 주문금액 | `CHECK (discount_amount <= total_amount)` | CHECK |
| 장바구니 : 회원만, 같은 상품 한 줄, 수량 ≥ 1 | `member_id NOT NULL`, `PK (member_id, product_id)`, `CHECK (qty >= 1)` | PK + CHECK |
| 주문은 회원만, 상품 1개 이상 | `member_id NOT NULL`, 커밋 시점 상품 개수 검사 | FK + 지연 트리거 |
| 주문 시점 가격 기록 | `order_item.unit_price` 자동 스냅샷, 주문 후 변경 금지 | 트리거 |
| 주문총액 = 상품 합계, 결제금액 = 총액 − 할인 | 커밋 시점 합계 검사, `pay_amount GENERATED` | 지연 트리거 + 생성 컬럼 |
| 상태 흐름 · 이력 | `order_status_transition` 에 없는 변경 거부, 변경마다 이력 자동 기록 | 트리거 |
| 결제 1건, 금액 > 0, 시각 ≥ 주문 시각 | `payment.order_id UNIQUE`, `CHECK (amount > 0)`, 시각·금액 검사 | UNIQUE + CHECK + 트리거 |
| 부분 취소/환불은 별도 기록 | `payment_refund`, 환불 합계 ≤ 결제금액 | 테이블 + 트리거 |
| 결제수단 제한 | `method_code → payment_method` | FK |
| 카드번호 전체 저장 금지 | `card_last4 char(4)` + 숫자 4자리 CHECK | 타입 + CHECK |
| 결제 끝난 주문만 배송, 배송 1건 | 결제 존재 검사, `delivery.order_id UNIQUE` | 트리거 + UNIQUE |
| 택배사 목록, 운송장 택배사 내 유일 | `courier_code → courier`, `UNIQUE (courier_code, tracking_no)` | FK + UNIQUE |
| 출고일 ≥ 결제일, 도착일 ≥ 출고일 | 트리거, `CHECK (delivered_on >= shipped_on)` | 트리거 + CHECK |
| 리뷰 : 산 회원·배송완료·주문상품당 1번, 평점 1~5 | `order_item_id UNIQUE`, 주문 회원·상태·도착일 검사, `CHECK (rating BETWEEN 1 AND 5)` | UNIQUE + 트리거 + CHECK |
| 탈퇴 회원 리뷰 비노출 | `v_review_public` 뷰가 탈퇴 회원 리뷰 제외 | 뷰 |

### 이관 모드

과거 거래에는 쿠폰 기간 밖 사용처럼 "지금이라면 막았을" 기록이 있다. 이관하는 트랜잭션에서만 `SET LOCAL core.migrating = 'on'` 으로 **신규 거래용 검사**(새 주문은 주문접수로 시작, 쿠폰 기간·최소금액)를 건너뛴다. 금액·결제·배송·리뷰 자격 같은 **사실 검사는 이관 때도 그대로 적용**된다.

---

## 5. 계층 구조

```
techmarket (원본, 읽기 전용)          21,611행
   │ 2_3_clean_schema.sql : 타입 변환, 문제 코드·처리 방향 표시
   ▼
clean   원본 1:1 + clean.rejected        → 보류함 : clean.v_hold
   │ 4_normalize.sql : is_valid 행만, 고침 규칙 적용
   ▼
core    새 ERD (테이블 20개)               ← reports.sql (R1~R7)
```
