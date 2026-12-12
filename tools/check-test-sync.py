#!/usr/bin/env python3
"""백엔드 모듈과 테스트 파일이 어긋났는지 검사한다.

이 리포의 컨벤션 — 테스트는 backend/tests/ 에 평평하게 두고, 파일 이름으로 대상을 밝힌다.

    services/<패키지>/<이름>.py  ->  tests/test_<이름>.py
    services/<이름>.py           ->  tests/test_<이름>.py
    api/routes/<이름>.py         ->  tests/test_<이름>_route.py
    db/<이름>.py                 ->  tests/test_<이름>.py

모듈 하나가 테스트 파일로 덮였다고 보는 경우는 둘이다.

  1. 이름 — 테스트 파일 이름을 '_' 로 자른 토큰 안에 모듈 이름이 그대로 있다.
     (services/search/hybrid.py 는 아니지만 llm/gemini.py -> test_gemini_generator.py,
      db/init_db.py -> test_init_db_migration.py)
  2. 패키지 — 토큰 안에 모듈의 패키지 이름이 있고, 그 테스트 파일이 모듈을 실제로 import 한다.
     (test_dashboard.py 가 import 하는 services/dashboard/{builder,planner,semantic_layer},
      test_fts_search.py 가 import 하는 services/search/hybrid)
     패키지 이름만으로 덮였다고 치면 패키지에 새 모듈을 더해도 MISS 가 안 나므로 import 를 함께 본다.

라우트 테스트(`*_route`)는 라우트만, 나머지 테스트는 라우트가 아닌 모듈만 덮는다.
서비스와 라우트가 같은 이름(chat, conversation, reindex)을 쓰기 때문이다.

검출하는 것은 두 가지다.

    MISS   : 모듈에 대응하는 테스트 파일이 없다. 다른 테스트가 그 모듈을 import 만 하고 있으면
             참고로 함께 보여준다 (그것은 그 모듈의 테스트가 아니다 — 대개 타입이나 monkeypatch 용).
    ORPHAN : 테스트 파일 이름이 어떤 모듈·패키지와도 맞지 않는다. (이름 변경/삭제)

검사 범위는 이 컨벤션이 지켜지는 services(하위 패키지 포함), api/routes, db 다.
core/, models/, schemas/ 는 대부분 선언뿐이라 테스트를 따로 두지 않는다.
테스트를 둘 이유가 없는 모듈은 EXEMPT 에 이유와 함께 적는다.

사용법:
  tools/check-test-sync.py                                         # 백엔드 전체
  tools/check-test-sync.py backend/src/backend/services/chat/x.py  # 지정한 파일만
  tools/check-test-sync.py --exit-zero                             # 보고만 하고 성공 종료
  tools/check-test-sync.py --json

종료 코드: 0 동기화됨 / 2 어긋남
"""

from __future__ import annotations

import argparse
import ast
import json
import re
import sys
from dataclasses import dataclass, field
from functools import cache
from pathlib import Path

from _common import REPO_ROOT, paint

SRC_ROOT = REPO_ROOT / "backend/src/backend"
TEST_ROOT = REPO_ROOT / "backend/tests"

LAYERS = ("services", "api/routes", "db")

# 테스트를 두지 않는 것이 맞는 모듈. 이유 없이 늘리지 않는다.
EXEMPT = {
    "services/llm/generation.py": "제공자 공통 타입·Protocol 선언뿐. 구현은 gemini/openai_compat 테스트가 다룬다",
    "api/routes/health.py": "고정 응답 하나",
    "api/routes/batch.py": "services.collection.indexing.run_indexing_batch 로 넘기기만 한다 (test_indexing)",
    "api/routes/collect.py": "services.collection.document.save_collected_document 로 넘기기만 한다 (test_document)",
    "db/base.py": "DeclarativeBase 선언뿐",
    "db/session.py": "엔진·세션 팩토리 생성뿐. 테스트는 자체 인메모리 엔진을 쓴다",
}

MISS = paint(" MISS ", "31")
ORPHAN = paint("ORPHAN", "33")


@dataclass
class Finding:
    kind: str      # "MISS" | "ORPHAN"
    subject: str   # MISS 면 모듈 경로, ORPHAN 이면 테스트 파일
    expected: str  # MISS 면 기대 테스트 파일명, ORPHAN 이면 설명
    imported_by: list[str] = field(default_factory=list)  # MISS 일 때 그 모듈을 import 하는 테스트


def layer_modules() -> list[Path]:
    modules = []
    for layer in LAYERS:
        modules.extend(p for p in sorted((SRC_ROOT / layer).rglob("*.py")) if p.name != "__init__.py")
    return modules


def rel(module: Path) -> str:
    return module.relative_to(SRC_ROOT).as_posix()


def dotted(module: Path) -> str:
    return "backend." + rel(module).removesuffix(".py").replace("/", ".")


def is_route(module: Path) -> bool:
    return rel(module).startswith("api/routes/")


def package_of(module: Path) -> str | None:
    """services/<패키지>/x.py 의 <패키지>. 그 밖은 None."""
    parts = module.relative_to(SRC_ROOT).parts
    return parts[1] if parts[0] == "services" and len(parts) == 3 else None


def has_token(test_stem: str, name: str) -> bool:
    """test_fts_search 에 'search' 가 '_' 경계로 들어 있는가."""
    return f"_{name}_" in f"_{test_stem.removeprefix('test_')}_"


def is_route_test(test_stem: str) -> bool:
    return test_stem.endswith("_route")


DOTTED_STRING_RE = re.compile(r"^backend(\.\w+)+$")


@cache
def imports_of(test_stem: str) -> frozenset[str]:
    """테스트 파일이 가리키는 backend.* 모듈 경로들.

    `from backend.services.chat import answer` 는 backend.services.chat.answer 로 펼친다.
    monkeypatch.setattr("backend.x.y.attr", ...) 같은 문자열도 앞부분을 모듈 후보로 넣는다.
    """
    tree = ast.parse((TEST_ROOT / f"{test_stem}.py").read_text(encoding="utf-8"))
    found: set[str] = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            found.update(alias.name for alias in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module and node.level == 0:
            found.add(node.module)
            found.update(f"{node.module}.{alias.name}" for alias in node.names)
        elif isinstance(node, ast.Constant) and isinstance(node.value, str) and DOTTED_STRING_RE.match(node.value):
            parts = node.value.split(".")
            found.update(".".join(parts[:i]) for i in range(2, len(parts) + 1))
    return frozenset(name for name in found if name.startswith("backend."))


def covers(test_stem: str, module: Path) -> bool:
    if is_route_test(test_stem) != is_route(module):
        return False
    name = module.stem + ("_route" if is_route(module) else "")
    if has_token(test_stem, name):
        return True
    package = package_of(module)
    return package is not None and has_token(test_stem, package) and dotted(module) in imports_of(test_stem)


def names_anything(test_stem: str, modules: list[Path]) -> bool:
    """ORPHAN 판정용. 테스트 이름이 어떤 모듈 이름이나 패키지 이름이라도 가리키는가."""
    for module in modules:
        if is_route_test(test_stem) != is_route(module):
            continue
        if has_token(test_stem, module.stem + ("_route" if is_route(module) else "")):
            return True
        package = package_of(module)
        if package and has_token(test_stem, package):
            return True
    return False


def test_files() -> list[str]:
    return sorted(p.stem for p in TEST_ROOT.glob("test_*.py"))


def expected_test(module: Path) -> str:
    return f"test_{module.stem}{'_route' if is_route(module) else ''}.py"


def check(modules: list[Path], with_orphans: bool) -> list[Finding]:
    tests = test_files()
    findings: list[Finding] = []

    for module in modules:
        if rel(module) in EXEMPT:
            continue
        if not any(covers(t, module) for t in tests):
            users = [f"{t}.py" for t in tests if dotted(module) in imports_of(t)]
            findings.append(Finding("MISS", f"backend/src/backend/{rel(module)}", expected_test(module), users))

    if with_orphans:
        all_modules = layer_modules()
        for test in tests:
            if not names_anything(test, all_modules):
                findings.append(Finding("ORPHAN", f"backend/tests/{test}.py", "대응하는 모듈 없음 (이름 변경/삭제?)"))

    return findings


def resolve_targets(raw: list[str]) -> list[Path]:
    """인자로 받은 경로 중 검사 대상 모듈만 고른다. 테스트 파일이면 그것이 덮는 모듈로 되돌린다."""
    targets: list[Path] = []
    all_modules = layer_modules()
    for item in raw:
        path = Path(item)
        if not path.is_absolute():
            path = (REPO_ROOT / path).resolve()
        if path.suffix != ".py":
            continue
        if path.is_relative_to(SRC_ROOT) and path in all_modules:
            targets.append(path)
        elif path.is_relative_to(TEST_ROOT) and path.name.startswith("test_") and path.exists():
            targets.extend(m for m in all_modules if covers(path.stem, m))
    return sorted(set(targets))


def main() -> int:
    parser = argparse.ArgumentParser(
        description="백엔드 모듈과 테스트 파일의 동기화 검사",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("사용법:")[1] if "사용법:" in __doc__ else None,
    )
    parser.add_argument("files", nargs="*", help="검사할 .py 경로 (없으면 백엔드 전체)")
    parser.add_argument("--exit-zero", action="store_true", help="어긋나도 0 으로 종료")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    if args.files:
        modules = resolve_targets(args.files)
        if not modules:
            print("검사 대상 모듈 없음 (services / api/routes / db 밖의 변경)")
            return 0
        # ORPHAN 은 리포 전체를 봐야 판정할 수 있어 파일 지정 모드에서는 보지 않는다.
        findings = check(modules, with_orphans=False)
    else:
        modules = layer_modules()
        findings = check(modules, with_orphans=True)

    if args.json:
        print(json.dumps({
            "checked": [rel(m) for m in modules],
            "findings": [f.__dict__ for f in findings],
        }, ensure_ascii=False, indent=2))
    else:
        render(modules, findings)

    return 2 if findings and not args.exit_zero else 0


def render(modules: list[Path], findings: list[Finding]) -> None:
    if not findings:
        print(f"테스트 동기화 이상 없음 ({len(modules)}개 모듈 검사)")
        return

    out = sys.stderr
    for f in findings:
        if f.kind == "MISS":
            print(f"  [{MISS}] {f.subject}  ->  {f.expected} 없음", file=out)
            if f.imported_by:
                print(f"           (import 만 하는 테스트: {', '.join(f.imported_by)})", file=out)
        else:
            print(f"  [{ORPHAN}] {f.subject}  ->  {f.expected}", file=out)

    miss = sum(1 for f in findings if f.kind == "MISS")
    print(f"\n동기화 {len(findings)}건 어긋남 (MISS {miss}, ORPHAN {len(findings) - miss})", file=out)
    print("테스트를 추가하거나, 테스트를 둘 이유가 없으면 EXEMPT 에 이유와 함께 적으세요.", file=out)


if __name__ == "__main__":
    sys.exit(main())
