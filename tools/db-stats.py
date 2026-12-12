#!/usr/bin/env python3
"""app.db 의 현재 상태를 요약한다. (읽기 전용)

색인이 얼마나 밀려 있는지, 색인이 어떤 임베딩으로 만들어졌는지, 언제까지 수집됐는지를 SQL 을
직접 짜지 않고 본다. DB 는 mode=ro 로 열어 아무것도 쓰지 않는다.

출력하지 않는 것
  - app_settings 의 값. API 키(gemini_api_key, llm_api_key)가 평문으로 있다. 색인 상태 키
    (indexed_*) 만 화이트리스트로 읽고, 나머지는 저장된 키 이름만 센다.
  - 문서 제목·URL·본문. --domains 를 줄 때만 도메인별 문서 수를 보여준다.

사용법:
  tools/db-stats.py
  tools/db-stats.py --domains 10      # 문서가 많은 도메인 상위 10개
  tools/db-stats.py --db /path/to/other.db
  tools/db-stats.py --json

종료 코드: 0 정상 / 2 DB 가 없거나 읽지 못함
"""

from __future__ import annotations

import argparse
import json
import sqlite3
import sys
from collections import Counter
from urllib.parse import urlsplit

from _common import REPO_ROOT, connect_readonly, sqlite_db_path

# services/runtime_settings.py 의 INDEX_STATE_KEYS. 비밀이 아닌 상태값이라 값을 보여준다.
INDEX_STATE_KEYS = ("indexed_embedding_dim", "indexed_embedding_signature", "indexed_chunk_chars")


def scalar(conn: sqlite3.Connection, sql: str, default=None):
    """테이블·컬럼이 없는 옛 DB 도 있으니 실패하면 default 로 넘어간다."""
    try:
        row = conn.execute(sql).fetchone()
        return row[0] if row else default
    except sqlite3.Error:
        return default


def collect(conn: sqlite3.Connection, top_domains: int) -> dict:
    stats: dict = {
        "documents": {
            "total": scalar(conn, "SELECT count(*) FROM documents", 0),
            "indexed": scalar(conn, "SELECT count(*) FROM documents WHERE checked", 0),
            "pending": scalar(conn, "SELECT count(*) FROM documents WHERE NOT checked", 0),
            "empty_body": scalar(conn, "SELECT count(*) FROM documents WHERE coalesce(full_text, '') = ''", 0),
            "first_seen": scalar(conn, "SELECT min(timestamp) FROM documents"),
            "last_seen": scalar(conn, "SELECT max(timestamp) FROM documents"),
        },
        "index": {
            "chunks": scalar(conn, "SELECT count(*) FROM chunks", 0),
            # vec0 확장 없이 셀 수 있는 그림자 테이블을 본다.
            "vectors": scalar(conn, "SELECT count(*) FROM vec_chunks_rowids"),
            "fts_rows": scalar(conn, "SELECT count(*) FROM chunk_fts_docsize"),
        },
        "conversations": {
            "conversations": scalar(conn, "SELECT count(*) FROM conversations", 0),
            "messages": scalar(conn, "SELECT count(*) FROM messages", 0),
            "last_message": scalar(conn, "SELECT max(created_at) FROM messages"),
        },
    }

    try:
        rows = dict(conn.execute("SELECT key, value FROM app_settings WHERE key IN (?, ?, ?)", INDEX_STATE_KEYS))
        stored = scalar(conn, f"SELECT count(*) FROM app_settings WHERE key NOT IN {INDEX_STATE_KEYS!r}", 0)
        stats["index"]["state"] = {k: rows.get(k) for k in INDEX_STATE_KEYS}
        stats["settings_stored"] = stored
    except sqlite3.Error:
        stats["index"]["state"] = None  # app_settings 가 생기기 전 DB
        stats["settings_stored"] = None

    if top_domains:
        hosts = Counter(urlsplit(url).hostname or "?" for (url,) in conn.execute("SELECT url FROM documents"))
        stats["top_domains"] = hosts.most_common(top_domains)

    return stats


def size_mb(path) -> float:
    total = sum(p.stat().st_size for p in (path, path.with_name(path.name + "-wal")) if p.exists())
    return round(total / 1024 / 1024, 1)


def render(path, stats: dict) -> None:
    d, i, c = stats["documents"], stats["index"], stats["conversations"]
    shown = path.relative_to(REPO_ROOT) if path.is_relative_to(REPO_ROOT) else path
    print(f"{shown}  ({stats['size_mb']} MB)")
    print(f"  문서      {d['total']}건  (색인 {d['indexed']} / 대기 {d['pending']} / 본문 없음 {d['empty_body']})")
    print(f"            {d['first_seen'] or '-'}  ~  {d['last_seen'] or '-'}")
    print(f"  색인      청크 {i['chunks']} / 벡터 {i['vectors'] if i['vectors'] is not None else '-'}"
          f" / FTS {i['fts_rows'] if i['fts_rows'] is not None else '-'}")
    if i["state"] is None:
        print("            색인 상태 기록 없음 (app_settings 테이블 없음 - 기동 전 DB)")
    else:
        state = i["state"]
        print(f"            임베딩 {state['indexed_embedding_signature'] or '-'}"
              f" / 차원 {state['indexed_embedding_dim'] or '-'} / 청크 {state['indexed_chunk_chars'] or '-'}자")
        print(f"  설정      화면에서 저장된 항목 {stats['settings_stored']}개 (값은 표시하지 않음)")
    print(f"  대화      {c['conversations']}개 / 메시지 {c['messages']}건 (마지막 {c['last_message'] or '-'})")
    for host, count in stats.get("top_domains", []):
        print(f"    {count:>6}  {host}")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="app.db 상태 요약 (읽기 전용)",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("사용법:")[1] if "사용법:" in __doc__ else None,
    )
    parser.add_argument("--db", help="볼 SQLite 파일 (기본: backend/.env 의 DATABASE_URL)")
    parser.add_argument("--domains", type=int, default=0, metavar="N", help="문서 수 상위 N개 도메인")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    path = sqlite_db_path(args.db)
    if not path.exists():
        print(f"error: DB 파일이 없습니다 ({path})", file=sys.stderr)
        return 2

    try:
        conn = connect_readonly(path)
        try:
            stats = collect(conn, args.domains)
        finally:
            conn.close()
    except sqlite3.Error as exc:
        print(f"error: {path} 를 읽지 못했습니다 ({exc})", file=sys.stderr)
        return 2
    stats["size_mb"] = size_mb(path)

    if args.json:
        print(json.dumps({"db": str(path), **stats}, ensure_ascii=False, indent=2, default=str))
    else:
        render(path, stats)
    return 0


if __name__ == "__main__":
    sys.exit(main())
