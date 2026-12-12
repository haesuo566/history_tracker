#!/usr/bin/env bash
#
# app.db 스냅샷. 재색인·스키마 변경·마이그레이션처럼 되돌리기 어려운 일을 하기 전에 뜬다.
#
# app.db 에는 확장이 모아 온 실제 방문 기록이 있고 다시 수집할 수 없다. 서버가 떠 있어도
# 안전하도록 cp 가 아니라 sqlite3 의 온라인 백업(.backup)을 쓴다. (쓰는 중인 파일을 cp 하면
# 깨진 사본이 나올 수 있고, -wal 에만 있는 최근 쓰기를 빠뜨린다)
# 뜬 뒤에는 사본에 quick_check 를 돌려 열리는지까지 확인한다.
#
# 원본은 읽기만 한다. --keep 을 줄 때만 오래된 '백업'을 지운다. (원본은 절대 지우지 않는다)
#
# 사용법:
#   scripts/db-backup.sh                         # backend/backups/app-<시각>.db
#   scripts/db-backup.sh --label before-reindex  # backend/backups/app-<시각>-before-reindex.db
#   scripts/db-backup.sh --keep 5                # 뜬 뒤 가장 최근 5개만 남김
#   scripts/db-backup.sh --list                  # 있는 백업 목록만
#
# 되돌리기 (서버를 내린 뒤):
#   cp backend/backups/app-<시각>.db backend/app.db && rm -f backend/app.db-wal backend/app.db-shm
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

BACKUP_DIR="backend/backups"
LABEL=""
KEEP=0
LIST=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --label)   LABEL="${2:?--label 에 값이 필요합니다}"; shift 2 ;;
    --keep)    KEEP="${2:?--keep 에 값이 필요합니다}"; shift 2 ;;
    --list)    LIST=1; shift ;;
    -h|--help) awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "${BASH_SOURCE[0]}"; exit 0 ;;
    *)         echo "error: 알 수 없는 인자 '$1'" >&2; exit 1 ;;
  esac
done

[[ "$KEEP" =~ ^[0-9]+$ ]] || { echo "error: --keep 은 0 이상의 정수입니다" >&2; exit 1; }
[[ -z "$LABEL" || "$LABEL" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "error: --label 은 영문·숫자·._- 만 씁니다" >&2; exit 1; }

list_backups() {
  # 오래된 것부터. 이름에 시각이 앞에 오므로 이름순 = 시간순이다.
  find "$BACKUP_DIR" -maxdepth 1 -name 'app-*.db' -type f 2>/dev/null | sort
}

if [[ $LIST -eq 1 ]]; then
  mapfile -t backups < <(list_backups)
  [[ ${#backups[@]} -eq 0 ]] && { echo "백업 없음 ($BACKUP_DIR)"; exit 0; }
  ls -lh "${backups[@]}" | awk '{print "  " $5 "\t" $NF}'
  exit 0
fi

command -v sqlite3 >/dev/null || { echo "error: sqlite3 가 없습니다" >&2; exit 1; }

# DB 경로는 tools/_common.py 와 같은 규칙으로 정한다 (backend/.env 의 DATABASE_URL, 기준은 backend/).
DB="$(python3 -c 'import sys; sys.path.insert(0, "tools"); from _common import sqlite_db_path; print(sqlite_db_path())')"
[[ -f "$DB" ]] || { echo "error: DB 파일이 없습니다: $DB" >&2; exit 1; }

mkdir -p "$BACKUP_DIR"
OUT="$BACKUP_DIR/app-$(date +%Y%m%d-%H%M%S)${LABEL:+-$LABEL}.db"
[[ -e "$OUT" ]] && { echo "error: 이미 있습니다: $OUT" >&2; exit 1; }

echo "==> $DB -> $OUT"
sqlite3 "file:$DB?mode=ro" ".backup '$OUT'"

check="$(sqlite3 "$OUT" 'PRAGMA quick_check' 2>&1 || true)"
if [[ "$check" != "ok" ]]; then
  echo "error: 사본 검사 실패 - 이 백업을 믿지 마세요: $check" >&2
  exit 1
fi
echo "    quick_check ok, $(du -h "$OUT" | cut -f1)"

if [[ $KEEP -gt 0 ]]; then
  mapfile -t backups < <(list_backups)
  excess=$(( ${#backups[@]} - KEEP ))
  for (( i = 0; i < excess; i++ )); do
    echo "    오래된 백업 삭제: ${backups[$i]}"
    rm -- "${backups[$i]}"
  done
fi

echo "    백업 $(list_backups | wc -l)개, 합계 $(du -ch $(list_backups) | tail -1 | cut -f1) ($BACKUP_DIR)"
