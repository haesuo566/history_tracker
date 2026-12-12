# backend

`backend/` — FastAPI + SQLAlchemy + SQLite(sqlite-vec, FTS5).

들어갈 만한 것
- API 엔드포인트별 요청·응답과 오류 (`api/routes/`, `schemas/`)
- 검색 — 하이브리드(벡터 + FTS) 점수, 기간 필터, 임계값 (`services/search/`)
- 색인 — 청킹, 임베딩 제공자, 재색인 (`services/collection/`, `services/llm/`)
- 대화 · 의도 분류 · 답변 생성 (`services/chat/`, `services/conversation/`)
- 대시보드 시멘틱 레이어 (`services/dashboard/`)
- DB 스키마와 마이그레이션 방식 (`models/`, `db/init_db.py`)
- 런타임 설정 — `.env` 와 설정 화면(`app_settings`)의 우선순위 (`services/runtime_settings.py`)

## 하위 폴더

| 폴더 | 담는 것 |
|---|---|
| [`design/`](design/) | 왜 이렇게 했나 — 검색 · 청킹 · 제공자 추상화 · 시멘틱 레이어 · 마이그레이션 방식 |
| [`reference/`](reference/) | 지금 무엇이 있나 — API, DB 스키마, 설정 키와 우선순위 |

위 목록의 주제가 어느 쪽인지는 내용에 따라 갈린다. 예를 들어 검색은 점수를 합치는 이유는
`design/`, 임계값 설정 키 목록은 `reference/` 다. 백엔드 안에서 끝나는 흐름은 이 폴더 바로 아래에 둔다.
