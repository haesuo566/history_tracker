# dev

개발 환경과 작업 규칙. 각 스크립트의 사용법은 파일의 `-h` 에 있으니 여기엔 **왜 · 언제** 를 적는다.

들어갈 만한 것
- `scripts/`(사람이 돌리는 작업)와 `tools/`(읽기 전용 검사기)의 구분
- 새 클론 설정 — `scripts/setup.sh` (Claude Code 에서는 `/setup`)
- 검증 게이트 — `scripts/verify.sh` 의 단계와 각 단계가 막는 사고
- 환경변수 추가 절차 — 네 곳 동기화 (`tools/check-env-sync.py`)
- 스키마 변경 절차 — `_ensure_column`, 변경 전 `scripts/db-backup.sh`
- 테스트 규칙 — 파일 이름 대응, 외부 API 는 monkeypatch (`tools/check-test-sync.py`)
