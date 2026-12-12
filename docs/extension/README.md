# extension

`extension/` — Chrome 확장 (Manifest V3). 설치 방법과 전송 형식은 [`extension/README.md`](../../extension/README.md) 에 있다.

들어갈 만한 것
- 수집 범위 — 어떤 페이지를 언제 보내는지, 제외 규칙 (`background.js`)
- 본문 추출 — Readability, SPA 재추출 (`content.js`)
- 전송 · 재시도 큐 — 실패 처리, 큐 상한 (`background.js`)
- 옵션 · 팝업 화면 (`options.*`, `popup.*`)
