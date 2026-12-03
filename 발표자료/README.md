# 발표자료 (선정 덱)

## 선정 덱
- 제작자: 김현빈
- 제목: 테크마켓 DB 진단·재설계·이관 발표 (16장, PostgreSQL 기준)
- 링크: https://claude.ai/artifact/PxC28NLvTgyM2EGXQGrEjB?sk=zcEdob-Pn-AFHqIXCCg4SQ
- 아티팩트 슬러그: b9ddbfb3-b3a0-4569-b895-911a6644ab5a (버전 1796284792-dd32)

## 슬라이드 목록 (발표 순서)
| # | 파일 | 내용 |
|---|---|---|
| 1 | cover | 표지 |
| 2 | background | 배경: 민원 3가지(1,244 / 367 / 453건) |
| 3 | diagnose | 진단 1: 규칙 60개 대조, PK 없는 테이블 7/10, FK 0개 |
| 4 | top-problems | 진단 2: 규칙 위반 대표 사례와 해결 방안 |
| 5 | architecture | 데이터 아키텍처(원본 → 정제·이관 → 새 스키마 → 리포트) |
| 6 | erd | 새 ERD 이미지(테이블 17개) |
| 7 | erd-changes | ERD 수정 내용(기존 vs 새 설계) |
| 8 | integrity | 비즈니스 규칙 → DB 제약조건 대응표 |
| 9 | verify | 무결성 검증 결과(27/27 위반 0건, 24/24 차단) |
| 10 | migration | 정제·이관 결과(테이블별 원본/이관/보류) |
| 11 | holds | 보류 사유 TOP 9 |
| 12 | r1 | R1 월별 순매출 차트 |
| 13 | r2-r3 | R2 카테고리별 1위, R3 등급 재산정 |
| 14 | r4-r5 | R4 쿠폰, R5 택배사별 배송일 |
| 15 | r6-r7 | R6 인기 상품(0개), R7 방치 장바구니 |
| 16 | next | 정리와 후속 과제 |

## 파일 구조
- `project/deck.json`: 덱 메타데이터(제목, 슬라이드 순서 `order`, 섹션 s1~s4, 폰트 Noto Sans KR / JetBrains Mono)
- `project/deck.css`: 전 슬라이드 공통 스타일(색상, 카드, 표, 흐름도, 애니메이션)
- `project/slides/*.html`: 슬라이드 1장당 파일 1개(`<section id="...">`), 발표자 노트는 `<aside>`

## 주의
- `erd.html`의 ERD 이미지는 아티팩트 내부 blob(`/_blob/498a983e...`)을 참조합니다. 원본 이미지는 이 폴더에 포함되어 있지 않아, 로컬에서 열면 ERD 그림이 보이지 않습니다.
- 덱 안의 수치는 로컬 `04_report_results.md`와 일부 다릅니다(예: R4, R5, R3 214명 vs 219명, 문제 항목 60개 vs 보고서 85개). 발표 전에 최종 수치를 맞춰야 합니다.
