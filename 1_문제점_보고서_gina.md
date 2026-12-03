# 기존 DB 문제점 보고서 — 테크마켓 (techmarket 스키마)

> 이 문서는 `python make_report.py` 로 DB 에서 자동 생성했습니다. 건수는 2026-12-03 기준 실행 결과입니다.

## 1. 한눈에 보기

- 원본 테이블 10개, **21,611행**. PK 가 있는 테이블은 3개, **FK·CHECK·UNIQUE 는 0개**
- 비즈니스 규칙·설계 원칙 위반 **86종**, 위반 행 합계 27,707건 (한 행이 여러 문제에 걸릴 수 있음)
- 주문 3,000건 중 정산을 믿을 수 있어 새 스키마로 이관한 주문은 **370건(12.3%)**, 나머지는 보류
  - 보류 사유 1·2위(S1·O9) : **결제가 끝나지 않았는데 배송이 만들어졌거나 배송완료 상태인 주문** — 기획서의 "배송완료인데 결제가 없는 주문" 민원의 실체
  - 보류 사유 3위(O8H) : **주문상품 금액 합계와 실제 결제금액 불일치** — "정산 금액이 맞지 않는다" 민원의 실체

### 테이블별 처리 결과 (원본 행 → 처리 방향)

| 원본 테이블 | 원본 행 | 정상 | 고침 | 경고(유지) | 지움 | 보류 |
|---|---:|---:|---:|---:|---:|---:|
| category | 31 | 15 | 15 | 0 | 1 | 0 |
| member | 500 | 0 | 500 | 0 | 0 | 0 |
| product | 300 | 10 | 290 | 0 | 0 | 0 |
| coupon | 50 | 5 | 41 | 0 | 0 | 4 |
| orders | 3,000 | 19 | 277 | 74 | 0 | 2,630 |
| order_detail | 8,870 | 893 | 53 | 0 | 0 | 7,924 |
| payment | 3,220 | 127 | 108 | 0 | 1,263 | 1,722 |
| delivery | 2,790 | 0 | 220 | 0 | 0 | 2,570 |
| review | 1,500 | 40 | 17 | 0 | 501 | 942 |
| cart | 1,350 | 720 | 230 | 10 | 390 | 0 |

- **정상·고침·경고** 행이 새 스키마(core)로 이관됩니다. 지움·보류 행도 삭제하지 않고 `clean` 스키마에 사유와 함께 남아 있습니다.
- 원본(`techmarket`)은 한 글자도 바꾸지 않았습니다 (`tests/test_source_untouched.py` 로 해시 비교).

### 주문 보류 사유 TOP 12

| 코드 | 사유 | 해당 주문 | 이 사유 하나로만 보류 |
|---|---|---:|---:|
| S1 | 완료된 결제 없는 주문의 배송 | 1,830 | 0 |
| O9 | 결제완료 이후 상태인데 완료된 결제 없음 | 1,817 | 0 |
| O8H | 재계산한 결제금액 ≠ 실제 결제금액 (정산 불일치) | 504 | 25 |
| D3 | 존재하지 않는 상품 | 466 | 22 |
| D1 | 수량 0 이하 또는 999 | 417 | 62 |
| O2 | 회원 없는 주문 | 253 | 253 |
| O7a | 할인액 > 주문총액 | 163 | 4 |
| S6 | 도착일 < 출고일 | 151 | 12 |
| O6 | 존재하지 않는 쿠폰 사용 | 141 | 141 |
| S10 | 배송완료 이후 상태인데 도착 기록 없음 | 131 | 10 |
| S2 | 주문 1건에 배송 여러 건 | 106 | 13 |
| Y8 | 허용되지 않은 결제수단 (휴대폰) | 106 | 5 |

한 주문에 사유가 여러 개 겹칩니다. 결제가 없는 주문(S1·O9)은 다른 사유 없이도 모두 보류됩니다.

## 2. 처리 원칙 — 지움 / 고침 / 보류

| 처리 | 기준 | 예 |
|---|---|---|
| **고침** | 원래 의미를 확실하게 복원할 수 있음 | 날짜·코드 표기 통일, 전화번호 0 복원, 판매자 이름 통합, 같은 상품 줄 합치기 |
| **경고(유지)** | 이미 끝난 거래라 바꾸면 안 되지만 기록은 남김 | 쿠폰 사용기간 밖 사용, 발급 기록 없는 쿠폰 사용 |
| **지움** | 업무적으로 의미가 없거나 규칙상 존재할 수 없는 행 (돈·법적 기록이 아님) | 테스트 결제, 실패·대기 결제 시도, 산 적 없는 리뷰, 탈퇴 회원 장바구니 |
| **보류** | 돈·법적 기록인데 사실 확인이 필요함 → 삭제 금지 | 결제 없는 배송, 금액 불일치, 회원 없는 주문, 이중결제 의심 |

- 주문·결제 기록은 법정 보관 대상이라 **어떤 경우에도 지우지 않습니다.** 확인할 수 없으면 보류합니다.
- 주문이 보류되면 그 주문의 상세·결제·배송·리뷰도 함께 보류됩니다(코드 `XO`). 반쪽짜리 주문이 이관되는 것을 막기 위해서입니다.
- 보류함 조회 : `SELECT * FROM clean.v_hold;` — 담당 부서(PG 대사, 마케팅, CS)가 확인한 뒤 원본이나 판정 규칙을 고쳐 `refine.py` 를 다시 실행하면 재이관됩니다.

## 3. 가정 (기획서에 없어서 팀이 정한 해석)

| 번호 | 항목 | 내용 |
|---|---|---|
| A-1 | 등급 기준 금액 | 기획서에 기준 금액이 없어 BRONZE 0원 / SILVER 100만 / GOLD 500만 / VIP 1,000만 원 이상(최근 1년 구매확정 결제금액)으로 정함. `core.member_grade` 값만 바꾸면 R3 가 따라 바뀜 |
| A-2 | 날짜 해석 | `MM-DD-YYYY` 는 월-일 순서(둘째 자리가 30 인 값 존재). 2자리 연도 `YY.MM.DD` 는 26 보다 크면 1900년대 |
| A-3 | 주문상태 코드 | 숫자 3 = 배송준비, 5 = 배송완료 (정상 흐름 순서). `DONE` 은 '배송완료'가 따로 있으므로 그다음 단계인 '구매확정' |
| A-4 | 결제수단 | 무통장(입금) = 계좌이체의 한 형태. 휴대폰 결제는 허용 목록 밖 → 보류 |
| A-5 | 결제 상태 | 완료/SUCCESS/Y = 완료. 원결제가 있는 주문의 '취소' 결제행과 음수 결제는 환불 기록으로 봄 |
| A-6 | 테스트 데이터 | 9,900원·2026-01-01 00:00:00 이 똑같은 결제 40건 = 테스트 데이터 (pay_id 중복의 원인) |
| A-7 | 카테고리 충돌 | 상품의 카테고리 이름과 번호가 다르면: 이름이 실제 카테고리면 이름, 쓰레기값(PC·옷·책·전자·기타)이면 번호. 상품명 계열 다수결로 검증 시 300개 중 289개 일치 |
| A-8 | 기록 우선 | 결제·출고·도착 기록이 주문상태보다 앞서 있으면 상태 갱신 누락으로 보고 기록 기준으로 상태 보정 (O13). 반대로 상태가 기록보다 앞서면(결제 없는 배송완료 등) 보류 |
| A-9 | 상태 이력 시각 | 원본에 이력이 없어 기록 시각으로 재구성. 시각이 없는 단계는 추정하고 `is_estimated` 표시: 배송준비 = 결제 시각, 구매확정 = 도착일 + 7일, 환불 없는 취소 = 주문 시각 |
| A-10 | 기준일 | 미래 날짜 판단과 리포트(R3 최근 1년, R7 7일 경과)의 기준일은 2026-12-03 |

## 4. 문제 목록 (문제 / 근거 쿼리 / 건수 / 해결 방안)

건수는 원본 기준 탐지 결과입니다. 근거 쿼리는 문제 코드를 누르면 5장에서 볼 수 있습니다.

### 공통 (스키마 설계)

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [G1](#q-g1) | PK 없는 테이블 (중복 행을 막을 수 없음) | 설계: 모든 테이블은 식별자(PK)가 있어야 함 | 7 | 고침: 새 스키마에서 전 테이블 PK |
| [G2](#q-g2) | FK(외래키) 제약 0개 → 고아 데이터 발생 | 설계: 참조 무결성 | 0 | 고침: 새 스키마에서 FK 전부 선언 |
| [G3](#q-g3) | 날짜·금액·포인트를 VARCHAR 로 저장 (형식 혼재, 계산 불가) | 설계: 값에 맞는 타입(date/timestamp/int) | 12 | 고침: 형식 해석 후 타입 변환 |

### 회원 member

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [M1](#q-m1) | 이메일 중복 (29개 주소에 66명) | 이메일은 회원마다 하나뿐 | 66 | 고침+잠금: 먼저 가입한 1명만 이메일 유지, 나머지는 계정 잠금(본인확인 후 재등록) |
| [M2](#q-m2) | 이메일 형식 오류 (@ 없음) | 이메일로 로그인 | 6 | 잠금: 이메일 비우고 계정 잠금, 원본은 보류함에 보관 |
| [M3](#q-m3) | 비밀번호 원문(평문) 저장 | 비밀번호는 원문으로 저장하지 않는다 | 500 | 고침: bcrypt 해시로 변환 + 전원 비밀번호 재설정 안내 |
| [M4](#q-m4) | 등급 표기 혼재 (일반/실버/골드/Gold/vip/빈값/NULL) | 등급은 BRONZE/SILVER/GOLD/VIP 네 가지 | 318 | 고침: 표준 코드로 매핑, 빈값은 BRONZE → R3 에서 규칙대로 재산정 |
| [M5a](#q-m5a) | 포인트가 문자열 (쉼표, P 접미사) | 포인트는 정수 | 184 | 고침: 숫자만 추출 |
| [M5b](#q-m5b) | 포인트 음수 (-500) | 포인트는 0 이상 | 107 | 고침: 0 으로 보정 (보정 대상은 clean.member 의 M5b 로 추적) |
| [M5c](#q-m5c) | 포인트 적립·사용 내역 테이블 없음 (잔액만 존재) | 적립·사용 내역을 추적할 수 있어야 함 | 500 | 고침: point_history 신설, 이관 잔액을 기초잔액으로 기록 |
| [M6a](#q-m6a) | 보유 쿠폰을 "20,53" 처럼 콤마 문자열로 저장 (1정규형 위반) | 회원별로 쿠폰을 발급 (발급 단위 관리) | 403 | 고침: member_coupon 테이블로 분해 |
| [M6b](#q-m6b) | 보유 쿠폰 목록에 존재하지 않는 쿠폰 번호 | 참조 무결성 | 205 | 지움: 발급 내역에서 제외 |
| [M7](#q-m7) | 탈퇴여부 표기 혼재 (Y/N/1/0/NULL) | 탈퇴 회원 로그인 차단을 판단할 수 없음 | 173 | 고침: status(ACTIVE/LOCKED/WITHDRAWN) 로 통일 |
| [M8](#q-m8) | 생년월일 해석 불가 (미입력, 0000-00-00) | 설계: 날짜 타입 | 4 | 고침: NULL 처리 |
| [M9](#q-m9) | 전화번호를 BIGINT 로 저장 → 맨 앞 0 손실 (1043308443) | 설계: 전화번호는 문자열 | 500 | 고침: 0 복원 후 010-0000-0000 형식 |

### 카테고리 category

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [C1](#q-c1) | cat_id 중복 (PK 없음): 3 | 식별자 유일 | 2 | 고침: 중복 ID 행을 원래 카테고리로 병합 |
| [C2](#q-c2) | 순환 참조 (서로를 부모로 지정: 3↔29) | 자기 자신/하위 카테고리를 부모로 둘 수 없음 | 2 | 고침: 29("노트북 ")를 3(노트북)에 병합, 3 의 부모는 디지털(2) |
| [C3](#q-c3) | 존재하지 않는 부모를 가리킴 | 참조 무결성 | 1 | 고침: 부모 없음(대분류)으로 변경 |
| [C4](#q-c4) | 같은 이름의 카테고리 중복 (가전, 노트북, 디지털/디지털기기) | 중복 없는 분류 체계 | 5 | 고침: 하나로 병합, 상품의 cat_id 재지정 |
| [C5](#q-c5) | 사용여부 표기 혼재 (1/Y/y/N) | 설계: boolean | 14 | 고침: true/false |

### 상품 product

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [P1](#q-p1) | 정가가 문자열 ("1,290,000원") | 설계: 금액은 정수 | 160 | 고침: 숫자만 추출 |
| [P2](#q-p2) | 판매가 > 정가 | 판매가는 정가를 넘을 수 없음 | 32 | 고침: 판매가를 정가로 낮춤(고객에게 불리하지 않게) + MD 검토 목록 |
| [P3](#q-p3) | 판매가 0 이하 | 판매가는 0원보다 큼 | 5 | 고침: 판매가=정가, 상태=판매중지 (MD 가 가격 확정 후 재개) |
| [P4](#q-p4) | 재고 음수 | 재고는 음수가 될 수 없음 | 40 | 고침: 0 으로 보정(=품절), 재고 실사 목록 |
| [P5a](#q-p5a) | 상태 표기 혼재/의미불명 (SALE, soldout, 중지, 1) | 상품 상태: 판매중/품절/판매중지 | 155 | 고침: 표준 코드, "1" 은 재고로 판정 |
| [P5b](#q-p5b) | 재고가 있는데 품절 상태 | 재고가 0 이면 품절 (재고 기준 자동 상태) | 97 | 고침: 재고 기준으로 상태 재계산 |
| [P6a](#q-p6a) | 카테고리를 이름(category)과 번호(cat_id)로 이중 저장, 서로 다름 | 상품은 하나의 카테고리에 속함 (중복 저장 금지) | 64 | 고침: 이름이 실제 카테고리면 이름, 쓰레기값(PC·옷·책·전자·기타)이면 번호 기준 → 이름 컬럼 삭제 |
| [P6b](#q-p6b) | 존재하지 않는 cat_id | 상품은 반드시 하나의 카테고리에 속함 | 4 | 고침: category 이름으로 재매칭 (실패 시 보류) |
| [P7](#q-p7) | 같은 업체가 여러 이름으로 등록 (7개 표기 → 5개 업체) | 같은 업체가 여러 이름으로 등록되면 안 됨 | 167 | 고침: seller 테이블로 분리, 정규화 키(공백·(주) 제거) UNIQUE |

### 쿠폰 coupon

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [CP1](#q-cp1) | coupon_id 중복 (24 가 2개, 25 는 없음) | 식별자 유일 | 2 | 고침: "쿠폰 25" 이름을 근거로 id 25 로 교정 |
| [CP2](#q-cp2) | 할인유형 표기 혼재 (%, RATE, rate, AMT, 원) | 정률 또는 정액 | 40 | 고침: RATE/AMOUNT |
| [CP3](#q-cp3) | 정률 할인율 범위 밖 (150%, 120%, -10%) | 정률은 1~100% | 4 | 보류: 쿠폰과 이 쿠폰을 쓴 주문 보류 (마케팅팀 확인) |
| [CP4](#q-cp4) | 시작일 > 종료일 | 시작일 ≤ 종료일 | 7 | 고침: 입력 순서 뒤바뀜으로 보고 교환 |
| [CP5](#q-cp5) | 최소주문금액 NULL | 조건 없음은 0 으로 명시 | 7 | 고침: 0 |

### 주문 orders

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [O1](#q-o1) | order_id 중복 (서로 다른 주문이 같은 번호) | 식별자 유일 | 6 | 보류: 어느 주문이 진짜인지 확인 필요 |
| [O2](#q-o2) | 회원 없는 주문 (member_id NULL 또는 존재하지 않는 회원) | 주문은 회원만 할 수 있음 | 254 | 보류: 회원 원장 복구 필요 (주문·결제는 법정 보관 대상이라 삭제 불가) |
| [O3](#q-o3) | 회원 이름·전화를 주문에 중복 저장, 회원 정보와 불일치 | 설계: 중복 저장 금지(정규화) | 219 | 고침: 주문자 정보는 회원 테이블 참조, 수령인 정보만 주문에 저장 |
| [O4](#q-o4) | 주문일시 형식 4종 혼재 (시각 없는 날짜 포함) | 설계: timestamp | 2,260 | 고침: timestamp 변환 (날짜만 있으면 00:00) |
| [O5](#q-o5) | 주문상태 표기 혼재 (8개 상태를 12가지로: 3, 5, DONE, PAID…) + 상태 이력 없음 | 정해진 상태 흐름, 상태 이력이 남아야 함 | 1,502 | 고침: 표준 코드 + order_status_history 생성 |
| [O6](#q-o6) | 존재하지 않는 쿠폰 사용 | 참조 무결성 | 163 | 보류: 할인 근거 불명 (마케팅팀 확인) |
| [O7a](#q-o7a) | 할인액 > 주문총액 | 할인액은 주문금액을 넘을 수 없음 | 206 | 보류 |
| [O7b](#q-o7b) | 쿠폰 없이 할인액 존재 / 할인액 음수 | 할인은 쿠폰으로만 | 88 | 보류 |
| [O8](#q-o8) | 주문총액 ≠ 주문상품 금액 합계 | 주문 총액 = 주문 상품 금액 합계 | 1,078 | 고침: 단가×수량으로 재계산 → 결제금액과 안 맞으면 보류 |
| [O9](#q-o9) | 결제완료 이후 상태(결제완료~구매확정, 반품)인데 완료된 결제가 없음 | "배송완료인데 결제가 없는 주문" 민원 / 결제가 끝난 주문만 배송 | 1,376 | 보류: PG(결제대행사) 대사 후 재이관 |
| [O10a](#q-o10a) | 쿠폰 사용기간 밖에서 사용 | 쿠폰 사용 기간 | 620 | 경고: 이미 확정된 거래라 금액은 유지, 이관 로그에 기록 |
| [O10b](#q-o10b) | 발급받지 않은 쿠폰 사용 (회원 쿠폰목록에 없음) | 회원별로 발급한 쿠폰만 사용 | 703 | 고침: 사용 이력으로 발급 내역 복원 + 경고 |
| [O10c](#q-o10c) | 최소 주문금액 미달인데 쿠폰 적용 | 최소 주문금액 조건 | 29 | 경고 |

### 주문상품 order_detail

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [D1](#q-d1) | 수량 0 이하 또는 999 (입력 오류) | 주문 1건에 상품 1개 이상 / 수량은 양수 | 544 | 보류: 해당 주문 전체 (금액 확정 불가) |
| [D2](#q-d2) | subtotal ≠ price × qty | 주문상품 금액 = 주문시점 판매가 × 수량 | 889 | 고침: subtotal 컬럼 삭제, 단가×수량 자동계산(GENERATED) |
| [D3](#q-d3) | 존재하지 않는 상품 (product_id 301~400, "알수없는상품") | 참조 무결성 | 590 | 보류: 해당 주문 (상품 원장 복구 필요) |
| [D4](#q-d4) | 존재하지 않는 주문의 상세 | 참조 무결성 | 8 | 보류 |
| [D5](#q-d5) | 한 주문에 같은 상품이 여러 줄 | 주문 상품 1개당 리뷰 1번 → 상품당 한 줄이어야 함 | 52 | 고침: 단가 같으면 수량 합침 |

### 결제 payment

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [Y1](#q-y1) | 테스트성 데이터 (9,900원 · 2026-01-01 00:00 · pay_id 중복 원인) | 운영 DB 에 테스트 데이터 금지 | 40 | 지움 |
| [Y2](#q-y2) | pay_id 중복 | 식별자 유일 | 80 | 고침: 테스트 데이터 삭제로 해소, 새 PK 발급 |
| [Y3a](#q-y3a) | 실패·대기 결제 시도가 결제 테이블에 섞임 | 주문 1건에 결제 1건 | 1,013 | 지움: 돈이 오가지 않은 시도 (원본 스키마에 보관) |
| [Y3b](#q-y3b) | 한 주문에 "완료" 결제가 2건 이상 (이중결제 의심) — 주문 수 | 주문 1건에 결제 1건 | 91 | 보류: 이중 청구 여부 확인 후 환불 처리 |
| [Y4a](#q-y4a) | 결제금액 음수 (환불을 음수 결제로 기록) | 결제 금액은 0보다 큼 / 환불은 별도 기록 | 265 | 고침: 원결제가 있으면 환불 테이블로, 없으면 보류 |
| [Y4b](#q-y4b) | 결제금액 0원 | 결제 금액은 0보다 큼 | 60 | 완료건은 보류, 실패·대기·취소건은 지움 |
| [Y5](#q-y5) | 결제 시각 < 주문 시각 | 결제 시각은 주문 시각보다 이를 수 없음 | 222 | 보류 |
| [Y6](#q-y6) | 완료 결제금액 ≠ 주문총액 − 할인액 (2배 청구, 0원 등) | 결제 금액 = 주문 총액 − 할인액 ("정산 금액이 맞지 않음" 민원) | 165 | 보류: PG 대사 |
| [Y7a](#q-y7a) | 카드번호 16자리 전체 저장 | 카드번호 전체를 저장하지 않음 | 1,176 | 고침: 끝 4자리만 남김 |
| [Y7b](#q-y7b) | 카드 결제가 아닌데 카드번호 존재 | 데이터 정합성 | 293 | 지움: 해당 값만 삭제 |
| [Y8](#q-y8) | 허용되지 않은 결제수단 (휴대폰) + 표기 혼재 (카드/CARD/card, kakaopay…) | 결제수단: 카드/계좌이체/간편결제(카카오·네이버·토스) | 322 | 휴대폰 완료건 보류, 표기는 고침 (무통장 → 계좌이체) |
| [Y9](#q-y9) | 존재하지 않는 주문의 결제 | 참조 무결성 | 122 | 보류: 돈은 받았는데 주문이 없음 |

### 배송 delivery

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [S1](#q-s1) | 완료된 결제가 없는 주문에 배송 생성 | 결제가 끝난 주문만 배송이 생긴다 | 1,534 | 보류 (주문과 함께) |
| [S2](#q-s2) | 주문 1건에 배송 여러 건 — 주문 수 | 주문 1건에 배송 1건 | 121 | 보류 |
| [S3](#q-s3) | 같은 택배사 안에서 운송장 번호 중복 — 번호 수 | 운송장 번호는 택배사 안에서 중복 불가 | 27 | 보류 |
| [S4](#q-s4) | 택배사 표기 혼재 (CJ / CJ대한통운) | 택배사는 정해진 목록에서 선택 | 389 | 고침: courier 코드 테이블 |
| [S5](#q-s5) | 출고일 < 결제일 | 출고일 ≥ 결제일 | 168 | 보류 |
| [S6](#q-s6) | 도착일 < 출고일 | 도착일 ≥ 출고일 | 186 | 보류 |
| [S7](#q-s7) | 배송상태 ↔ 도착일 모순 (완료인데 도착일 없음 / 미완료인데 도착일 있음) | 설계: 같은 사실을 두 곳에 저장하지 않음 | 1,371 | 고침: 상태 컬럼 삭제, 출고일·도착일로 판정 |
| [S8](#q-s8) | 존재하지 않는 주문의 배송 | 참조 무결성 | 83 | 보류 |
| [S9](#q-s9) | 배송지가 주문 배송지와 다름 (같은 정보 이중 저장) | 배송지는 주문할 때 받는다 | 2,708 | 고침: 주문의 배송지로 단일화 |

### 리뷰 review

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [R1](#q-r1) | 평점 범위 밖 (-1, 0, 6~10) | 평점은 1~5 정수 | 232 | 보류 (10점 척도인지 확인 필요) |
| [R2](#q-r2) | 구매 이력 없는 회원의 리뷰 | 실제로 산 회원만 리뷰 | 374 | 지움 (규칙상 존재할 수 없는 리뷰) |
| [R3](#q-r3) | 샀지만 배송완료 전인 주문의 리뷰 | 배송완료된 회원만 리뷰 | 699 | 보류 |
| [R4](#q-r4) | 탈퇴 회원의 리뷰가 노출됨 | "탈퇴 회원의 리뷰" 민원 | 367 | 고침: 이관하되 공개 뷰에서 숨김 |
| [R5](#q-r5) | 같은 회원이 같은 상품에 리뷰 여러 개 — 회원·상품 쌍 | 주문 상품 1개당 1번 | 82 | 고침: 주문상품마다 1개씩 연결, 남는 리뷰는 지움 |
| [R6](#q-r6) | review_id 중복 | 식별자 유일 | 34 | 고침: 새 PK 발급 |
| [R7](#q-r7) | 존재하지 않는 회원 또는 상품의 리뷰 | 참조 무결성 | 244 | 지움 |
| [R8](#q-r8) | 작성일이 미래 (기준일 2026-12-03 이후) | 데이터 정합성 | 10 | 보류 |
| [R9](#q-r9) | 작성자명을 리뷰에 중복 저장, 회원 이름과 불일치 | 설계: 중복 저장 금지 | 138 | 고침: 컬럼 삭제 (회원 테이블 참조) |

### 장바구니 cart

| 코드 | 문제 | 어긴 규칙 | 건수 | 해결 방안 |
|---|---|---|---:|---|
| [K1](#q-k1) | 같은 회원·상품이 여러 줄 (PK 없음) | 같은 상품은 한 줄로 합치고 수량만 변경 | 308 | 고침: 수량 합치고 담은 날짜는 가장 이른 날 |
| [K2](#q-k2) | 수량 0 이하 | 수량은 1 이상 | 34 | 지움 |
| [K3](#q-k3) | 비회원(member_id NULL)·없는 회원·없는 상품 | 회원만 장바구니 사용 / 참조 무결성 | 67 | 지움 |
| [K4](#q-k4) | 탈퇴 회원의 장바구니 | 탈퇴 회원은 로그인 불가 → 장바구니 무의미 | 302 | 지움 |

## 5. 근거 쿼리

`sql/problems.sql` 에서 그대로 가져왔습니다. `clean.parse_ts` 같은 함수는 `sql/2_3_clean_schema.sql` 에 있습니다.

<a id="q-g1"></a>
**G1** PK 없는 테이블 (중복 행을 막을 수 없음)

```sql
SELECT 'G1', '전체', 'PK 없는 테이블 (중복 행을 막을 수 없음)',
       '설계: 모든 테이블은 식별자(PK)가 있어야 함',
       count(*), '고침: 새 스키마에서 전 테이블 PK'
FROM information_schema.tables t
WHERE t.table_schema = 'techmarket'
  AND NOT EXISTS (SELECT 1 FROM information_schema.table_constraints c
                  WHERE c.table_schema = t.table_schema AND c.table_name = t.table_name
                    AND c.constraint_type = 'PRIMARY KEY')
```

<a id="q-g2"></a>
**G2** FK(외래키) 제약 0개 → 고아 데이터 발생

```sql
SELECT 'G2', '전체', 'FK(외래키) 제약 0개 → 고아 데이터 발생',
       '설계: 참조 무결성',
       count(*), '고침: 새 스키마에서 FK 전부 선언'
FROM information_schema.table_constraints
WHERE table_schema = 'techmarket' AND constraint_type = 'FOREIGN KEY'
```

<a id="q-g3"></a>
**G3** 날짜·금액·포인트를 VARCHAR 로 저장 (형식 혼재, 계산 불가)

```sql
SELECT 'G3', '전체', '날짜·금액·포인트를 VARCHAR 로 저장 (형식 혼재, 계산 불가)',
       '설계: 값에 맞는 타입(date/timestamp/int)',
       count(*), '고침: 형식 해석 후 타입 변환'
FROM information_schema.columns
WHERE table_schema = 'techmarket'
  AND data_type = 'character varying'
  AND (column_name ~ '(date|price|point)$')
```

<a id="q-m1"></a>
**M1** 이메일 중복 (29개 주소에 66명)

```sql
SELECT 'M1', 'member', format('이메일 중복 (%s개 주소에 %s명)', count(DISTINCT e), count(*)),
       '이메일은 회원마다 하나뿐',
       count(*), '고침+잠금: 먼저 가입한 1명만 이메일 유지, 나머지는 계정 잠금(본인확인 후 재등록)'
FROM (SELECT lower(email) e FROM member) m
WHERE e IN (SELECT lower(email) FROM member GROUP BY 1 HAVING count(*) > 1)
```

<a id="q-m2"></a>
**M2** 이메일 형식 오류 (@ 없음)

```sql
SELECT 'M2', 'member', '이메일 형식 오류 (@ 없음)',
       '이메일로 로그인',
       count(*), '잠금: 이메일 비우고 계정 잠금, 원본은 보류함에 보관'
FROM member WHERE email !~ '^[^@\s]+@[^@\s]+\.[a-z]+$'
```

<a id="q-m3"></a>
**M3** 비밀번호 원문(평문) 저장

```sql
SELECT 'M3', 'member', '비밀번호 원문(평문) 저장',
       '비밀번호는 원문으로 저장하지 않는다',
       count(*), '고침: bcrypt 해시로 변환 + 전원 비밀번호 재설정 안내'
FROM member WHERE password IS NOT NULL
```

<a id="q-m4"></a>
**M4** 등급 표기 혼재 (일반/실버/골드/Gold/vip/빈값/NULL)

```sql
SELECT 'M4', 'member', '등급 표기 혼재 (일반/실버/골드/Gold/vip/빈값/NULL)',
       '등급은 BRONZE/SILVER/GOLD/VIP 네 가지',
       count(*), '고침: 표준 코드로 매핑, 빈값은 BRONZE → R3 에서 규칙대로 재산정'
FROM member WHERE grade IS NULL OR grade NOT IN ('BRONZE','SILVER','GOLD','VIP')
```

<a id="q-m5a"></a>
**M5a** 포인트가 문자열 (쉼표, P 접미사)

```sql
SELECT 'M5a', 'member', '포인트가 문자열 (쉼표, P 접미사)',
       '포인트는 정수',
       count(*), '고침: 숫자만 추출'
FROM member WHERE point ~ '[^0-9-]'
```

<a id="q-m5b"></a>
**M5b** 포인트 음수 (-500)

```sql
SELECT 'M5b', 'member', '포인트 음수 (-500)',
       '포인트는 0 이상',
       count(*), '고침: 0 으로 보정 (보정 대상은 clean.member 의 M5b 로 추적)'
FROM member WHERE clean.parse_int(point) < 0
```

<a id="q-m5c"></a>
**M5c** 포인트 적립·사용 내역 테이블 없음 (잔액만 존재)

```sql
SELECT 'M5c', 'member', '포인트 적립·사용 내역 테이블 없음 (잔액만 존재)',
       '적립·사용 내역을 추적할 수 있어야 함',
       count(*), '고침: point_history 신설, 이관 잔액을 기초잔액으로 기록'
FROM member
```

<a id="q-m6a"></a>
**M6a** 보유 쿠폰을 "20,53" 처럼 콤마 문자열로 저장 (1정규형 위반)

```sql
SELECT 'M6a', 'member', '보유 쿠폰을 "20,53" 처럼 콤마 문자열로 저장 (1정규형 위반)',
       '회원별로 쿠폰을 발급 (발급 단위 관리)',
       count(*), '고침: member_coupon 테이블로 분해'
FROM member WHERE coupon_list IS NOT NULL
```

<a id="q-m6b"></a>
**M6b** 보유 쿠폰 목록에 존재하지 않는 쿠폰 번호

```sql
SELECT 'M6b', 'member', '보유 쿠폰 목록에 존재하지 않는 쿠폰 번호',
       '참조 무결성',
       count(*), '지움: 발급 내역에서 제외'
FROM member, unnest(string_to_array(coupon_list, ',')) cid   -- unnest : 배열을 여러 행으로 펼침
WHERE cid::int NOT IN (SELECT coupon_id FROM coupon)
```

<a id="q-m7"></a>
**M7** 탈퇴여부 표기 혼재 (Y/N/1/0/NULL)

```sql
SELECT 'M7', 'member', '탈퇴여부 표기 혼재 (Y/N/1/0/NULL)',
       '탈퇴 회원 로그인 차단을 판단할 수 없음',
       count(*), '고침: status(ACTIVE/LOCKED/WITHDRAWN) 로 통일'
FROM member WHERE is_deleted IS NULL OR is_deleted NOT IN ('Y','N')
```

<a id="q-m8"></a>
**M8** 생년월일 해석 불가 (미입력, 0000-00-00)

```sql
SELECT 'M8', 'member', '생년월일 해석 불가 (미입력, 0000-00-00)',
       '설계: 날짜 타입',
       count(*), '고침: NULL 처리'
FROM member WHERE clean.parse_date(birth) IS NULL
```

<a id="q-m9"></a>
**M9** 전화번호를 BIGINT 로 저장 → 맨 앞 0 손실 (1043308443)

```sql
SELECT 'M9', 'member', '전화번호를 BIGINT 로 저장 → 맨 앞 0 손실 (1043308443)',
       '설계: 전화번호는 문자열',
       count(*), '고침: 0 복원 후 010-0000-0000 형식'
FROM member WHERE phone::text !~ '^0'
```

<a id="q-c1"></a>
**C1** cat_id 중복 (PK 없음): 3

```sql
SELECT 'C1', 'category', 'cat_id 중복 (PK 없음): ' || string_agg(DISTINCT cat_id::text, ','),
       '식별자 유일',
       count(*), '고침: 중복 ID 행을 원래 카테고리로 병합'
FROM category WHERE cat_id IN (SELECT cat_id FROM category GROUP BY 1 HAVING count(*) > 1)
```

<a id="q-c2"></a>
**C2** 순환 참조 (서로를 부모로 지정: 3↔29)

```sql
SELECT 'C2', 'category', '순환 참조 (서로를 부모로 지정: 3↔29)',
       '자기 자신/하위 카테고리를 부모로 둘 수 없음',
       count(*), '고침: 29("노트북 ")를 3(노트북)에 병합, 3 의 부모는 디지털(2)'
FROM category a JOIN category b ON a.parent_id = b.cat_id AND b.parent_id = a.cat_id
```

<a id="q-c3"></a>
**C3** 존재하지 않는 부모를 가리킴

```sql
SELECT 'C3', 'category', '존재하지 않는 부모를 가리킴',
       '참조 무결성',
       count(*), '고침: 부모 없음(대분류)으로 변경'
FROM category c WHERE parent_id IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM category p WHERE p.cat_id = c.parent_id)
```

<a id="q-c4"></a>
**C4** 같은 이름의 카테고리 중복 (가전, 노트북, 디지털/디지털기기)

```sql
SELECT 'C4', 'category', '같은 이름의 카테고리 중복 (가전, 노트북, 디지털/디지털기기)',
       '중복 없는 분류 체계',
       count(*), '고침: 하나로 병합, 상품의 cat_id 재지정'
FROM category c
WHERE EXISTS (SELECT 1 FROM category d
              WHERE d.ctid <> c.ctid
                AND (btrim(d.cat_name) = btrim(c.cat_name) OR d.cat_name || '기기' = c.cat_name))
```

<a id="q-c5"></a>
**C5** 사용여부 표기 혼재 (1/Y/y/N)

```sql
SELECT 'C5', 'category', '사용여부 표기 혼재 (1/Y/y/N)',
       '설계: boolean',
       count(*), '고침: true/false'
FROM category WHERE use_yn NOT IN ('Y','N')
```

<a id="q-p1"></a>
**P1** 정가가 문자열 ("1,290,000원")

```sql
SELECT 'P1', 'product', '정가가 문자열 ("1,290,000원")',
       '설계: 금액은 정수',
       count(*), '고침: 숫자만 추출'
FROM product WHERE price !~ '^\d+$'
```

<a id="q-p2"></a>
**P2** 판매가 > 정가

```sql
SELECT 'P2', 'product', '판매가 > 정가',
       '판매가는 정가를 넘을 수 없음',
       count(*), '고침: 판매가를 정가로 낮춤(고객에게 불리하지 않게) + MD 검토 목록'
FROM product WHERE sale_price > clean.parse_int(price)
```

<a id="q-p3"></a>
**P3** 판매가 0 이하

```sql
SELECT 'P3', 'product', '판매가 0 이하',
       '판매가는 0원보다 큼',
       count(*), '고침: 판매가=정가, 상태=판매중지 (MD 가 가격 확정 후 재개)'
FROM product WHERE sale_price <= 0
```

<a id="q-p4"></a>
**P4** 재고 음수

```sql
SELECT 'P4', 'product', '재고 음수',
       '재고는 음수가 될 수 없음',
       count(*), '고침: 0 으로 보정(=품절), 재고 실사 목록'
FROM product WHERE stock < 0
```

<a id="q-p5a"></a>
**P5a** 상태 표기 혼재/의미불명 (SALE, soldout, 중지, 1)

```sql
SELECT 'P5a', 'product', '상태 표기 혼재/의미불명 (SALE, soldout, 중지, 1)',
       '상품 상태: 판매중/품절/판매중지',
       count(*), '고침: 표준 코드, "1" 은 재고로 판정'
FROM product WHERE status NOT IN ('판매중','품절','판매중지')
```

<a id="q-p5b"></a>
**P5b** 재고가 있는데 품절 상태

```sql
SELECT 'P5b', 'product', '재고가 있는데 품절 상태',
       '재고가 0 이면 품절 (재고 기준 자동 상태)',
       count(*), '고침: 재고 기준으로 상태 재계산'
FROM product WHERE stock > 0 AND clean.map_product_status(status) = 'SOLD_OUT'
```

<a id="q-p6a"></a>
**P6a** 카테고리를 이름(category)과 번호(cat_id)로 이중 저장, 서로 다름

```sql
SELECT 'P6a', 'product', '카테고리를 이름(category)과 번호(cat_id)로 이중 저장, 서로 다름',
       '상품은 하나의 카테고리에 속함 (중복 저장 금지)',
       count(*), '고침: 이름이 실제 카테고리면 이름, 쓰레기값(PC·옷·책·전자·기타)이면 번호 기준 → 이름 컬럼 삭제'
FROM product p
JOIN (SELECT DISTINCT ON (cat_id) cat_id, cat_name FROM category ORDER BY cat_id) c USING (cat_id)
WHERE btrim(c.cat_name) <> p.category
```

<a id="q-p6b"></a>
**P6b** 존재하지 않는 cat_id

```sql
SELECT 'P6b', 'product', '존재하지 않는 cat_id',
       '상품은 반드시 하나의 카테고리에 속함',
       count(*), '고침: category 이름으로 재매칭 (실패 시 보류)'
FROM product p WHERE NOT EXISTS (SELECT 1 FROM category c WHERE c.cat_id = p.cat_id)
```

<a id="q-p7"></a>
**P7** 같은 업체가 여러 이름으로 등록 (7개 표기 → 5개 업체)

```sql
SELECT 'P7', 'product', format('같은 업체가 여러 이름으로 등록 (%s개 표기 → %s개 업체)',
                               count(DISTINCT seller_name), count(DISTINCT clean.seller_key(seller_name))),
       '같은 업체가 여러 이름으로 등록되면 안 됨',
       count(*) FILTER (WHERE clean.seller_key(seller_name) IN
                          (SELECT clean.seller_key(seller_name) FROM product
                           GROUP BY 1 HAVING count(DISTINCT seller_name) > 1)),
       '고침: seller 테이블로 분리, 정규화 키(공백·(주) 제거) UNIQUE'
FROM product
```

<a id="q-cp1"></a>
**CP1** coupon_id 중복 (24 가 2개, 25 는 없음)

```sql
SELECT 'CP1', 'coupon', 'coupon_id 중복 (24 가 2개, 25 는 없음)',
       '식별자 유일',
       count(*), '고침: "쿠폰 25" 이름을 근거로 id 25 로 교정'
FROM coupon WHERE coupon_id IN (SELECT coupon_id FROM coupon GROUP BY 1 HAVING count(*) > 1)
```

<a id="q-cp2"></a>
**CP2** 할인유형 표기 혼재 (%, RATE, rate, AMT, 원)

```sql
SELECT 'CP2', 'coupon', '할인유형 표기 혼재 (%, RATE, rate, AMT, 원)',
       '정률 또는 정액',
       count(*), '고침: RATE/AMOUNT'
FROM coupon WHERE discount_type NOT IN ('RATE','AMOUNT')
```

<a id="q-cp3"></a>
**CP3** 정률 할인율 범위 밖 (150%, 120%, -10%)

```sql
SELECT 'CP3', 'coupon', '정률 할인율 범위 밖 (150%, 120%, -10%)',
       '정률은 1~100%',
       count(*), '보류: 쿠폰과 이 쿠폰을 쓴 주문 보류 (마케팅팀 확인)'
FROM coupon WHERE clean.map_discount_type(discount_type) = 'RATE' AND discount_rate NOT BETWEEN 1 AND 100
```

<a id="q-cp4"></a>
**CP4** 시작일 > 종료일

```sql
SELECT 'CP4', 'coupon', '시작일 > 종료일',
       '시작일 ≤ 종료일',
       count(*), '고침: 입력 순서 뒤바뀜으로 보고 교환'
FROM coupon WHERE clean.parse_date(start_date) > clean.parse_date(end_date)
```

<a id="q-cp5"></a>
**CP5** 최소주문금액 NULL

```sql
SELECT 'CP5', 'coupon', '최소주문금액 NULL',
       '조건 없음은 0 으로 명시',
       count(*), '고침: 0'
FROM coupon WHERE min_order IS NULL
```

<a id="q-o1"></a>
**O1** order_id 중복 (서로 다른 주문이 같은 번호)

```sql
SELECT 'O1', 'orders', 'order_id 중복 (서로 다른 주문이 같은 번호)',
       '식별자 유일',
       count(*), '보류: 어느 주문이 진짜인지 확인 필요'
FROM orders WHERE order_id IN (SELECT order_id FROM orders GROUP BY 1 HAVING count(*) > 1)
```

<a id="q-o2"></a>
**O2** 회원 없는 주문 (member_id NULL 또는 존재하지 않는 회원)

```sql
SELECT 'O2', 'orders', '회원 없는 주문 (member_id NULL 또는 존재하지 않는 회원)',
       '주문은 회원만 할 수 있음',
       count(*), '보류: 회원 원장 복구 필요 (주문·결제는 법정 보관 대상이라 삭제 불가)'
FROM orders o
WHERE member_id IS NULL OR NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = o.member_id)
```

<a id="q-o3"></a>
**O3** 회원 이름·전화를 주문에 중복 저장, 회원 정보와 불일치

```sql
SELECT 'O3', 'orders', '회원 이름·전화를 주문에 중복 저장, 회원 정보와 불일치',
       '설계: 중복 저장 금지(정규화)',
       count(*), '고침: 주문자 정보는 회원 테이블 참조, 수령인 정보만 주문에 저장'
FROM orders o JOIN member m USING (member_id) WHERE o.member_name <> m.name
```

<a id="q-o4"></a>
**O4** 주문일시 형식 4종 혼재 (시각 없는 날짜 포함)

```sql
SELECT 'O4', 'orders', '주문일시 형식 4종 혼재 (시각 없는 날짜 포함)',
       '설계: timestamp',
       count(*), '고침: timestamp 변환 (날짜만 있으면 00:00)'
FROM orders WHERE order_date !~ '^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$'
```

<a id="q-o5"></a>
**O5** 주문상태 표기 혼재 (8개 상태를 12가지로: 3, 5, DONE, PAID…) + 상태 이력 없음

```sql
SELECT 'O5', 'orders', '주문상태 표기 혼재 (8개 상태를 12가지로: 3, 5, DONE, PAID…) + 상태 이력 없음',
       '정해진 상태 흐름, 상태 이력이 남아야 함',
       count(*), '고침: 표준 코드 + order_status_history 생성'
FROM orders WHERE status NOT IN ('주문접수','결제완료','배송준비','배송중','배송완료','구매확정','취소','반품')
```

<a id="q-o6"></a>
**O6** 존재하지 않는 쿠폰 사용

```sql
SELECT 'O6', 'orders', '존재하지 않는 쿠폰 사용',
       '참조 무결성',
       count(*), '보류: 할인 근거 불명 (마케팅팀 확인)'
FROM orders WHERE coupon_id IS NOT NULL AND coupon_id NOT IN (SELECT coupon_id FROM coupon)
```

<a id="q-o7a"></a>
**O7a** 할인액 > 주문총액

```sql
SELECT 'O7a', 'orders', '할인액 > 주문총액',
       '할인액은 주문금액을 넘을 수 없음',
       count(*), '보류'
FROM orders WHERE discount > total_price
```

<a id="q-o7b"></a>
**O7b** 쿠폰 없이 할인액 존재 / 할인액 음수

```sql
SELECT 'O7b', 'orders', '쿠폰 없이 할인액 존재 / 할인액 음수',
       '할인은 쿠폰으로만',
       count(*), '보류'
FROM orders WHERE (coupon_id IS NULL AND discount > 0) OR discount < 0
```

<a id="q-o8"></a>
**O8** 주문총액 ≠ 주문상품 금액 합계

```sql
SELECT 'O8', 'orders', '주문총액 ≠ 주문상품 금액 합계',
       '주문 총액 = 주문 상품 금액 합계',
       count(*), '고침: 단가×수량으로 재계산 → 결제금액과 안 맞으면 보류'
FROM orders o
JOIN (SELECT order_id, sum(price * qty) s FROM order_detail GROUP BY 1) d USING (order_id)
WHERE o.total_price <> d.s
```

<a id="q-o9"></a>
**O9** 결제완료 이후 상태(결제완료~구매확정, 반품)인데 완료된 결제가 없음

```sql
SELECT 'O9', 'orders', '결제완료 이후 상태(결제완료~구매확정, 반품)인데 완료된 결제가 없음',
       '"배송완료인데 결제가 없는 주문" 민원 / 결제가 끝난 주문만 배송',
       count(*), '보류: PG(결제대행사) 대사 후 재이관'
FROM orders o
WHERE clean.map_order_status(status) IN ('PAID','PREPARING','SHIPPING','DELIVERED','CONFIRMED','RETURNED')
  AND NOT EXISTS (SELECT 1 FROM audit.v_pay_done p WHERE p.order_id = o.order_id AND p.amount > 0)
```

<a id="q-o10a"></a>
**O10a** 쿠폰 사용기간 밖에서 사용

```sql
SELECT 'O10a', 'orders', '쿠폰 사용기간 밖에서 사용',
       '쿠폰 사용 기간',
       count(*), '경고: 이미 확정된 거래라 금액은 유지, 이관 로그에 기록'
FROM orders o JOIN coupon c USING (coupon_id)
WHERE clean.parse_ts(o.order_date)::date NOT BETWEEN least(clean.parse_date(c.start_date), clean.parse_date(c.end_date))
                                               AND greatest(clean.parse_date(c.start_date), clean.parse_date(c.end_date))
```

<a id="q-o10b"></a>
**O10b** 발급받지 않은 쿠폰 사용 (회원 쿠폰목록에 없음)

```sql
SELECT 'O10b', 'orders', '발급받지 않은 쿠폰 사용 (회원 쿠폰목록에 없음)',
       '회원별로 발급한 쿠폰만 사용',
       count(*), '고침: 사용 이력으로 발급 내역 복원 + 경고'
FROM orders o JOIN member m USING (member_id)
WHERE o.coupon_id IS NOT NULL
  AND NOT (o.coupon_id::text = ANY (string_to_array(coalesce(m.coupon_list, ''), ',')))
```

<a id="q-o10c"></a>
**O10c** 최소 주문금액 미달인데 쿠폰 적용

```sql
SELECT 'O10c', 'orders', '최소 주문금액 미달인데 쿠폰 적용',
       '최소 주문금액 조건',
       count(*), '경고'
FROM orders o JOIN coupon c USING (coupon_id) WHERE o.total_price < coalesce(c.min_order, 0)
```

<a id="q-d1"></a>
**D1** 수량 0 이하 또는 999 (입력 오류)

```sql
SELECT 'D1', 'order_detail', '수량 0 이하 또는 999 (입력 오류)',
       '주문 1건에 상품 1개 이상 / 수량은 양수',
       count(*), '보류: 해당 주문 전체 (금액 확정 불가)'
FROM order_detail WHERE qty <= 0 OR qty = 999
```

<a id="q-d2"></a>
**D2** subtotal ≠ price × qty

```sql
SELECT 'D2', 'order_detail', 'subtotal ≠ price × qty',
       '주문상품 금액 = 주문시점 판매가 × 수량',
       count(*), '고침: subtotal 컬럼 삭제, 단가×수량 자동계산(GENERATED)'
FROM order_detail WHERE subtotal <> price * qty
```

<a id="q-d3"></a>
**D3** 존재하지 않는 상품 (product_id 301~400, "알수없는상품")

```sql
SELECT 'D3', 'order_detail', '존재하지 않는 상품 (product_id 301~400, "알수없는상품")',
       '참조 무결성',
       count(*), '보류: 해당 주문 (상품 원장 복구 필요)'
FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = d.product_id)
```

<a id="q-d4"></a>
**D4** 존재하지 않는 주문의 상세

```sql
SELECT 'D4', 'order_detail', '존재하지 않는 주문의 상세',
       '참조 무결성',
       count(*), '보류'
FROM order_detail d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id)
```

<a id="q-d5"></a>
**D5** 한 주문에 같은 상품이 여러 줄

```sql
SELECT 'D5', 'order_detail', '한 주문에 같은 상품이 여러 줄',
       '주문 상품 1개당 리뷰 1번 → 상품당 한 줄이어야 함',
       count(*), '고침: 단가 같으면 수량 합침'
FROM order_detail
WHERE (order_id, product_id) IN (SELECT order_id, product_id FROM order_detail GROUP BY 1,2 HAVING count(*) > 1)
```

<a id="q-y1"></a>
**Y1** 테스트성 데이터 (9,900원 · 2026-01-01 00:00 · pay_id 중복 원인)

```sql
SELECT 'Y1', 'payment', '테스트성 데이터 (9,900원 · 2026-01-01 00:00 · pay_id 중복 원인)',
       '운영 DB 에 테스트 데이터 금지',
       count(*), '지움'
FROM payment WHERE amount = 9900 AND pay_date = '2026-01-01 00:00:00'
```

<a id="q-y2"></a>
**Y2** pay_id 중복

```sql
SELECT 'Y2', 'payment', 'pay_id 중복',
       '식별자 유일',
       count(*), '고침: 테스트 데이터 삭제로 해소, 새 PK 발급'
FROM payment WHERE pay_id IN (SELECT pay_id FROM payment GROUP BY 1 HAVING count(*) > 1)
```

<a id="q-y3a"></a>
**Y3a** 실패·대기 결제 시도가 결제 테이블에 섞임

```sql
SELECT 'Y3a', 'payment', '실패·대기 결제 시도가 결제 테이블에 섞임',
       '주문 1건에 결제 1건',
       count(*), '지움: 돈이 오가지 않은 시도 (원본 스키마에 보관)'
FROM payment WHERE clean.map_pay_status(pay_status) IN ('FAILED','PENDING')
```

<a id="q-y3b"></a>
**Y3b** 한 주문에 "완료" 결제가 2건 이상 (이중결제 의심) — 주문 수

```sql
SELECT 'Y3b', 'payment', '한 주문에 "완료" 결제가 2건 이상 (이중결제 의심) — 주문 수',
       '주문 1건에 결제 1건',
       count(*), '보류: 이중 청구 여부 확인 후 환불 처리'
FROM (SELECT order_id FROM audit.v_pay_done WHERE amount > 0
      AND NOT (amount = 9900 AND pay_date = '2026-01-01 00:00:00')
      GROUP BY 1 HAVING count(*) > 1) x
```

<a id="q-y4a"></a>
**Y4a** 결제금액 음수 (환불을 음수 결제로 기록)

```sql
SELECT 'Y4a', 'payment', '결제금액 음수 (환불을 음수 결제로 기록)',
       '결제 금액은 0보다 큼 / 환불은 별도 기록',
       count(*), '고침: 원결제가 있으면 환불 테이블로, 없으면 보류'
FROM payment WHERE amount < 0
```

<a id="q-y4b"></a>
**Y4b** 결제금액 0원

```sql
SELECT 'Y4b', 'payment', '결제금액 0원',
       '결제 금액은 0보다 큼',
       count(*), '완료건은 보류, 실패·대기·취소건은 지움'
FROM payment WHERE amount = 0
```

<a id="q-y5"></a>
**Y5** 결제 시각 < 주문 시각

```sql
SELECT 'Y5', 'payment', '결제 시각 < 주문 시각',
       '결제 시각은 주문 시각보다 이를 수 없음',
       count(*), '보류'
FROM payment p JOIN orders o USING (order_id)
WHERE clean.parse_ts(p.pay_date) < clean.parse_ts(o.order_date)
```

<a id="q-y6"></a>
**Y6** 완료 결제금액 ≠ 주문총액 − 할인액 (2배 청구, 0원 등)

```sql
SELECT 'Y6', 'payment', '완료 결제금액 ≠ 주문총액 − 할인액 (2배 청구, 0원 등)',
       '결제 금액 = 주문 총액 − 할인액 ("정산 금액이 맞지 않음" 민원)',
       count(*), '보류: PG 대사'
FROM audit.v_pay_done p JOIN orders o USING (order_id)
WHERE p.amount <> o.total_price - o.discount
```

<a id="q-y7a"></a>
**Y7a** 카드번호 16자리 전체 저장

```sql
SELECT 'Y7a', 'payment', '카드번호 16자리 전체 저장',
       '카드번호 전체를 저장하지 않음',
       count(*), '고침: 끝 4자리만 남김'
FROM payment WHERE card_no ~ '^\d{4}-\d{4}-\d{4}-\d{4}$'
```

<a id="q-y7b"></a>
**Y7b** 카드 결제가 아닌데 카드번호 존재

```sql
SELECT 'Y7b', 'payment', '카드 결제가 아닌데 카드번호 존재',
       '데이터 정합성',
       count(*), '지움: 해당 값만 삭제'
FROM payment WHERE card_no IS NOT NULL AND clean.map_pay_method(pay_method) IS DISTINCT FROM 'CARD'
```

<a id="q-y8"></a>
**Y8** 허용되지 않은 결제수단 (휴대폰) + 표기 혼재 (카드/CARD/card, kakaopay…)

```sql
SELECT 'Y8', 'payment', '허용되지 않은 결제수단 (휴대폰) + 표기 혼재 (카드/CARD/card, kakaopay…)',
       '결제수단: 카드/계좌이체/간편결제(카카오·네이버·토스)',
       count(*) FILTER (WHERE clean.map_pay_method(pay_method) IS NULL),
       '휴대폰 완료건 보류, 표기는 고침 (무통장 → 계좌이체)'
FROM payment
```

<a id="q-y9"></a>
**Y9** 존재하지 않는 주문의 결제

```sql
SELECT 'Y9', 'payment', '존재하지 않는 주문의 결제',
       '참조 무결성',
       count(*), '보류: 돈은 받았는데 주문이 없음'
FROM payment p WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = p.order_id)
```

<a id="q-s1"></a>
**S1** 완료된 결제가 없는 주문에 배송 생성

```sql
SELECT 'S1', 'delivery', '완료된 결제가 없는 주문에 배송 생성',
       '결제가 끝난 주문만 배송이 생긴다',
       count(*), '보류 (주문과 함께)'
FROM delivery d
WHERE NOT EXISTS (SELECT 1 FROM audit.v_pay_done p WHERE p.order_id = d.order_id AND p.amount > 0)
```

<a id="q-s2"></a>
**S2** 주문 1건에 배송 여러 건 — 주문 수

```sql
SELECT 'S2', 'delivery', '주문 1건에 배송 여러 건 — 주문 수',
       '주문 1건에 배송 1건',
       count(*), '보류'
FROM (SELECT order_id FROM delivery GROUP BY 1 HAVING count(*) > 1) x
```

<a id="q-s3"></a>
**S3** 같은 택배사 안에서 운송장 번호 중복 — 번호 수

```sql
SELECT 'S3', 'delivery', '같은 택배사 안에서 운송장 번호 중복 — 번호 수',
       '운송장 번호는 택배사 안에서 중복 불가',
       count(*), '보류'
FROM (SELECT clean.map_courier(courier), tracking_no FROM delivery GROUP BY 1,2 HAVING count(*) > 1) x
```

<a id="q-s4"></a>
**S4** 택배사 표기 혼재 (CJ / CJ대한통운)

```sql
SELECT 'S4', 'delivery', '택배사 표기 혼재 (CJ / CJ대한통운)',
       '택배사는 정해진 목록에서 선택',
       count(*), '고침: courier 코드 테이블'
FROM delivery WHERE courier = 'CJ'
```

<a id="q-s5"></a>
**S5** 출고일 < 결제일

```sql
SELECT 'S5', 'delivery', '출고일 < 결제일',
       '출고일 ≥ 결제일',
       count(*), '보류'
FROM delivery d JOIN audit.v_pay_done p USING (order_id)
WHERE clean.parse_date(d.ship_date) < clean.parse_ts(p.pay_date)::date
```

<a id="q-s6"></a>
**S6** 도착일 < 출고일

```sql
SELECT 'S6', 'delivery', '도착일 < 출고일',
       '도착일 ≥ 출고일',
       count(*), '보류'
FROM delivery WHERE clean.parse_date(arrive_date) < clean.parse_date(ship_date)
```

<a id="q-s7"></a>
**S7** 배송상태 ↔ 도착일 모순 (완료인데 도착일 없음 / 미완료인데 도착일 있음)

```sql
SELECT 'S7', 'delivery', '배송상태 ↔ 도착일 모순 (완료인데 도착일 없음 / 미완료인데 도착일 있음)',
       '설계: 같은 사실을 두 곳에 저장하지 않음',
       count(*), '고침: 상태 컬럼 삭제, 출고일·도착일로 판정'
FROM delivery
WHERE (clean.map_delivery_status(status) = 'DELIVERED') <> (arrive_date IS NOT NULL)
```

<a id="q-s8"></a>
**S8** 존재하지 않는 주문의 배송

```sql
SELECT 'S8', 'delivery', '존재하지 않는 주문의 배송',
       '참조 무결성',
       count(*), '보류'
FROM delivery d WHERE NOT EXISTS (SELECT 1 FROM orders o WHERE o.order_id = d.order_id)
```

<a id="q-s9"></a>
**S9** 배송지가 주문 배송지와 다름 (같은 정보 이중 저장)

```sql
SELECT 'S9', 'delivery', '배송지가 주문 배송지와 다름 (같은 정보 이중 저장)',
       '배송지는 주문할 때 받는다',
       count(*), '고침: 주문의 배송지로 단일화'
FROM delivery d JOIN orders o USING (order_id) WHERE d.address <> o.ship_address
```

<a id="q-r1"></a>
**R1** 평점 범위 밖 (-1, 0, 6~10)

```sql
SELECT 'R1', 'review', '평점 범위 밖 (-1, 0, 6~10)',
       '평점은 1~5 정수',
       count(*), '보류 (10점 척도인지 확인 필요)'
FROM review WHERE rating NOT BETWEEN 1 AND 5
```

<a id="q-r2"></a>
**R2** 구매 이력 없는 회원의 리뷰

```sql
SELECT 'R2', 'review', '구매 이력 없는 회원의 리뷰',
       '실제로 산 회원만 리뷰',
       count(*), '지움 (규칙상 존재할 수 없는 리뷰)'
FROM review r
WHERE NOT EXISTS (SELECT 1 FROM orders o JOIN order_detail d USING (order_id)
                  WHERE o.member_id = r.member_id AND d.product_id = r.product_id)
```

<a id="q-r3"></a>
**R3** 샀지만 배송완료 전인 주문의 리뷰

```sql
SELECT 'R3', 'review', '샀지만 배송완료 전인 주문의 리뷰',
       '배송완료된 회원만 리뷰',
       count(*), '보류'
FROM review r
WHERE EXISTS (SELECT 1 FROM orders o JOIN order_detail d USING (order_id)
              WHERE o.member_id = r.member_id AND d.product_id = r.product_id)
  AND NOT EXISTS (SELECT 1 FROM orders o JOIN order_detail d USING (order_id)
                  WHERE o.member_id = r.member_id AND d.product_id = r.product_id
                    AND clean.map_order_status(o.status) IN ('DELIVERED','CONFIRMED','RETURNED'))
```

<a id="q-r4"></a>
**R4** 탈퇴 회원의 리뷰가 노출됨

```sql
SELECT 'R4', 'review', '탈퇴 회원의 리뷰가 노출됨',
       '"탈퇴 회원의 리뷰" 민원',
       count(*), '고침: 이관하되 공개 뷰에서 숨김'
FROM review r JOIN member m USING (member_id) WHERE clean.map_deleted(m.is_deleted)
```

<a id="q-r5"></a>
**R5** 같은 회원이 같은 상품에 리뷰 여러 개 — 회원·상품 쌍

```sql
SELECT 'R5', 'review', '같은 회원이 같은 상품에 리뷰 여러 개 — 회원·상품 쌍',
       '주문 상품 1개당 1번',
       count(*), '고침: 주문상품마다 1개씩 연결, 남는 리뷰는 지움'
FROM (SELECT member_id, product_id FROM review GROUP BY 1,2 HAVING count(*) > 1) x
```

<a id="q-r6"></a>
**R6** review_id 중복

```sql
SELECT 'R6', 'review', 'review_id 중복',
       '식별자 유일',
       count(*), '고침: 새 PK 발급'
FROM review WHERE review_id IN (SELECT review_id FROM review GROUP BY 1 HAVING count(*) > 1)
```

<a id="q-r7"></a>
**R7** 존재하지 않는 회원 또는 상품의 리뷰

```sql
SELECT 'R7', 'review', '존재하지 않는 회원 또는 상품의 리뷰',
       '참조 무결성',
       count(*), '지움'
FROM review r
WHERE NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = r.member_id)
   OR NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = r.product_id)
```

<a id="q-r8"></a>
**R8** 작성일이 미래 (기준일 2026-12-03 이후)

```sql
SELECT 'R8', 'review', '작성일이 미래 (기준일 2026-12-03 이후)',
       '데이터 정합성',
       count(*), '보류'
FROM review WHERE clean.parse_date(write_date) > DATE '2026-12-03'
```

<a id="q-r9"></a>
**R9** 작성자명을 리뷰에 중복 저장, 회원 이름과 불일치

```sql
SELECT 'R9', 'review', '작성자명을 리뷰에 중복 저장, 회원 이름과 불일치',
       '설계: 중복 저장 금지',
       count(*), '고침: 컬럼 삭제 (회원 테이블 참조)'
FROM review r JOIN member m USING (member_id) WHERE r.writer_name <> m.name
```

<a id="q-k1"></a>
**K1** 같은 회원·상품이 여러 줄 (PK 없음)

```sql
SELECT 'K1', 'cart', '같은 회원·상품이 여러 줄 (PK 없음)',
       '같은 상품은 한 줄로 합치고 수량만 변경',
       count(*), '고침: 수량 합치고 담은 날짜는 가장 이른 날'
FROM cart WHERE (member_id, product_id) IN (SELECT member_id, product_id FROM cart GROUP BY 1,2 HAVING count(*) > 1)
```

<a id="q-k2"></a>
**K2** 수량 0 이하

```sql
SELECT 'K2', 'cart', '수량 0 이하',
       '수량은 1 이상',
       count(*), '지움'
FROM cart WHERE qty <= 0
```

<a id="q-k3"></a>
**K3** 비회원(member_id NULL)·없는 회원·없는 상품

```sql
SELECT 'K3', 'cart', '비회원(member_id NULL)·없는 회원·없는 상품',
       '회원만 장바구니 사용 / 참조 무결성',
       count(*), '지움'
FROM cart c
WHERE member_id IS NULL
   OR NOT EXISTS (SELECT 1 FROM member m WHERE m.member_id = c.member_id)
   OR NOT EXISTS (SELECT 1 FROM product p WHERE p.product_id = c.product_id)
```

<a id="q-k4"></a>
**K4** 탈퇴 회원의 장바구니

```sql
SELECT 'K4', 'cart', '탈퇴 회원의 장바구니',
       '탈퇴 회원은 로그인 불가 → 장바구니 무의미',
       count(*), '지움'
FROM cart c JOIN member m USING (member_id) WHERE clean.map_deleted(m.is_deleted)
```
