#!/usr/bin/env python3
"""ORM 모델과 실제 app.db 의 스키마가 어긋났는지 검사한다. (읽기 전용)

마이그레이션 도구가 없다. 기동 시 init_db() 는 Base.metadata.create_all 로 없는 테이블만 만들고,
이미 있는 테이블에 컬럼을 더해주지 않는다. 그래서 모델에 컬럼을 더하면서 init_db 에
_ensure_column(...) 을 함께 넣지 않으면, 테스트(매번 새 인메모리 DB)는 통과하는데 실제 app.db 로
띄운 서버만 'no such column' 으로 죽는다. 이 스크립트가 그 틈을 잡는다.

  모델    backend.models 의 Base.metadata  — 백엔드 venv 에서 import 해서 읽는다
  DB      backend/.env 의 DATABASE_URL 이 가리키는 SQLite 파일 (없으면 backend/app.db)
  보강    backend/src/backend/db/init_db.py 의 _ensure_column(conn, "<테이블>", "<컬럼>", ...) 호출

판정
  FAIL  모델에 있는 컬럼이 DB 에 없고 _ensure_column 도 없다   -> 기동 후 쿼리가 실패한다
  INFO  모델에 있는 컬럼이 DB 에 없지만 _ensure_column 이 있다 -> 다음 기동 때 더해진다
  INFO  모델에 있는 테이블이 DB 에 없다                         -> 다음 기동 때 create_all 이 만든다
  INFO  DB 에만 있는 컬럼                                       -> 모델에서 지운 흔적. 해는 없다

DB 는 mode=ro 로 열어 아무것도 쓰지 않는다. DB 파일이 없으면(새 클론) 검사를 생략하고 성공한다.
가상 테이블(vec_chunks, chunk_fts)은 ORM 모델이 아니라 보지 않는다.

사용법:
  tools/check-schema.py
  tools/check-schema.py --db /path/to/other.db
  tools/check-schema.py --json

종료 코드: 0 이상 없음 / 1 보강 없이 빠진 컬럼 / 2 모델 또는 DB 를 읽지 못함
"""

from __future__ import annotations

import argparse
import json
import re
import sqlite3
import sys

from _common import REPO_ROOT, connect_readonly, paint, run_backend_json, sqlite_db_path

INIT_DB = REPO_ROOT / "backend/src/backend/db/init_db.py"

DUMP_MODELS = r"""
import json
import backend.models  # noqa: F401  - 모든 모델을 metadata 에 등록한다
from backend.db.base import Base
print(json.dumps({name: [c.name for c in table.columns] for name, table in Base.metadata.tables.items()}))
"""

ENSURE_RE = re.compile(r"""_ensure_column\(\s*\w+\s*,\s*["'](\w+)["']\s*,\s*["'](\w+)["']""")

FAIL, INFO = paint("FAIL", "31"), paint("INFO", "2")


def ensured_columns() -> set[tuple[str, str]]:
    return set(ENSURE_RE.findall(INIT_DB.read_text(encoding="utf-8")))


def db_columns(path, wanted: set[str]) -> dict[str, set[str]]:
    """wanted 중 DB 에 있는 일반 테이블의 컬럼. 가상 테이블(vec0, fts5)은 PRAGMA table_info 가
    확장 모듈 없이는 실패하므로 모델 테이블만 묻는다."""
    try:
        conn = connect_readonly(path)
        try:
            rows = conn.execute("SELECT name, sql FROM sqlite_master WHERE type = 'table'").fetchall()
            tables = [name for name, sql in rows if name in wanted and not (sql or "").upper().startswith("CREATE VIRTUAL")]
            return {t: {r[1] for r in conn.execute(f'PRAGMA table_info("{t}")')} for t in tables}
        finally:
            conn.close()
    except sqlite3.Error as exc:
        print(f"error: {path} 를 읽지 못했습니다 ({exc})", file=sys.stderr)
        sys.exit(2)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="ORM 모델과 app.db 스키마 대조",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("사용법:")[1] if "사용법:" in __doc__ else None,
    )
    parser.add_argument("--db", help="검사할 SQLite 파일 (기본: backend/.env 의 DATABASE_URL)")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    path = sqlite_db_path(args.db)
    if not path.exists():
        if args.json:
            print(json.dumps({"db": str(path), "skipped": True}))
        else:
            print(f"DB 파일 없음 ({path}) - 검사 생략")
        return 0

    models: dict[str, list[str]] = run_backend_json(DUMP_MODELS, "모델을 import")
    actual = db_columns(path, set(models))
    ensured = ensured_columns()

    missing_tables = sorted(t for t in models if t not in actual)
    broken, pending, extra = [], [], []
    for table, columns in sorted(models.items()):
        if table not in actual:
            continue
        for column in columns:
            if column not in actual[table]:
                (pending if (table, column) in ensured else broken).append((table, column))
        extra.extend((table, c) for c in sorted(actual[table] - set(columns)))

    if args.json:
        print(json.dumps({
            "db": str(path),
            "broken": [list(x) for x in broken],
            "pending": [list(x) for x in pending],
            "missing_tables": missing_tables,
            "db_only": [list(x) for x in extra],
        }, ensure_ascii=False, indent=2))
    else:
        print(f"모델 테이블 {len(models)}개 / DB {path.relative_to(REPO_ROOT) if path.is_relative_to(REPO_ROOT) else path}")
        for table, column in broken:
            print(f"  [{FAIL}] {table}.{column} 가 DB 에 없고 init_db 에 _ensure_column 도 없음")
        for table, column in pending:
            print(f"  [{INFO}] {table}.{column} 는 다음 기동 때 _ensure_column 이 더함")
        for table in missing_tables:
            print(f"  [{INFO}] {table} 테이블은 다음 기동 때 create_all 이 만듦")
        for table, column in extra:
            print(f"  [{INFO}] {table}.{column} 는 DB 에만 있음 (모델에서 지운 컬럼)")
        if broken:
            print("\ninit_db() 에 _ensure_column(conn, \"<테이블>\", \"<컬럼>\", \"<타입>\") 을 더하세요.")
        else:
            print("스키마 이상 없음")

    return 1 if broken else 0


if __name__ == "__main__":
    sys.exit(main())
