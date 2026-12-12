---
description: 개발 환경 설치·점검 (uv sync, npm ci, backend/.env, 스키마, 테스트)
argument-hint: "[--no-test] [--reinstall]"
allowed-tools: Bash(scripts/setup.sh:*), Bash(./scripts/setup.sh:*), Bash(tools/check-env-sync.py:*), Bash(./tools/check-env-sync.py:*), AskUserQuestion
---

이 리포의 개발 환경을 설치하고 점검한다. 실제 작업은 `scripts/setup.sh` 가 한다. 너는 그것을 돌리고,
결과를 읽고, 사람이 결정하거나 손으로 해야 할 것만 정리한다.

## 순서

1. `./scripts/setup.sh $ARGUMENTS` 를 돌린다. 몇 번을 다시 돌려도 안전하다.
   `--fix-env` 는 여기서 붙이지 않는다 — 3번에서 사용자 확인을 받은 뒤에만 쓴다.

2. 마지막 `==> 결과` 표를 읽는다. 단계마다 의미는 아래와 같다.

   | 단계 | FAIL 일 때 |
   |---|---|
   | tools | 빠진 도구와 설치 명령을 알려준다. **직접 설치하지 않는다** (sudo·패키지 매니저 금지) |
   | backend | 출력에서 원인을 찾는다. uv.lock 이 어긋난 거면 `cd backend && uv lock` 을 제안만 한다 — 커밋되는 파일이다 |
   | frontend | npm 출력의 원인을 요약한다. `--reinstall` 로 다시 돌려볼지 묻는다 |
   | env | 3번으로 |
   | schema | 어느 테이블·컬럼인지 보여주고, `init_db()` 에 `_ensure_column` 을 더해야 한다고 알린다. 코드는 고치지 않는다 |
   | test | env 가 FAIL 이면 대개 그 탓이다 (Settings 가 .env 를 읽는다). env 를 먼저 해결하고 다시 돌린다. 그래도 실패하면 실패한 테스트 이름과 원인을 요약한다 |

   WARN(apikey)과 HAND(ext)는 막는 것이 아니다. 마지막 안내에 넣는다.

3. **env 가 FAIL** 이면 — `backend/.env` 의 키가 Settings 와 어긋났다.
   - 출력에 나온 "없는 키" 와 "Settings 에 없는 키" 를 보여준다.
   - 둘 사이에 이름만 바뀐 것으로 보이는 쌍이 있으면 짚는다. (예: `ANSWER_MODEL` → `GENERATION_MODEL`)
   - AskUserQuestion 으로 `--fix-env` 를 적용할지 묻는다. 적용하면 빠진 키는 `.env.example` 의 값으로
     덧붙고, 남은 키는 지워지지 않고 주석 처리된다는 것을 질문에 적는다.
   - 승낙하면 `./scripts/setup.sh --fix-env` 로 다시 돌린다.
   - 이름이 바뀐 쌍이 있었다면, 옛 값을 새 키로 옮길지는 사용자가 `backend/.env` 를 열어 직접 정하게
     한다. `[setup <날짜>]` 주석 줄이 그 자리다.

4. 끝나면 짧게 보고한다.
   - 이번에 설치하거나 고친 것
   - 남은 FAIL 과 해결 방법
   - 손으로 할 것: Chrome 확장 로드(HAND 줄), API 키 입력(WARN 일 때만)
   - 전부 통과면 다음 명령: `scripts/run.sh all`

## 하지 않는 것

- `backend/.env` 를 Read·cat·grep 하지 않는다. API 키가 평문으로 있다. 키 이름은 setup.sh 와
  `tools/check-env-sync.py` 출력으로만 안다.
- 서버를 띄우지 않는다. `backend/app.db` 를 만들거나 건드리지 않는다.
- `uv.lock`, `package-lock.json`, 소스 코드를 고치지 않는다. 필요하면 제안만 한다.
