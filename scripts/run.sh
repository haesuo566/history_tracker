#!/usr/bin/env bash
#
# 로컬 실행 스크립트.
#
#   backend   FastAPI (uvicorn --reload)  http://127.0.0.1:8000  (/docs 에 API 문서)
#   frontend  Next.js dev                  http://localhost:3000
#   all       둘 다. 백엔드는 백그라운드, 프론트는 포그라운드. Ctrl-C 하면 둘 다 내린다.
#
# 기동 전에 backend/.env 가 있는지, Settings 가 요구하는 키가 다 있는지 먼저 본다.
# (Settings 는 기본값이 없어 키 하나만 빠져도 import 시점에 죽는다)
#
# 백엔드가 쓰는 DB 는 backend/app.db 다. 확장이 모아 온 실제 방문 기록이 들어 있고
# 다시 만들 수 없다. 이 스크립트는 그 파일을 만들거나 지우지 않는다.
#
# 사용법:
#   scripts/run.sh                    # backend
#   scripts/run.sh frontend
#   scripts/run.sh all
#   scripts/run.sh backend --port 9000 --no-reload
#   scripts/run.sh backend --host 0.0.0.0     # 주의: 인증이 없다. 신뢰된 네트워크에서만
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

TARGET=backend
HOST=127.0.0.1
PORT=8000
RELOAD=1

while [[ $# -gt 0 ]]; do
  case "$1" in
    backend|frontend|all) TARGET="$1"; shift ;;
    --host)      HOST="${2:?--host 에 값이 필요합니다}"; shift 2 ;;
    --port)      PORT="${2:?--port 에 값이 필요합니다}"; shift 2 ;;
    --no-reload) RELOAD=0; shift ;;
    -h|--help)   awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)           echo "error: 알 수 없는 인자 '$1'" >&2; exit 1 ;;
  esac
done

check_backend() {
  if [[ ! -f backend/.env ]]; then
    echo "error: backend/.env 가 없습니다." >&2
    echo "       cp backend/.env.example backend/.env 로 만든 뒤 GEMINI_API_KEY 를 채우세요." >&2
    exit 1
  fi
  # 키 이름만 비교한다. 값(API 키)은 출력하지 않는다.
  # 빠진 키도, Settings 에 없는 남은 키(이름이 바뀐 옛 키)도 pydantic 이 기동 시점에 거부한다.
  local report missing extra
  report="$(./tools/check-env-sync.py --json)"
  missing="$(python3 -c 'import json,sys; print(" ".join(json.load(sys.stdin)["local_env_missing"] or []))' <<<"$report")"
  extra="$(python3 -c 'import json,sys; print(" ".join(json.load(sys.stdin)["local_env_extra"] or []))' <<<"$report")"
  if [[ -n "$missing" || -n "$extra" ]]; then
    [[ -n "$missing" ]] && echo "error: backend/.env 에 없는 키: $missing" >&2
    [[ -n "$extra" ]] && echo "error: backend/.env 에 Settings 에 없는 키: $extra (이름이 바뀌었으면 옮기고 지우세요)" >&2
    echo "       backend/.env.example 을 기준으로 맞추세요." >&2
    exit 1
  fi
}

check_frontend() {
  if [[ ! -d frontend/node_modules ]]; then
    echo "error: frontend/node_modules 가 없습니다. cd frontend && npm install" >&2
    exit 1
  fi
}

backend_cmd() {
  local cmd=(uv run uvicorn backend.main:app --host "$HOST" --port "$PORT")
  [[ $RELOAD -eq 1 ]] && cmd+=(--reload)
  echo "==> (backend) ${cmd[*]}"
  cd "$REPO_ROOT/backend"
  exec "${cmd[@]}"
}

frontend_cmd() {
  # 백엔드 포트를 바꿨으면 프론트의 라우트 핸들러도 그쪽을 보게 한다.
  export BACKEND_URL="${BACKEND_URL:-http://127.0.0.1:$PORT}"
  echo "==> (frontend) npm run dev   (BACKEND_URL=$BACKEND_URL)"
  cd "$REPO_ROOT/frontend"
  exec npm run dev
}

case "$TARGET" in
  backend)
    check_backend
    backend_cmd
    ;;
  frontend)
    check_frontend
    frontend_cmd
    ;;
  all)
    check_backend
    check_frontend
    # 잡 컨트롤을 켜서 백엔드를 별도 프로세스 그룹으로 띄운다. uvicorn --reload 는 자식
    # 프로세스를 따로 띄우므로, 내릴 때 PID 하나가 아니라 그룹째 보내야 고아가 남지 않는다.
    set -m
    (backend_cmd) &
    BACKEND_PID=$!
    # 프론트가 끝나면(Ctrl-C 포함) 백엔드도 내린다.
    trap 'kill -- -$BACKEND_PID 2>/dev/null || true' EXIT
    (frontend_cmd) || true
    ;;
esac
