# backend/reference

**지금 무엇이 있나.** 코드와 1:1 로 대응하는 사실 목록. 코드가 바뀌면 같이 고친다.

들어갈 만한 것
- API — 엔드포인트별 요청 · 응답 · 오류 코드 (`api/routes/`, `schemas/`)
- DB 스키마 — 테이블 · 컬럼 · 가상 테이블(`vec_chunks`, `chunk_fts`)과 그 의미 (`models/`, `db/init_db.py`)
- 설정 — `.env` 키, 설정 화면(`app_settings`) 키, 둘의 우선순위 (`core/config.py`, `services/runtime_settings.py`)

쓰는 법
- 설명보다 표. 이유는 [`../design/`](../design/) 에 두고 링크한다.
- 기계로 확인할 수 있는 것은 도구가 지킨다. API 경로는 `tools/check-api.py`, 환경변수는
  `tools/check-env-sync.py`, 스키마는 `tools/check-schema.py`. 문서는 그 도구가 못 보는 의미를 적는다.
