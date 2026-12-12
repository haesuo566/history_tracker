#!/usr/bin/env python3
"""백엔드 환경변수 목록이 네 곳에서 일치하는지 검사한다.

Settings(core/config.py)는 기본값이 하나도 없다. 그래서 항목을 하나 더하면 아래를
전부 같이 고쳐야 하고, 하나라도 빠지면 기동이나 테스트가 깨진다.

    backend/src/backend/core/config.py   Settings 필드 (기준)
    backend/.env.example                 새 클론이 복사해 쓰는 예시. 빠지면 기동 실패
    backend/tests/conftest.py            _TEST_ENV. 빠지면 .env 없는 환경에서 테스트 수집 실패
    README.md                            환경변수 표. 빠지면 문서에서 사라진다

로컬 backend/.env 도 보지만 실패로 치지 않는다 (커밋 대상이 아니다). 대신 두 경우를 경고한다.
    빠진 키 -> Settings 검증 실패로 기동 불가
    남은 키 -> Settings 에 없는 키(이름이 바뀐 옛 키 등). pydantic 이 모르는 키를 거부하므로
              이것도 기동 불가이고, backend/ 에서 도는 pytest 도 수집 단계에서 깨진다.
값은 절대 출력하지 않는다. 키 이름만 다룬다 — .env 에는 API 키가 평문으로 있다.

사용법:
  tools/check-env-sync.py
  tools/check-env-sync.py --json

종료 코드: 0 일치 / 2 어긋남
"""

from __future__ import annotations

import argparse
import json
import re
import sys

from _common import LOCAL_ENV, REPO_ROOT
CONFIG = REPO_ROOT / "backend/src/backend/core/config.py"
ENV_EXAMPLE = REPO_ROOT / "backend/.env.example"
CONFTEST = REPO_ROOT / "backend/tests/conftest.py"
README = REPO_ROOT / "README.md"

FIELD_RE = re.compile(r"^    ([a-z_][a-z0-9_]*)\s*:\s*[\w\[\]| .]+$", re.MULTILINE)
ENV_LINE_RE = re.compile(r"^\s*([A-Z][A-Z0-9_]*)\s*=", re.MULTILINE)
CONFTEST_KEY_RE = re.compile(r'^\s*"([A-Z][A-Z0-9_]*)"\s*:', re.MULTILINE)
README_ROW_RE = re.compile(r"^\|\s*`([A-Z][A-Z0-9_]*)`", re.MULTILINE)


def settings_keys() -> set[str]:
    text = CONFIG.read_text(encoding="utf-8")
    body = text.split("class Settings", 1)[1]
    # model_config 는 설정 항목이 아니다.
    return {name.upper() for name in FIELD_RE.findall(body) if name != "model_config"}


def env_keys(path: Path) -> set[str]:
    return set(ENV_LINE_RE.findall(path.read_text(encoding="utf-8")))


def conftest_keys() -> set[str]:
    text = CONFTEST.read_text(encoding="utf-8")
    block = text.split("_TEST_ENV", 1)[1].split("}", 1)[0]
    return set(CONFTEST_KEY_RE.findall(block))


def readme_keys() -> set[str]:
    # README 에는 API 표처럼 `대문자` 로 시작하는 다른 표도 있다. "| 환경변수 |" 표만 본다.
    text = README.read_text(encoding="utf-8")
    match = re.search(r"^\|\s*환경변수\s*\|.*?(?=^\s*$)", text, re.MULTILINE | re.DOTALL)
    return set(README_ROW_RE.findall(match.group(0))) if match else set()


def main() -> int:
    parser = argparse.ArgumentParser(
        description="환경변수 목록 동기화 검사",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=__doc__.split("사용법:")[1] if "사용법:" in __doc__ else None,
    )
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()

    expected = settings_keys()
    if not expected:
        print(f"error: {CONFIG} 에서 Settings 필드를 읽지 못했습니다.", file=sys.stderr)
        return 2

    places = {
        "backend/.env.example": env_keys(ENV_EXAMPLE),
        "backend/tests/conftest.py": conftest_keys(),
        "README.md": readme_keys(),
    }

    problems: dict[str, dict[str, list[str]]] = {}
    for place, keys in places.items():
        missing, extra = sorted(expected - keys), sorted(keys - expected)
        if missing or extra:
            problems[place] = {"missing": missing, "extra": extra}

    local_keys = env_keys(LOCAL_ENV) if LOCAL_ENV.exists() else None
    local_missing = sorted(expected - local_keys) if local_keys is not None else None
    local_extra = sorted(local_keys - expected) if local_keys is not None else None

    if args.json:
        print(json.dumps({
            "settings": sorted(expected),
            "problems": problems,
            "local_env_missing": local_missing,
            "local_env_extra": local_extra,
        }, ensure_ascii=False, indent=2))
    else:
        if problems:
            for place, diff in problems.items():
                for key in diff["missing"]:
                    print(f"  [MISS] {place}: {key} 없음", file=sys.stderr)
                for key in diff["extra"]:
                    print(f"  [EXTRA] {place}: {key} 는 Settings 에 없음", file=sys.stderr)
            print("\nSettings(core/config.py) 기준으로 위 파일들을 맞추세요.", file=sys.stderr)
        else:
            print(f"환경변수 동기화 이상 없음 ({len(expected)}개 키, {len(places)}곳)")
        if local_missing:
            # 로컬 .env 는 커밋되지 않으므로 실패로 치지 않는다. 기동 전에 알려주기만 한다.
            print(f"  [WARN] backend/.env 에 없는 키: {', '.join(local_missing)} (서버 기동 시 실패)")
        if local_extra:
            print(f"  [WARN] backend/.env 에 남은 키: {', '.join(local_extra)} "
                  "(Settings 에 없음 - 서버 기동과 pytest 수집이 실패. 이름이 바뀌었으면 옮기고 지우세요)")

    return 2 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
