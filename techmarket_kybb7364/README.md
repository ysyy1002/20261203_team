# 테크마켓 DB 진단·재설계·이관·리포트

온라인 쇼핑몰 **테크마켓**의 PostgreSQL 데이터베이스는 제약조건 없이 운영돼 데이터 품질이 무너져 있었다.
이 프로젝트는 그 DB를 진단하고, 규칙을 지키는 새 스키마를 설계하고, 기존 데이터를 옮기고, 운영 리포트를 만든다.

## 프로젝트 배경

기존 `techmarket` 스키마(테이블 10개: 회원·카테고리·상품·쿠폰·장바구니·주문·주문상세·결제·배송·리뷰)의 문제:

- PK가 없는 테이블이 7개이고, FK는 하나도 없다.
- 날짜·금액·포인트를 문자열로 저장해 형식이 섞여 있다(날짜 형식만 5가지 이상).
- 같은 상태값을 여러 표기로 저장한다(`GOLD`/`Gold`/`골드`, `완료`/`SUCCESS`/`Y` 등).
- 비밀번호와 카드번호가 평문으로 저장돼 있다.
- 업무 규칙 위반이 많다(주문 총액 ≠ 상세 합계, 쿠폰 유효기간 밖 사용, 구매하지 않은 상품의 리뷰 등).

진행 원칙: **기존 `techmarket` 스키마의 데이터는 수정하거나 삭제하지 않는다.** 진단과 리포트는 SELECT만 하고, 새 데이터는 별도 스키마 `techmarket_new`에 만든다.

## 단계별 결과 파일

| 단계 | 파일 | 내용 |
|---|---|---|
| 1. 문제 진단 | [`report_1_problems.md`](report_1_problems.md) | 비즈니스 규칙과 비교해 찾은 문제 104개 항목. 영역별 표: 문제 / 근거 쿼리 / 건수 / 해결 방안 |
| | [`queries_1_problems.sql`](queries_1_problems.sql) | 1단계 근거 쿼리 모음(SELECT 전용). 문제 ID(M01, O09 등)로 찾을 수 있다 |
| 2. 새 스키마 | [`schema_new.sql`](schema_new.sql) | `techmarket_new` 스키마 DDL. 테이블 14개, 제약조건마다 근거 규칙(문제 ID)을 주석으로 표시. 여러 테이블에 걸친 규칙은 트리거로 검사 |
| 3. 데이터 이관 | [`migrate.sql`](migrate.sql) | 기존 → 신규 이관 스크립트(단일 트랜잭션). 행마다 **고침 / 삭제 / 보류**로 분류하고, 보류 데이터는 `hold_*` 테이블에 원본 그대로 저장 |
| | [`report_3_migration.md`](report_3_migration.md) | 이관 결과. 테이블별 건수 검산, 고친 것·지운 것·보류한 것과 그 사유, 이관 후 검증 |
| 4. 리포트 | [`reports.sql`](reports.sql) | 필수 조회 리포트 R1~R7 SQL(SELECT 전용) |
| | [`report_4_R1-R7.md`](report_4_R1-R7.md) | R1~R7 SQL과 결과 표, 사용한 기준(기준일, 등급 기준 금액, 매출에 포함한 주문 상태) |

### 단계별 핵심 결과

- **1단계**: 문제 104개 항목 중 99개에서 위반을 확인했다(PK·FK 부재, 평문 비밀번호 500건, 평문 카드번호 1,176건 등).
- **2단계**: PK, FK, CHECK, UNIQUE, 트리거로 규칙을 강제한다. 위반 사례 20개를 넣어 모두 거부되는지 검증했다.
- **3단계**: 주문 3,000건 중 337건을 이관하고 2,663건을 보류했다. 모든 테이블에서 *원본 = 이관 + 삭제 + 보류 + 병합* 검산이 맞는다. 이관 후 검증 20개 항목을 모두 통과했다.
- **4단계**: R1~R7을 이관된 데이터 기준으로 집계했다. 이관 데이터가 적고 수량 999 이상치가 있어 생기는 한계는 보고서에 적었다.

## 실행 방법

### 준비

- PostgreSQL 15 이상(`UNIQUE NULLS NOT DISTINCT` 사용). 개발 환경은 PostgreSQL 18이다.
- 기존 데이터가 들어 있는 `techmarket` DB와 `techmarket` 스키마
- Python 3.10 이상(선택: Python으로 접속할 때만)

### 1) 접속 정보 설정

프로젝트 폴더에 `.env` 파일을 만든다. 이 파일은 `.gitignore`에 들어 있어 저장소에 올라가지 않는다.

```dotenv
DB_HOST=localhost
DB_PORT=5432
DB_USER=postgres
DB_PASSWORD=비밀번호
DB_NAME=techmarket
DB_SCHEMA=techmarket
```

Python으로 접속하려면 가상환경을 만든다.

```bash
python -m venv .venv
# Windows
.venv\Scripts\activate
# macOS/Linux
source .venv/bin/activate

pip install "psycopg[binary]" python-dotenv
```

### 2) 단계별 SQL 실행 (psql 예시)

```bash
# 1단계: 문제 진단 (SELECT 전용, 각 쿼리가 위반 건수를 반환)
psql -h localhost -U postgres -d techmarket -f queries_1_problems.sql

# 2단계: 새 스키마 생성 (techmarket_new가 없을 때 한 번)
psql -h localhost -U postgres -d techmarket -v ON_ERROR_STOP=1 -f schema_new.sql

# 3단계: 데이터 이관 (단일 트랜잭션, 대상 스키마가 비어 있어야 함, pgcrypto 확장 사용)
psql -h localhost -U postgres -d techmarket -v ON_ERROR_STOP=1 -f migrate.sql

# 4단계: 리포트 R1~R7 (SELECT 전용)
psql -h localhost -U postgres -d techmarket -f reports.sql
```

- 처음부터 다시 하려면 `DROP SCHEMA techmarket_new CASCADE;` → `schema_new.sql` → `migrate.sql` 순서로 실행한다.
  `migrate.sql`은 대상 스키마에 데이터가 있으면 스스로 중단한다.
- 이관 결과 건수는 `techmarket_new.migration_log`, 보류 데이터는 `techmarket_new.hold_*` 테이블에서 볼 수 있다.
- 리포트의 기준일은 `reports.sql`의 `params` CTE(`DATE '2026-12-03'`)에, 등급 기준 금액은 R3의 `grade_rule`에 있다.

## 가정과 한계

- 비즈니스 규칙 문서가 없는 상태에서 1~3단계를 진행해, 일반적인 쇼핑몰 규칙을 가정했다. 가정한 규칙은 각 보고서에 적었다.
- R1~R7의 등급 기준 금액은 기획서에 수치가 없어 임의로 정했다(VIP 300만 / GOLD 100만 / SILVER 30만 원).
- 리포트는 이관된 데이터만 대상으로 한다. 보류 데이터를 정리해 다시 이관한 뒤 재실행해야 실제 규모에 가까운 수치가 나온다.

## 발표 자료 (Claude Artifact)

- 프로젝트 요약 페이지: https://claude.ai/artifact/VbdgT2u84buVoELTujTk6G
- 발표 슬라이드(12장): https://claude.ai/artifact/TzmQHvvKWaw4KafMTwSKG8
- 리포트 대시보드(R1~R7·이관 결과): https://claude.ai/artifact/VXGS8hJqCjpPdzvNT9uNi6
