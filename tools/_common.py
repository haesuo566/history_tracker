"""tools/ 의 검사기들이 같이 쓰는 것.

tools/<이름>.py 로 실행하면 tools/ 가 sys.path 맨 앞에 오므로 `import _common` 으로 쓴다.
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
BACKEND = REPO_ROOT / "backend"
LOCAL_ENV = BACKEND / ".env"

USE_COLOR = sys.stdout.isatty() and os.environ.get("NO_COLOR") is None


def paint(text: str, code: str) -> str:
    return f"\033[{code}m{text}\033[0m" if USE_COLOR else text


# 백엔드 venv 안에서 돌릴 코드 앞에 붙는 머리말.
#
# Settings 는 cwd 의 .env 를 읽고, 모르는 키가 있으면 거부한다(pydantic extra=forbid). 그래서
# backend/ 에서 그대로 import 하면 로컬 .env 상태에 따라 검사기가 죽는다. 검사기는 코드만 보면
# 되므로 .env 가 없는 tests/ 로 옮겨 가서 conftest 의 테스트 기본값으로 import 한다.
# DATABASE_URL 은 인메모리로 고정한다 — 혹시 import 중에 연결이 일어나도 실제 app.db 나
# tests/app.db 를 만들거나 건드리지 않게.
_PRELUDE = r"""
import os, sys
os.chdir("tests")
sys.path.insert(0, ".")
os.environ["DATABASE_URL"] = "sqlite://"
import conftest  # noqa: F401  - 필수 환경변수 기본값 (이미 있는 값은 그대로)
"""


def run_backend_json(code: str, what: str) -> object:
    """백엔드 venv 에서 code 를 돌리고, 마지막 줄에 찍힌 JSON 을 돌려준다. 실패하면 종료 코드 2."""
    proc = subprocess.run(
        ["uv", "run", "--quiet", "python", "-c", _PRELUDE + code],
        cwd=BACKEND, capture_output=True, text=True,
    )
    if proc.returncode != 0:
        tail = "\n".join(proc.stderr.strip().splitlines()[-5:])
        print(f"error: {what} 하지 못했습니다.\n{tail}", file=sys.stderr)
        sys.exit(2)
    # loguru 가 stdout 에 뭔가 찍더라도 마지막 줄만 JSON 이다.
    return json.loads(proc.stdout.strip().splitlines()[-1])


def env_value(key: str) -> str | None:
    """backend/.env 에서 키 하나의 값만 읽는다. API 키가 같은 파일에 있으므로 다른 줄은 보지 않는다."""
    if not LOCAL_ENV.exists():
        return None
    # 공백 클래스는 [ \t] 만 쓴다. \s 는 줄바꿈도 먹어서, 값이 빈 줄(`KEY=`)이면 다음 줄을 값으로 읽는다.
    pattern = rf"^[ \t]*{re.escape(key)}[ \t]*=[ \t]*(.*?)[ \t]*$"
    match = re.search(pattern, LOCAL_ENV.read_text(encoding="utf-8"), re.MULTILINE)
    return match.group(1).strip("'\"") if match else None


def sqlite_db_path(override: str | None = None) -> Path:
    """백엔드가 쓰는 SQLite 파일 경로. 상대 경로는 서버가 뜨는 backend/ 기준이다 (scripts/run.sh)."""
    if override:
        return Path(override).resolve()
    url = env_value("DATABASE_URL") or "sqlite:///./app.db"
    if not url.startswith("sqlite:///"):
        print(f"error: SQLite 가 아닌 DATABASE_URL 은 다루지 않습니다 ({url.split(':', 1)[0]})", file=sys.stderr)
        sys.exit(2)
    path = Path(url.removeprefix("sqlite:///"))
    return path if path.is_absolute() else (BACKEND / path).resolve()


def connect_readonly(path: Path):
    """읽기 전용으로 연다. 쓰기 SQL 은 sqlite 가 거부한다. (WAL 체크포인트도 일으키지 않는다)"""
    import sqlite3

    return sqlite3.connect(f"{path.as_uri()}?mode=ro", uri=True)
