#!/usr/bin/env python3
"""백엔드 HTTP 라우트와 그것을 부르는 쪽이 어긋났는지 검사한다.

세 컴포넌트가 경로 문자열로만 묶여 있어서, 백엔드 라우트 이름을 바꿔도 컴파일러가 잡아주지
않는다. 이 스크립트가 그 사이를 대조한다.

  백엔드   FastAPI 앱이 실제 등록한 (메서드, 경로) — 앱을 import 해서 읽는다
  프론트   frontend/src/lib/backend.ts 의 request()/postJson() 호출
  확장     extension/background.js 의 *_PATH 상수 + fetch method
  README   API 표의 (메서드, 경로) 행

판정
  FAIL  프론트·확장이 부르는데 백엔드에 없다       -> 런타임 404
  FAIL  README 표에 있는데 백엔드에 없다 / 반대    -> 문서가 거짓말을 한다
  INFO  백엔드에 있는데 아무도 안 부른다           -> 직접 호출용일 수 있어 막지 않는다

앱 import 는 lifespan(init_db)을 돌리지 않으므로 DB 를 건드리지 않는다. import 는 .env 가 없는
backend/tests/ 에서 conftest 의 기본값으로 하므로 로컬 .env 상태와 무관하게 돈다. (_common.py)

--live 를 주면 떠 있는 서버에 읽기 전용 GET 만 던져 본다. (/health, /settings, /conversations)
POST 는 절대 보내지 않는다 — /chat 은 Gemini 비용이, /batch 는 임베딩 비용이 들고
/reindex 는 색인을 지운다.

사용법:
  tools/check-api.py                  # 정적 대조
  tools/check-api.py --live           # + 127.0.0.1:8000 에 GET 확인
  tools/check-api.py --live --addr http://127.0.0.1:9000
  tools/check-api.py --json

종료 코드: 0 정상 / 1 어긋남 / 2 백엔드 라우트를 읽지 못함 또는 서버 연결 실패
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request

from _common import REPO_ROOT, paint, run_backend_json

FRONTEND_CLIENT = REPO_ROOT / "frontend/src/lib/backend.ts"
EXTENSION_BG = REPO_ROOT / "extension/background.js"
README = REPO_ROOT / "README.md"

DUMP_ROUTES = r"""
import json
from backend.main import app
# app.routes 는 include_router 를 지연 펼치는 버전이 있어 OpenAPI 스키마에서 읽는다.
routes = [
    [method.upper(), path]
    for path, ops in app.openapi()["paths"].items()
    for method in ops
]
print(json.dumps(routes))
"""

OK, FAIL, INFO = paint(" OK ", "32"), paint("FAIL", "31"), paint("INFO", "2")

Route = tuple[str, str]  # (METHOD, /path/{param})


def backend_routes() -> set[Route]:
    routes = run_backend_json(DUMP_ROUTES, "백엔드 앱을 import")
    return {(m, p) for m, p in routes}


def normalize(path: str) -> str:
    """경로의 변수 부분을 {} 로 통일한다. `${encodeURIComponent(id)}` 와 `{conversation_id}` 를 같게 본다."""
    path = path.split("?", 1)[0]
    # 세그먼트 끝에 붙은 템플릿(`/settings/llm-models${query}`)은 쿼리스트링이라 버린다.
    # 경로 변수는 `/${id}` 처럼 세그먼트를 통째로 차지한다.
    path = re.sub(r"(?<=[^/])\$\{[^}]*\}", "", path)
    path = re.sub(r"\$\{[^}]*\}", "{}", path)
    path = re.sub(r"\{[^}]*\}", "{}", path)
    return path.rstrip("/") or "/"


# request("/x", { method: "GET", ... }) / request(`/x/${id}`, { method: "PATCH" ...
REQUEST_RE = re.compile(r"""request\(\s*[`"']([^`"']+)[`"']\s*,\s*\{[^}]*?method:\s*"(\w+)\"""", re.DOTALL)
POST_JSON_RE = re.compile(r"""postJson\(\s*[`"']([^`"']+)[`"']""")


def frontend_calls() -> list[tuple[Route, str]]:
    text = FRONTEND_CLIENT.read_text(encoding="utf-8")
    calls = []
    for match in REQUEST_RE.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        calls.append(((match.group(2), match.group(1)), f"frontend/src/lib/backend.ts:{line}"))
    for match in POST_JSON_RE.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        calls.append((("POST", match.group(1)), f"frontend/src/lib/backend.ts:{line}"))
    return calls


PATH_CONST_RE = re.compile(r"""const\s+(\w+_PATH)\s*=\s*['"`]([^'"`]+)['"`]""")
FETCH_METHOD_RE = re.compile(r"""fetch\([^)]*?\{[^}]*?method:\s*['"](\w+)['"]""", re.DOTALL)


def extension_calls() -> list[tuple[Route, str]]:
    text = EXTENSION_BG.read_text(encoding="utf-8")
    # 확장은 경로를 상수로 두고 fetch 하나로 보낸다. 상수마다 그 파일의 fetch method 를 쓴다.
    methods = FETCH_METHOD_RE.findall(text) or ["GET"]
    calls = []
    for match in PATH_CONST_RE.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        calls.append(((methods[0].upper(), match.group(2)), f"extension/background.js:{line}"))
    return calls


README_API_RE = re.compile(r"^\|\s*`(GET|POST|PATCH|PUT|DELETE)`\s*\|\s*`([^`]+)`", re.MULTILINE)


def readme_routes() -> set[Route]:
    return set(README_API_RE.findall(README.read_text(encoding="utf-8")))


def key(route: Route) -> Route:
    return route[0].upper(), normalize(route[1])


def live_check(addr: str, timeout: float) -> list[tuple[str, str, bool]]:
    results = []
    for path in ("/health", "/settings", "/conversations?limit=1"):
        url = addr.rstrip("/") + path
        try:
            with urllib.request.urlopen(url, timeout=timeout) as response:
                results.append((path, str(response.status), 200 <= response.status < 300))
        except urllib.error.HTTPError as exc:
            results.append((path, str(exc.code), False))
        except (urllib.error.URLError, TimeoutError) as exc:
            if path == "/health":
                print(f"error: {addr} 에 붙지 못했습니다 ({exc}). scripts/run.sh 로 띄웠는지 확인하세요.",
                      file=sys.stderr)
                sys.exit(2)
            results.append((path, type(exc).__name__, False))
    return results


def main() -> int:
    parser = argparse.ArgumentParser(
        description="백엔드 라우트와 호출부 대조",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("사용법:")[1] if "사용법:" in __doc__ else None,
    )
    parser.add_argument("--live", action="store_true", help="떠 있는 서버에 읽기 전용 GET 확인")
    parser.add_argument("--addr", default=os.environ.get("BACKEND_URL", "http://127.0.0.1:8000"))
    parser.add_argument("--timeout", type=float, default=5.0)
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    backend = {key(r): r for r in backend_routes()}
    if not backend:
        print("error: 백엔드 라우트가 하나도 없습니다.", file=sys.stderr)
        return 2

    callers = frontend_calls() + extension_calls()
    readme = {key(r): r for r in readme_routes()}

    broken_calls = [(r, where) for r, where in callers if key(r) not in backend]
    called = {key(r) for r, _ in callers}
    uncalled = sorted(k for k in backend if k not in called)
    readme_only = sorted(k for k in readme if k not in backend)
    undocumented = sorted(k for k in backend if k not in readme)

    live = live_check(args.addr, args.timeout) if args.live else []

    if args.json:
        print(json.dumps({
            "backend": sorted(backend.values()),
            "broken_calls": [{"route": r, "where": w} for r, w in broken_calls],
            "uncalled": [backend[k] for k in uncalled],
            "readme_only": [readme[k] for k in readme_only],
            "undocumented": [backend[k] for k in undocumented],
            "live": [{"path": p, "status": s, "ok": ok} for p, s, ok in live],
        }, ensure_ascii=False, indent=2))
    else:
        print(f"백엔드 라우트 {len(backend)}개 / 호출부 {len(callers)}곳 / README 표 {len(readme)}행")
        for (method, path), where in broken_calls:
            print(f"  [{FAIL}] {where} 가 {method} {path} 를 부르는데 백엔드에 없음")
        for k in readme_only:
            print(f"  [{FAIL}] README API 표의 {' '.join(readme[k])} 가 백엔드에 없음")
        for k in undocumented:
            print(f"  [{FAIL}] {' '.join(backend[k])} 가 README API 표에 없음")
        for k in uncalled:
            print(f"  [{INFO}] {' '.join(backend[k])} 는 프론트·확장에서 부르지 않음")
        for path, status, ok in live:
            print(f"  [{OK if ok else FAIL}] live GET {path} -> {status}")

    failed = broken_calls or readme_only or undocumented or any(not ok for _, _, ok in live)
    if not args.json and not failed:
        print("API 계약 이상 없음")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
