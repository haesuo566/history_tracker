# frontend

`frontend/` — Next.js (App Router). 이 버전은 학습된 Next.js 와 다를 수 있으니 API 는
`frontend/node_modules/next/dist/docs/` 를 기준으로 한다 (`frontend/AGENTS.md`).

들어갈 만한 것
- 화면 구성 — 채팅, 사이드바, 대시보드, 설정 (`src/app/`, `src/components/`)
- 세션 · 대화 상태 관리 (`src/hooks/`)
- 백엔드 호출 경계 — 라우트 핸들러(`src/app/api/`)와 `src/lib/backend.ts`, `BACKEND_URL`
- 타입과 백엔드 스키마의 대응 (`src/lib/types.ts`)
