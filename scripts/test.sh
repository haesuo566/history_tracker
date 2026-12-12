#!/usr/bin/env bash
#
# 백엔드 테스트 스크립트. (pytest)
#
# `uv run pytest` 가 아니라 `uv run python -m pytest` 로 돈다. 일부 테스트가
# `from tests.test_runtime_settings import ...` 로 다른 테스트 모듈을 가져오는데,
# 맨 pytest 는 backend/ 를 sys.path 에 넣지 않아 수집 단계에서 깨진다.
#
# 테스트는 Gemini·TEI 를 전부 monkeypatch 로 대체하고 인메모리 SQLite 를 쓴다.
# backend/app.db 를 건드리지 않고, API 비용도 들지 않는다.
# 단, Settings 가 backend/.env 를 읽는다. 로컬 .env 에 Settings 에 없는 키(이름이 바뀐 옛 키)가
# 있으면 수집 단계에서 전부 깨진다 — 그럴 땐 tools/check-env-sync.py 가 어느 키인지 알려준다.
#
# 사용법:
#   scripts/test.sh                                   # 전체
#   scripts/test.sh tests/test_chat_route.py          # 파일 하나 (backend/ 기준)
#   scripts/test.sh backend/tests/test_chat_route.py  # 리포 루트 기준 경로도 받는다
#   scripts/test.sh -k detail                         # 이름 필터
#   scripts/test.sh -x -q                             # 그 밖의 인자는 pytest 에 그대로 전달
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)  awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    backend/*)  ARGS+=("${1#backend/}"); shift ;;
    *)          ARGS+=("$1"); shift ;;
  esac
done

cd "$REPO_ROOT/backend"
echo "==> uv run python -m pytest ${ARGS[*]}"
exec uv run python -m pytest ${ARGS[@]+"${ARGS[@]}"}
