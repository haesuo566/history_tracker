---
description: Chrome 확장을 배포용 zip 으로 묶기 (dist/history-tracker-extension-<버전>.zip)
argument-hint: "[--bump patch|minor|major] [--force]"
allowed-tools: Bash(scripts/package-extension.sh:*), Bash(./scripts/package-extension.sh:*), Bash(git diff:*), Bash(git log:*), Bash(git tag:*), AskUserQuestion
---

`extension/` 을 배포용 zip 으로 묶는다. 실제 작업은 `scripts/package-extension.sh` 가 한다
(manifest 참조 파일 · JS 구문 검사 → zip). 너는 버전을 정하고 결과를 알린다.

## 순서

1. `$ARGUMENTS` 에 `--bump` 나 `--force` 가 있으면 그대로 `./scripts/package-extension.sh $ARGUMENTS` 를 돌리고 4번으로.

2. 없으면 버전부터 정한다. 지난 배포 이후 확장이 바뀌었는지 본다.
   - `git log --oneline -- extension/manifest.json` 으로 버전이 마지막으로 바뀐 커밋을 찾고,
     `git diff <그 커밋> -- extension/` (커밋 안 된 변경 포함)로 그 뒤의 변경을 본다.
   - 변경이 없으면 지금 버전 그대로 묶는다.
   - 변경이 있으면 내용을 한두 줄로 요약하고 AskUserQuestion 으로 묻는다.
     선택지: patch(버그 수정) / minor(기능 추가) / major(호환 깨짐, 예: 서버 API 변경 필요) / 버전 유지.
     변경 내용에 맞는 것을 첫 번째에 (Recommended) 로 둔다.

3. 정한 대로 돌린다. `./scripts/package-extension.sh [--bump <종류>]`
   - "이미 있습니다" 로 멈추면 같은 버전 zip 이 있다는 뜻이다. 덮어쓸지(--force) 버전을 올릴지 묻는다.
     덮어쓰기를 먼저 권하지 않는다 — 같은 버전에 내용이 다른 배포본이 생긴다.
   - 검사 실패(없는 파일, 구문 오류)면 원인을 보여주고 멈춘다. 코드는 고치지 않는다.

4. 보고한다.
   - zip 경로 · 크기 · 버전 (올렸으면 `이전 -> 새` 와, `extension/manifest.json` 이 바뀌어 커밋이 필요하다는 것)
   - 설치 방법: 압축을 푼 폴더를 `chrome://extensions` → 개발자 모드 → "압축해제된 확장 프로그램 로드".
     웹 스토어에는 zip 을 그대로 올린다.

## 하지 않는 것

- 커밋 · 태그 · 푸시하지 않는다. 필요하면 제안만 한다.
- `extension/` 코드를 고치지 않는다. 버전은 스크립트의 `--bump` 로만 바꾼다.
