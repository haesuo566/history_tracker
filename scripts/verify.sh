#!/usr/bin/env bash
#
# 검증 게이트. 백엔드 lint -> 포맷 -> 테스트 동기화 -> 환경변수 동기화 -> 스키마 -> API 계약
# -> 백엔드 테스트 -> 프론트엔드 -> 확장 순서로 돌리고 마지막에 단계별 결과를 한 번에 보여준다.
#
# 각 단계는 기존 도구·스크립트를 그대로 호출한다. (로직을 여기 중복해서 두지 않는다)
#   lint   -> ruff check                    (backend/)
#   format -> ruff format --check           (backend/)
#   sync   -> tools/check-test-sync.py
#   env    -> tools/check-env-sync.py
#   schema -> tools/check-schema.py         (실제 app.db 를 읽기 전용으로. 없으면 생략)
#   api    -> tools/check-api.py
#   test   -> scripts/test.sh               (pytest 전체 — 10초 남짓이라 변경분만 고르지 않는다)
#   web    -> npm run lint + tsc --noEmit   (frontend/)
#   ext    -> node --check                  (extension/*.js)
#
# 단계가 실패해도 뒤 단계를 계속 돌린다. 한 번 실행으로 문제를 모두 보기 위해서다.
#
# --changed 이면 lint/format/sync 는 변경된 파일만 보고, web/ext 는 해당 디렉터리에
# 변경이 있을 때만 돈다. 전체 모드의 lint/format/sync 는 이번 변경과 무관한 기존 위반까지
# 잡으므로 WARN 으로만 보고하고 막지 않는다. (--strict 로 차단)
#
# 사용법:
#   scripts/verify.sh --changed        # 기본 검증 — 워킹트리의 변경분 기준
#   scripts/verify.sh                  # 전체 게이트
#   scripts/verify.sh --base develop   # --changed 의 비교 기준을 develop 으로 (커밋된 변경까지)
#   scripts/verify.sh --strict         # 전체 모드에서도 기존 위반을 실패로
#   scripts/verify.sh --skip-web --skip-ext   # 단계 생략 (--skip-<단계>)
#
# 종료 코드: 0 전부 통과 / 1 실패한 단계 있음
set -uo pipefail   # -e 는 쓰지 않는다. 단계 실패를 직접 수집해야 한다.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

CHANGED=0
BASE=""
STRICT=0
declare -A SKIP=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --changed)  CHANGED=1; shift ;;
    --base)     BASE="${2:?--base 에 값이 필요합니다}"; CHANGED=1; shift 2 ;;
    --base=*)   BASE="${1#*=}"; CHANGED=1; shift ;;
    --strict)   STRICT=1; shift ;;
    --skip-*)   SKIP["${1#--skip-}"]=1; shift ;;
    -h|--help)  awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)          echo "error: 알 수 없는 인자 '$1'" >&2; exit 1 ;;
  esac
done

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  C_BOLD=$'\033[1m'; C_OFF=$'\033[0m'
  C_PASS=$'\033[32m'; C_FAIL=$'\033[31m'; C_WARN=$'\033[33m'; C_DIM=$'\033[2m'
else
  C_BOLD=""; C_OFF=""; C_PASS=""; C_FAIL=""; C_WARN=""; C_DIM=""
fi

STEP_NAMES=(); STEP_STATUS=(); STEP_NOTE=()

record() { STEP_NAMES+=("$1"); STEP_STATUS+=("$2"); STEP_NOTE+=("${3:-}"); }

banner() { printf '\n%s==> %s%s\n' "$C_BOLD" "$*" "$C_OFF"; }

skipped() { [[ -n "${SKIP[$1]:-}" ]]; }

# 변경/추가된 파일 목록 (리포 루트 기준, 지금 존재하는 것만).
changed_files() {
  local files
  if [[ -n "$BASE" ]]; then
    files="$(git diff --name-only "$BASE"...HEAD 2>/dev/null; git diff --name-only HEAD 2>/dev/null; git ls-files --others --exclude-standard)"
  else
    # 스테이징/워킹트리/미추적을 모두 본다. 이름 변경(R)은 화살표 뒤가 지금 이름이다.
    files="$(git status --porcelain 2>/dev/null | sed 's/^...//; s/.* -> //')"
  fi
  while IFS= read -r file; do
    [[ -n "$file" && -f "$file" ]] && echo "$file"
  done <<<"$files" | sort -u
}

CHANGED_FILES=()
if [[ $CHANGED -eq 1 ]]; then
  mapfile -t CHANGED_FILES < <(changed_files)
  banner "변경된 파일 ${#CHANGED_FILES[@]}개${BASE:+ (기준 $BASE)}"
  printf '    %s\n' ${CHANGED_FILES[@]+"${CHANGED_FILES[@]}"}
fi

# backend/ 아래 변경된 .py 를 backend/ 기준 상대경로로.
CHANGED_PY=()
for f in ${CHANGED_FILES[@]+"${CHANGED_FILES[@]}"}; do
  [[ "$f" == backend/*.py ]] && CHANGED_PY+=("${f#backend/}")
done

touched() {  # touched <디렉터리 접두어> — 전체 모드면 항상 참
  [[ $CHANGED -eq 0 ]] && return 0
  local f
  for f in ${CHANGED_FILES[@]+"${CHANGED_FILES[@]}"}; do
    [[ "$f" == "$1"* ]] && return 0
  done
  return 1
}

# 전체 모드에서 기존 위반이 섞이는 단계의 실패를 기록한다.
record_baseline_fail() {  # <단계> <명령 힌트>
  if [[ $CHANGED -eq 1 || $STRICT -eq 1 ]]; then
    record "$1" FAIL "$2"
  else
    record "$1" WARN "기존 위반 포함 - 막지 않음 (--strict 로 차단)"
  fi
}

# ---------------------------------------------------------------- 1. lint
if skipped lint; then
  record lint SKIP
elif [[ $CHANGED -eq 1 && ${#CHANGED_PY[@]} -eq 0 ]]; then
  record lint SKIP "변경된 백엔드 .py 없음"
else
  banner "ruff check"
  if (cd backend && uv run ruff check ${CHANGED_PY[@]+"${CHANGED_PY[@]}"}); then
    record lint PASS
  else
    record_baseline_fail lint "cd backend && uv run ruff check <파일>"
  fi
fi

# ---------------------------------------------------------------- 2. format
if skipped format; then
  record format SKIP
elif [[ $CHANGED -eq 1 && ${#CHANGED_PY[@]} -eq 0 ]]; then
  record format SKIP "변경된 백엔드 .py 없음"
else
  banner "ruff format --check"
  if (cd backend && uv run ruff format --check ${CHANGED_PY[@]+"${CHANGED_PY[@]}"}); then
    record format PASS
  else
    record_baseline_fail format "cd backend && uv run ruff format <파일>"
  fi
fi

# ---------------------------------------------------------------- 3. 테스트 동기화
if skipped sync; then
  record sync SKIP
elif [[ $CHANGED -eq 1 && ${#CHANGED_PY[@]} -eq 0 ]]; then
  record sync SKIP "변경된 백엔드 .py 없음"
else
  banner "테스트 동기화 검사"
  SYNC_TARGETS=()
  for f in ${CHANGED_PY[@]+"${CHANGED_PY[@]}"}; do SYNC_TARGETS+=("backend/$f"); done
  if ./tools/check-test-sync.py ${SYNC_TARGETS[@]+"${SYNC_TARGETS[@]}"}; then
    record sync PASS
  else
    record_baseline_fail sync "tools/check-test-sync.py"
  fi
fi

# ---------------------------------------------------------------- 4. 환경변수 동기화
# 네 곳(config.py / .env.example / conftest / README)이 어긋나는 것은 기존 부채가 아니라
# 항상 이번 변경 탓이므로 모드와 무관하게 막는다. 싸서 --changed 여도 매번 돈다.
if skipped env; then
  record env SKIP
else
  banner "환경변수 동기화 검사"
  if ./tools/check-env-sync.py; then record env PASS; else record env FAIL "tools/check-env-sync.py"; fi
fi

# ---------------------------------------------------------------- 5. 스키마
# 모델에 컬럼을 더하고 init_db 에 _ensure_column 을 빠뜨리면 테스트(새 인메모리 DB)는 통과하고
# 실제 app.db 로 띄운 서버만 죽는다. 그 틈을 막는 단계라 모드와 무관하게 돈다.
if skipped schema; then
  record schema SKIP
else
  banner "스키마 검사 (ORM 모델 <-> app.db)"
  if ./tools/check-schema.py; then record schema PASS; else record schema FAIL "tools/check-schema.py"; fi
fi

# ---------------------------------------------------------------- 6. API 계약
if skipped api; then
  record api SKIP
else
  banner "API 계약 검사 (백엔드 라우트 <-> 프론트·확장·README)"
  if ./tools/check-api.py; then record api PASS; else record api FAIL "tools/check-api.py"; fi
fi

# ---------------------------------------------------------------- 7. 백엔드 테스트
if skipped test; then
  record test SKIP
elif ! touched backend/; then
  record test SKIP "백엔드 변경 없음"
else
  banner "pytest (전체)"
  if ./scripts/test.sh -q; then record test PASS; else record test FAIL "scripts/test.sh"; fi
fi

# ---------------------------------------------------------------- 8. 프론트엔드
if skipped web; then
  record web SKIP
elif ! touched frontend/; then
  record web SKIP "프론트엔드 변경 없음"
elif [[ ! -d frontend/node_modules ]]; then
  record web FAIL "frontend/node_modules 없음 - cd frontend && npm install"
else
  banner "eslint + tsc"
  web_ok=1
  (cd frontend && npm run --silent lint) || web_ok=0
  (cd frontend && npx tsc --noEmit) || web_ok=0
  if [[ $web_ok -eq 1 ]]; then record web PASS; else record web FAIL "cd frontend && npm run lint / npx tsc --noEmit"; fi
fi

# ---------------------------------------------------------------- 9. 확장
if skipped ext; then
  record ext SKIP
elif ! touched extension/; then
  record ext SKIP "확장 변경 없음"
else
  banner "node --check (extension)"
  ext_ok=1
  # Readability.js 는 외부 라이브러리 사본이라 검사 대상이 아니다.
  for js in extension/*.js; do
    [[ "$(basename "$js")" == Readability.js ]] && continue
    node --check "$js" || { echo "    구문 오류: $js" >&2; ext_ok=0; }
  done
  python3 -c 'import json,sys; json.load(open("extension/manifest.json"))' \
    || { echo "    manifest.json 이 올바른 JSON 이 아닙니다" >&2; ext_ok=0; }
  if [[ $ext_ok -eq 1 ]]; then record ext PASS "구문만 - 동작은 브라우저에서 확인"; else record ext FAIL "node --check extension/<파일>"; fi
fi

# ---------------------------------------------------------------- 요약
printf '\n%s==> 결과%s\n' "$C_BOLD" "$C_OFF"
failed=0
passed=0
for i in "${!STEP_NAMES[@]}"; do
  case "${STEP_STATUS[$i]}" in
    PASS) mark="${C_PASS}PASS${C_OFF}"; passed=$((passed + 1)) ;;
    FAIL) mark="${C_FAIL}FAIL${C_OFF}"; failed=1 ;;
    WARN) mark="${C_WARN}WARN${C_OFF}" ;;
    *)    mark="${C_DIM}SKIP${C_OFF}" ;;
  esac
  printf '  [%s] %-6s %s\n' "$mark" "${STEP_NAMES[$i]}" "${STEP_NOTE[$i]}"
done

echo ""
if [[ $failed -ne 0 ]]; then
  echo "실패한 단계가 있습니다."
elif [[ $passed -eq 0 ]]; then
  # 전부 생략된 것을 "통과"라고 부르면 안 된다. 검증한 게 없다는 뜻이다.
  echo "검증된 단계가 없습니다. (전부 생략됨)"
else
  echo "통과 ($passed 단계)"
fi
exit $failed
