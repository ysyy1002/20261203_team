# 3) 데이터 정제·이관 SQL

정제·이관 SQL은 [sql/](../sql/) 폴더에 있는 아래 4개 파일입니다. 실행 순서대로 정리했습니다.

| 순서 | 파일 | 하는 일 |
|---|---|---|
| ① | [sql/2_3_clean_schema.sql](../sql/2_3_clean_schema.sql) | **정제**: 원본을 정제 계층(`clean` 스키마)으로 복사하면서 날짜·숫자 형식과 코드 표기를 통일합니다. 행마다 문제 코드와 처리 방향(정상·고침·경고·지움·보류)을 붙입니다. |
| ② | [sql/problems.sql](../sql/problems.sql) | **문제 집계**: 비즈니스 규칙 위반 86개 항목의 건수를 셉니다. 문제점 보고서의 근거로 씁니다. |
| ③ | [sql/4_core_schema.sql](../sql/4_core_schema.sql) | **새 구조**: 새 ERD(`core` 스키마)의 테이블을 만들고, 규칙을 지키게 하는 제약(CHECK·FK·UNIQUE)과 트리거를 겁니다. |
| ④ | [sql/4_normalize.sql](../sql/4_normalize.sql) | **이관**: `clean`에서 이관 대상(정상·고침·경고) 행만 `core`로 옮깁니다. |

- 리포트 쿼리인 [sql/reports.sql](../sql/reports.sql)은 4) R1~R7 산출물에 해당합니다.
- 4개 파일을 직접 하나씩 실행할 필요는 없습니다. mission 폴더에서 `python refine.py`를 실행하면 [refine.py](../refine.py)가 이 순서대로 한 번에 실행합니다(중간에 실패하면 전부 되돌림).
