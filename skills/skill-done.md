# Skill: PR Automator (/done)
## 목적
작업 내역 요약, 인프라 검증 결과(Plan) 첨부, Push 및 PR 생성을 한 번에 처리함.

## 지침
1. `/done` 명령 시 `git diff`를 분석하여 변경된 인프라 리소스(추가/수정/삭제)를 요약한다.
2. 관련 이슈 번호를 묻고 본문에 `Resolve #이슈번호`를 포함한다.
3. **인프라 검증**: 수정 파일 중 `.tf`, `.yml`, `.yaml`이 있다면 반드시 `terraform plan` 또는 `ansible-playbook --check` 결과값을 요청한다.
4. 입력받은 결과값을 PR 템플릿의 `<details>` 섹션 내 코드 블록으로 삽입한다.
5. 최종 확인 후 `git add .`, `git commit -m "[요약된 메시지]"`, `git push origin [현재브랜치]`를 순차 실행한다.
6. 마지막으로 `gh pr create --title "[제목]" --body "[완성된 본문]"`을 실행하여 PR을 생성한다.