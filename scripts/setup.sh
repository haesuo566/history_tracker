#!/usr/bin/env bash
#
# 개발 환경 설치·점검. 새 클론에서도, 이미 쓰던 환경에서도 몇 번이고 다시 돌려도 된다.
#
#   tools    uv / node(>=20.9) / npm 이 있는지, sqlite3 는 있으면 좋다 (db-backup.sh 용)
#   backend  uv sync --locked   (Python 3.12 는 uv 가 .python-version 을 보고 받아 온다)
#   frontend npm ci             (node_modules 가 없거나 package-lock 과 어긋날 때만)
#   env      backend/.env       (없으면 .env.example 을 복사. 키 동기화 검사)
#   apikey   Gemini API 키가 .env 나 설정 화면(app_settings) 어디엔가 있는지 — 값은 보지 않는다
#   schema   app.db 가 있으면 모델과 대조 (tools/check-schema.py)
#   test     백엔드 테스트 (scripts/test.sh -q)
#   ext      Chrome 확장은 손으로 로드해야 한다 — 방법만 알려준다
#
# 단계가 실패해도 뒤 단계를 계속 돌리고 마지막에 한 번에 보여준다. (verify.sh 와 같은 방식)
#
# 이 스크립트가 고치는 파일은 backend/.env 하나뿐이고, 그것도 아래 경우뿐이다.
#   - 파일이 없을 때 .env.example 을 복사
#   - --fix-env 를 줬을 때: 빠진 키는 .env.example 의 값으로 덧붙이고, Settings 에 없는 키는
#     지우지 않고 주석 처리한다 (값이 남아 있으니 이름이 바뀐 키면 손으로 옮기면 된다)
# 어떤 경우에도 .env 의 값을 출력하지 않는다. uv.lock / package-lock.json 도 바꾸지 않는다.
# 서버를 띄우지 않고, app.db 를 만들거나 건드리지 않는다.
#
# 사용법:
#   scripts/setup.sh                 # 설치 + 점검
#   scripts/setup.sh --fix-env       # + backend/.env 의 빠진 키 추가 / 남은 키 주석 처리
#   scripts/setup.sh --no-test       # 테스트 생략
#   scripts/setup.sh --reinstall     # node_modules 를 다시 깐다 (npm ci)
#
# 종료 코드: 0 쓸 수 있는 상태 / 1 고쳐야 할 것이 있음
set -uo pipefail   # -e 는 쓰지 않는다. 단계 실패를 직접 수집해야 한다.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

FIX_ENV=0
RUN_TEST=1
REINSTALL=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --fix-env)   FIX_ENV=1; shift ;;
    --no-test)   RUN_TEST=0; shift ;;
    --reinstall) REINSTALL=1; shift ;;
    -h|--help)   awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)           echo "error: 알 수 없는 인자 '$1'" >&2; exit 1 ;;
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
have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------- 1. 도구
banner "도구 확인"
tools_ok=1; tools_note=""
if have uv; then echo "    uv      $(uv --version | cut -d' ' -f2)"; else tools_ok=0; tools_note+="uv 없음(https://docs.astral.sh/uv/) "; fi
if have node; then
  node_ver="$(node -v | sed 's/^v//')"
  echo "    node    $node_ver"
  # Next 16 은 node >=20.9 를 요구한다 (node_modules/next/package.json engines).
  if ! python3 -c 'import sys; v=tuple(map(int, sys.argv[1].split(".")[:2])); sys.exit(0 if v >= (20, 9) else 1)' "$node_ver"; then
    tools_ok=0; tools_note+="node $node_ver < 20.9 "
  fi
else
  tools_ok=0; tools_note+="node 없음 "
fi
if have npm; then echo "    npm     $(npm -v)"; else tools_ok=0; tools_note+="npm 없음 "; fi
if have sqlite3; then echo "    sqlite3 $(sqlite3 --version | cut -d' ' -f1)"; else echo "    sqlite3 없음 (scripts/db-backup.sh 만 못 씀)"; fi
if [[ $tools_ok -eq 1 ]]; then record tools PASS; else record tools FAIL "$tools_note"; fi

# ---------------------------------------------------------------- 2. 백엔드 의존성
if ! have uv; then
  record backend SKIP "uv 없음"
else
  banner "uv sync --locked (backend/)"
  # --locked: uv.lock 을 고치지 않는다. pyproject 와 어긋나 있으면 실패로 알린다.
  if (cd backend && uv sync --locked); then
    record backend PASS
  else
    record backend FAIL "uv.lock 이 pyproject.toml 과 어긋났으면 cd backend && uv lock 후 커밋"
  fi
fi

# ---------------------------------------------------------------- 3. 프론트엔드 의존성
if ! have npm; then
  record frontend SKIP "npm 없음"
else
  banner "프론트엔드 의존성 (frontend/)"
  # npm ls 는 빠졌거나 lock 과 버전이 다른 패키지가 있으면 실패한다. 멀쩡하면 다시 깔지 않는다.
  if [[ $REINSTALL -eq 0 && -d frontend/node_modules ]] && (cd frontend && npm ls --depth=0 >/dev/null 2>&1); then
    echo "    node_modules 가 package-lock.json 과 맞음 - 생략 (--reinstall 로 다시 깔기)"
    record frontend PASS "이미 설치됨"
  elif (cd frontend && npm ci --no-audit --no-fund); then
    record frontend PASS "npm ci"
  else
    record frontend FAIL "cd frontend && npm ci"
  fi
fi

# ---------------------------------------------------------------- 4. backend/.env
banner "backend/.env"
if [[ ! -f backend/.env ]]; then
  cp backend/.env.example backend/.env
  echo "    .env.example 을 복사해 만들었습니다"
fi

# 키 이름만 다룬다. 값은 읽어서 옮기기만 하고 출력하지 않는다.
env_result="$(FIX_ENV=$FIX_ENV python3 - <<'PY'
import json, os, re, subprocess, sys
from datetime import date
from pathlib import Path

report = json.loads(subprocess.run(["./tools/check-env-sync.py", "--json"], capture_output=True, text=True).stdout)
missing, extra = report["local_env_missing"] or [], report["local_env_extra"] or []
if not (missing or extra):
    print("ok"); sys.exit()
if os.environ["FIX_ENV"] != "1":
    print("drift " + " ".join(f"-{k}" for k in missing) + " " + " ".join(f"+{k}" for k in extra)); sys.exit()

env = Path("backend/.env")
example = {m.group(1): m.group(0) for m in re.finditer(r"^([A-Z][A-Z0-9_]*)\s*=.*$", Path("backend/.env.example").read_text(), re.M)}
stamp = f"[setup {date.today()}]"
lines = env.read_text().splitlines()
for i, line in enumerate(lines):
    m = re.match(r"^\s*([A-Z][A-Z0-9_]*)\s*=", line)
    if m and m.group(1) in extra:
        lines[i] = f"# {stamp} Settings 에 없는 키라 주석 처리 (이름이 바뀌었으면 값을 새 키로 옮기세요): {line}"
if missing:
    lines += ["", f"# {stamp} .env.example 에서 추가"] + [example[k] for k in missing]
env.write_text("\n".join(lines) + "\n")
print("fixed " + " ".join(f"-{k}" for k in missing) + " " + " ".join(f"+{k}" for k in extra))
PY
)"
case "$env_result" in
  ok)
    echo "    Settings 와 키가 일치"
    record env PASS ;;
  drift*)
    for k in ${env_result#drift}; do
      [[ $k == -* ]] && echo "    없는 키: ${k#-}"
      [[ $k == +* ]] && echo "    Settings 에 없는 키: ${k#+}"
    done
    record env FAIL "키가 어긋남 - scripts/setup.sh --fix-env 로 맞추거나 손으로 고치기" ;;
  fixed*)
    for k in ${env_result#fixed}; do
      [[ $k == -* ]] && echo "    추가함 (.env.example 값): ${k#-}"
      [[ $k == +* ]] && echo "    주석 처리함: ${k#+}"
    done
    record env FIX "옮겨야 할 값이 있는지 backend/.env 의 [setup] 주석을 확인" ;;
  *)
    record env FAIL "tools/check-env-sync.py 를 돌리지 못함" ;;
esac

# ---------------------------------------------------------------- 5. API 키
# .env 가 비어 있어도 설정 화면에서 저장했으면(app_settings) 그 값이 우선한다. 둘 다 '있는지'만 본다.
banner "Gemini API 키"
apikey="$(python3 - <<'PY'
import sys
sys.path.insert(0, "tools")
from _common import connect_readonly, env_value, sqlite_db_path
in_env = bool(env_value("GEMINI_API_KEY"))
in_db = False
db = sqlite_db_path()
if db.exists():
    try:
        conn = connect_readonly(db)
        in_db = conn.execute("SELECT count(*) FROM app_settings WHERE key = 'gemini_api_key' AND value != ''").fetchone()[0] > 0
        conn.close()
    except Exception:
        pass
print(f"{int(in_env)} {int(in_db)}")
PY
)"
read -r key_env key_db <<<"$apikey"
echo "    backend/.env: $([[ $key_env == 1 ]] && echo 있음 || echo 비어 있음) / 설정 화면 저장값: $([[ $key_db == 1 ]] && echo 있음 || echo 없음)"
if [[ $key_env == 1 || $key_db == 1 ]]; then
  record apikey PASS
else
  # 키 없이도 서버는 뜨고, 로컬 LLM·TEI 만 쓰면 필요 없을 수도 있다. 막지 않는다.
  record apikey WARN "backend/.env 의 GEMINI_API_KEY 나 웹 /settings 에서 입력 (Gemini 를 안 쓰면 무시)"
fi

# ---------------------------------------------------------------- 6. 스키마
banner "app.db 스키마"
if ./tools/check-schema.py; then
  record schema PASS
else
  record schema FAIL "tools/check-schema.py"
fi

# ---------------------------------------------------------------- 7. 테스트
if [[ $RUN_TEST -eq 0 ]]; then
  record test SKIP "--no-test"
elif ! have uv; then
  record test SKIP "uv 없음"
else
  banner "백엔드 테스트"
  if ./scripts/test.sh -q; then record test PASS; else record test FAIL "scripts/test.sh"; fi
fi

# ---------------------------------------------------------------- 8. 확장
record ext MANUAL "chrome://extensions -> 개발자 모드 -> '압축해제된 확장 프로그램 로드' -> extension/ -> 설정에 http://127.0.0.1:8000"

# ---------------------------------------------------------------- 요약
printf '\n%s==> 결과%s\n' "$C_BOLD" "$C_OFF"
failed=0
for i in "${!STEP_NAMES[@]}"; do
  case "${STEP_STATUS[$i]}" in
    PASS)   mark="${C_PASS}PASS${C_OFF}" ;;
    FIX)    mark="${C_PASS}FIX ${C_OFF}" ;;
    FAIL)   mark="${C_FAIL}FAIL${C_OFF}"; failed=1 ;;
    WARN)   mark="${C_WARN}WARN${C_OFF}" ;;
    MANUAL) mark="${C_WARN}HAND${C_OFF}" ;;
    *)      mark="${C_DIM}SKIP${C_OFF}" ;;
  esac
  printf '  [%s] %-8s %s\n' "$mark" "${STEP_NAMES[$i]}" "${STEP_NOTE[$i]}"
done

echo ""
if [[ $failed -ne 0 ]]; then
  echo "고쳐야 할 단계가 있습니다."
else
  echo "준비됨. 띄우기: scripts/run.sh all"
fi
exit $failed
