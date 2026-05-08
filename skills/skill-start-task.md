# Skill: Task Starter (/start-task)
## 목적
작업 전 현재 상태를 안전하게 보존하고, 타겟 브랜치를 원격 최신 상태와 동기화하여 전환함.

## 지침
1. `/start-task [브랜치명]` 호출 시, 인자가 없으면 "이동하거나 생성할 브랜치 이름을 알려주세요"라고 요청한다.
2. `git status` 확인 후, 변경 사항이 있으면 `git stash`를 수행하여 현재 작업을 안전하게 보관한다.
3. `git fetch origin` 실행 후 브랜치 체크:
   - 로컬/원격에 브랜치가 있으면 이동(checkout)한다.
   - 브랜치가 전혀 없으면 "새 브랜치를 생성할까요?" 묻고 `develop` 기반으로 생성한다.
4. `git pull --rebase origin [브랜치명]`으로 최신 상태를 동기화한다.
5. 보관된 stash가 있다면 `git stash pop`을 수행하고 충돌 여부를 사용자에게 보고한다.