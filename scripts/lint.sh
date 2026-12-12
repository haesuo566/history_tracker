#!/usr/bin/env bash
#
# lint / 포맷 스크립트. 백엔드는 ruff, 프론트엔드는 eslint + tsc.
#
# 기본은 검사만 한다. --fix 를 주면 고칠 수 있는 것을 고친다.
# 파일을 주면 그 파일만 본다. 리포 전체에 --fix 를 걸면 이번 작업과 무관한 기존 파일까지
# 대량으로 바뀌므로(포맷 미적용 40여 개), 고칠 때는 파일을 지정하는 것을 기본으로 한다.
#
# 사용법:
#   scripts/lint.sh                                   # 백엔드 + 프론트엔드 검사
#   scripts/lint.sh --backend                         # 백엔드만
#   scripts/lint.sh --frontend                        # 프론트엔드만
#   scripts/lint.sh --fix backend/src/backend/services/search.py   # 그 파일만 고침
#   scripts/lint.sh --fix --all                       # 전체를 고침 (diff 가 커진다)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

FIX=0
ALL=0
DO_BACKEND=1
DO_FRONTEND=1
PY_FILES=()
TS_FILES=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --fix)       FIX=1; shift ;;
    --all)       ALL=1; shift ;;
    --backend)   DO_FRONTEND=0; shift ;;
    --frontend)  DO_BACKEND=0; shift ;;
    -h|--help)   awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    backend/*)   PY_FILES+=("${1#backend/}"); shift ;;
    frontend/*)  TS_FILES+=("${1#frontend/}"); shift ;;
    *)           echo "error: backend/ 또는 frontend/ 아래 경로가 아닙니다: $1" >&2; exit 1 ;;
  esac
done

if [[ $FIX -eq 1 && $ALL -eq 0 && ${#PY_FILES[@]} -eq 0 && ${#TS_FILES[@]} -eq 0 ]]; then
  echo "error: --fix 에는 파일을 지정하세요. 리포 전체를 고치려면 --all 을 함께 줍니다." >&2
  exit 1
fi

# 파일을 지정했으면 그쪽만 돈다.
if [[ ${#PY_FILES[@]} -gt 0 || ${#TS_FILES[@]} -gt 0 ]]; then
  [[ ${#PY_FILES[@]} -eq 0 ]] && DO_BACKEND=0
  [[ ${#TS_FILES[@]} -eq 0 ]] && DO_FRONTEND=0
fi

status=0

if [[ $DO_BACKEND -eq 1 ]]; then
  pushd backend >/dev/null
  if [[ $FIX -eq 1 ]]; then
    echo "==> ruff check --fix ${PY_FILES[*]}"
    uv run ruff check --fix ${PY_FILES[@]+"${PY_FILES[@]}"} || status=1
    echo "==> ruff format ${PY_FILES[*]}"
    uv run ruff format ${PY_FILES[@]+"${PY_FILES[@]}"} || status=1
  else
    echo "==> ruff check ${PY_FILES[*]}"
    uv run ruff check ${PY_FILES[@]+"${PY_FILES[@]}"} || status=1
    echo "==> ruff format --check ${PY_FILES[*]}"
    uv run ruff format --check ${PY_FILES[@]+"${PY_FILES[@]}"} || status=1
  fi
  popd >/dev/null
fi

if [[ $DO_FRONTEND -eq 1 ]]; then
  [[ -d frontend/node_modules ]] || { echo "error: frontend/node_modules 가 없습니다. cd frontend && npm install" >&2; exit 1; }
  pushd frontend >/dev/null
  ESLINT_ARGS=()
  [[ $FIX -eq 1 ]] && ESLINT_ARGS+=(--fix)
  echo "==> eslint ${ESLINT_ARGS[*]} ${TS_FILES[*]}"
  npx eslint ${ESLINT_ARGS[@]+"${ESLINT_ARGS[@]}"} ${TS_FILES[@]+"${TS_FILES[@]}"} || status=1
  # tsc 는 파일 단위로 돌리면 tsconfig 를 무시하므로 항상 프로젝트 전체로 돈다.
  echo "==> tsc --noEmit"
  npx tsc --noEmit || status=1
  popd >/dev/null
fi

exit $status
