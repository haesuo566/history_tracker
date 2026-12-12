---
description: Chrome 확장을 배포용 zip 으로 묶기 (dist/history-tracker-extension-<버전>.zip)
argument-hint: "[--bump patch|minor|major] [--force]"
allowed-tools: Bash(scripts/package-extension.sh:*), Bash(./scripts/package-extension.sh:*), Bash(git diff:*), Bash(git log:*), Bash(git tag:*), AskUserQuestion
---

`extension/` 을 배포용 zip 으로 묶는다. 실제 작업은 `scripts/package-extension.sh` 가 한다
(manifest 참조 파일 · JS 구문 검사 → zip). 너는 버전을 정하고 결과를 알린다.

## 순서

1. `$ARGUMENTS` 에 `--bump` 나 `--force` 가 있으면 그대로 `./scripts/package-extension.sh $ARGUMENTS` 를 돌리고 4번으로.

2. 없으면 버전부터 정한다. 기준은 **마지막 배포 태그**(`ext-v<버전>`)다.
   - `git tag -l 'ext-v*' --sort=-v:refname` 의 첫 줄이 마지막 배포다.
   - 그 뒤의 변경: `git log --oneline <태그>..HEAD -- extension/` (커밋된 것)과
     `git diff <태그> -- extension/` (커밋 안 된 변경 포함).
   - 태그가 하나도 없으면 `git log --oneline -- extension/manifest.json` 으로 버전이 마지막으로
     바뀐 커밋을 대신 기준으로 삼고, 그렇게 했다고 보고에 적는다.
   - 변경이 없으면 지금 버전 그대로 묶는다. (이미 배포한 것과 같은 내용이다)
   - 변경이 있으면 내용을 한두 줄로 요약하고 AskUserQuestion 으로 묻는다.
     선택지: patch(버그 수정) / minor(기능 추가) / major(호환 깨짐, 예: 서버 API 변경 필요) / 버전 유지.
     변경 내용에 맞는 것을 첫 번째에 (Recommended) 로 둔다.
     단, `ext-v<지금 manifest 버전>` 태그가 이미 있으면 그 버전은 배포가 끝난 것이다. 변경이 있는데
     버전을 유지하면 같은 버전에 다른 내용이 생기므로 "버전 유지" 는 선택지에서 뺀다.

3. 정한 대로 돌린다. `./scripts/package-extension.sh [--bump <종류>]`
   - "이미 있습니다" 로 멈추면 같은 버전 zip 이 있다는 뜻이다. 덮어쓸지(--force) 버전을 올릴지 묻는다.
     덮어쓰기를 먼저 권하지 않는다 — 같은 버전에 내용이 다른 배포본이 생긴다.
   - 검사 실패(없는 파일, 구문 오류)면 원인을 보여주고 멈춘다. 코드는 고치지 않는다.

4. 보고한다.
   - zip 경로 · 크기 · 버전 (올렸으면 `이전 -> 새` 와, `extension/manifest.json` 이 바뀌어 커밋이 필요하다는 것)
   - 기준으로 삼은 태그(또는 커밋)와 그 뒤 들어간 변경 요약
   - 설치 방법: 압축을 푼 폴더를 `chrome://extensions` → 개발자 모드 → "압축해제된 확장 프로그램 로드".
     웹 스토어에는 zip 을 그대로 올린다.
   - `ext-v<새 버전>` 태그가 아직 없으면, 배포가 끝난 뒤 붙일 명령을 제안한다. 태그는 manifest 버전
     변경이 **커밋된 뒤** 그 커밋에 붙인다 — 다음 배포가 이 태그를 기준으로 변경을 찾는다.
     ```
     git tag -a ext-v<버전> <커밋> -m "확장 <버전>" -m "<변경 요약 줄들>"
     git push origin ext-v<버전>
     ```

## 하지 않는 것

- 커밋 · 태그 · 푸시하지 않는다. 필요하면 제안만 한다.
- `extension/` 코드를 고치지 않는다. 버전은 스크립트의 `--bump` 로만 바꾼다.
