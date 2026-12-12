#!/usr/bin/env bash
#
# Chrome 확장을 배포용 zip 으로 묶는다.  ->  dist/history-tracker-extension-<버전>.zip
#
# 묶기 전에 확인하는 것
#   - manifest.json 이 올바른 JSON 이고 version 이 있다
#   - manifest 가 가리키는 파일(service_worker, content_scripts, popup, options, icons)이 있다
#   - popup/options HTML 이 불러오는 <script src> / <link href> 파일이 있다
#   - extension/*.js 구문 (node --check, Readability.js 는 외부 사본이라 제외)
#
# zip 에는 extension/ 의 파일을 최상위에 둔다 (압축을 풀면 바로 manifest.json). README.md 와 숨김
# 파일은 넣지 않는다. 파일 순서와 시각을 고정해 같은 소스면 같은 zip 이 나온다.
#
# 같은 버전의 zip 이 이미 있으면 멈춘다 — 버전은 같은데 내용이 다른 배포본이 생기지 않게.
# --bump 로 manifest 의 버전을 올리거나, 정말 다시 만들 거면 --force.
#
# 사용법:
#   scripts/package-extension.sh                 # 지금 manifest 버전으로
#   scripts/package-extension.sh --bump patch    # 0.1.0 -> 0.1.1 로 올리고 묶음 (minor, major 도 가능)
#   scripts/package-extension.sh --force         # 같은 버전 zip 을 덮어씀
#   scripts/package-extension.sh --check         # 검사만, zip 은 만들지 않음
#
# 종료 코드: 0 성공 / 1 검사 실패 또는 같은 버전 zip 있음
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BUMP=""
FORCE=0
CHECK_ONLY=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bump)    BUMP="${2:?--bump 에 patch/minor/major 중 하나가 필요합니다}"; shift 2 ;;
    --force)   FORCE=1; shift ;;
    --check)   CHECK_ONLY=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)         echo "error: 알 수 없는 인자 '$1'" >&2; exit 1 ;;
  esac
done
[[ -z "$BUMP" || "$BUMP" =~ ^(patch|minor|major)$ ]] || { echo "error: --bump 는 patch/minor/major 중 하나" >&2; exit 1; }

# ---------------------------------------------------------------- 검사
echo "==> 검사"
python3 - <<'PY'
import json, re, sys
from pathlib import Path

ext = Path("extension")
try:
    manifest = json.loads((ext / "manifest.json").read_text(encoding="utf-8"))
except (OSError, json.JSONDecodeError) as exc:
    sys.exit(f"error: manifest.json 을 읽지 못했습니다 ({exc})")
if not re.fullmatch(r"\d+(\.\d+){0,3}", str(manifest.get("version", ""))):
    sys.exit("error: manifest.json 의 version 이 없거나 Chrome 형식(숫자 1~4개)이 아닙니다")

refs = []
if sw := manifest.get("background", {}).get("service_worker"):
    refs.append(sw)
for cs in manifest.get("content_scripts", []):
    refs += cs.get("js", []) + cs.get("css", [])
pages = [p for p in (manifest.get("action", {}).get("default_popup"), manifest.get("options_page")) if p]
refs += pages
for icons in (manifest.get("icons", {}), manifest.get("action", {}).get("default_icon", {})):
    refs += icons.values() if isinstance(icons, dict) else [icons]

# HTML 이 불러오는 로컬 파일 (외부 URL 은 MV3 에서 어차피 막힌다)
for page in pages:
    path = ext / page
    if path.exists():
        html = path.read_text(encoding="utf-8")
        refs += [r for r in re.findall(r"""<(?:script[^>]*\bsrc|link[^>]*\bhref)\s*=\s*["']([^"']+)["']""", html)
                 if not re.match(r"[a-z]+:", r)]

missing = sorted({r for r in refs if not (ext / r).is_file()})
if missing:
    sys.exit("error: manifest/HTML 이 가리키는데 없는 파일: " + ", ".join(missing))
print(f"    manifest v{manifest['version']}, 참조 파일 {len(set(refs))}개 모두 있음")
PY

for js in extension/*.js; do
  [[ "$(basename "$js")" == Readability.js ]] && continue
  node --check "$js" || { echo "error: 구문 오류: $js" >&2; exit 1; }
done
echo "    JS 구문 이상 없음"

[[ $CHECK_ONLY -eq 1 ]] && { echo "검사 통과 (--check: zip 은 만들지 않음)"; exit 0; }

# ---------------------------------------------------------------- 버전
if [[ -n "$BUMP" ]]; then
  python3 - "$BUMP" <<'PY'
import re, sys
from pathlib import Path

path = Path("extension/manifest.json")
text = path.read_text(encoding="utf-8")
old = re.search(r'"version"\s*:\s*"([^"]+)"', text).group(1)
parts = (old.split(".") + ["0", "0"])[:3]
major, minor, patch = map(int, parts)
new = {"major": f"{major + 1}.0.0", "minor": f"{major}.{minor + 1}.0", "patch": f"{major}.{minor}.{patch + 1}"}[sys.argv[1]]
# 정규식으로 그 값만 바꾼다. json.dump 로 다시 쓰면 포맷·키 순서가 흔들려 diff 가 커진다.
path.write_text(re.sub(r'("version"\s*:\s*")[^"]+(")', rf"\g<1>{new}\g<2>", text, count=1), encoding="utf-8")
print(f"==> 버전 {old} -> {new} (extension/manifest.json)")
PY
fi

VERSION="$(python3 -c 'import json; print(json.load(open("extension/manifest.json"))["version"])')"
OUT="dist/history-tracker-extension-$VERSION.zip"

if [[ -e "$OUT" && $FORCE -eq 0 ]]; then
  echo "error: $OUT 이 이미 있습니다." >&2
  echo "       버전을 올리려면 --bump patch, 같은 버전으로 다시 만들려면 --force" >&2
  exit 1
fi

# ---------------------------------------------------------------- 묶기
mkdir -p dist
python3 - "$OUT" <<'PY'
import sys, zipfile
from pathlib import Path

ext, out = Path("extension"), Path(sys.argv[1])
files = sorted(p for p in ext.rglob("*")
               if p.is_file() and p.name != "README.md" and not any(part.startswith(".") for part in p.relative_to(ext).parts))
tmp = out.with_suffix(".zip.tmp")
with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED) as zf:
    for path in files:
        info = zipfile.ZipInfo(path.relative_to(ext).as_posix(), date_time=(1980, 1, 1, 0, 0, 0))
        info.external_attr = 0o644 << 16
        info.compress_type = zipfile.ZIP_DEFLATED
        zf.writestr(info, path.read_bytes())
tmp.replace(out)
print(f"==> {out}  ({out.stat().st_size / 1024:.1f} KB, 파일 {len(files)}개)")
for path in files:
    print(f"    {path.relative_to(ext).as_posix()}")
PY

echo ""
echo "설치: 압축을 푼 폴더를 chrome://extensions -> 개발자 모드 -> '압축해제된 확장 프로그램 로드'"
echo "      (Chrome 웹 스토어에 올릴 때는 이 zip 을 그대로 올린다)"
